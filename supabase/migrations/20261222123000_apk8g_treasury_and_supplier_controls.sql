BEGIN;

CREATE FUNCTION public.list_deposit_source_cash(p_site uuid)
RETURNS TABLE(id uuid,name text,currency text,available_balance numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT c.id,c.name,c.currency,r.current_balance-public.daily_cash_reserved(c.id)
 FROM public.list_operational_site_cash(p_site) c
 JOIN public.cash_registers r ON r.id=c.id
 WHERE public.daily_control_has_role('site_manager')
$$;
REVOKE ALL ON FUNCTION public.list_deposit_source_cash(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_deposit_source_cash(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.submit_daily_cash_transfer(
 p_id uuid,p_kind text,p_source uuid,p_destination uuid,p_amount numeric,
 p_motive text DEFAULT NULL,p_desired_date date DEFAULT NULL,p_cash_notes jsonb DEFAULT NULL,p_deposit_reference text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE src public.cash_registers; dst public.cash_registers; prior public.daily_cash_transfers;
BEGIN
 IF p_kind IS NULL OR NOT (CASE p_kind
    WHEN 'inter_sites' THEN public.daily_control_has_role('comptable')
    WHEN 'coffre' THEN public.daily_control_has_role('site_manager')
    WHEN 'banque' THEN public.daily_control_has_role('site_manager')
    ELSE false END) THEN
   RAISE EXCEPTION 'Demande de transfert interdite' USING ERRCODE='42501';
 END IF;
 IF p_id IS NULL OR p_amount IS NULL OR p_amount<=0 OR p_amount>=1e16 OR p_amount<>round(p_amount,2) THEN
   RAISE EXCEPTION 'Montant ou référence invalide' USING ERRCODE='22023';
 END IF;
 SELECT * INTO src FROM public.cash_registers WHERE id=p_source AND is_active AND delivery_driver_id IS NULL;
 IF src.warehouse_id IS NULL OR NOT public.can_access_warehouse(src.warehouse_id)
   OR (p_kind<>'inter_sites' AND NOT EXISTS(
      SELECT FROM public.user_warehouses w WHERE w.user_id=auth.uid() AND w.warehouse_id=src.warehouse_id))
 THEN
   RAISE EXCEPTION 'Caisse source hors périmètre' USING ERRCODE='42501';
 END IF;
 IF p_kind='inter_sites' THEN
   SELECT * INTO dst FROM public.cash_registers WHERE id=p_destination AND is_active AND delivery_driver_id IS NULL;
   IF dst.warehouse_id IS NULL OR dst.warehouse_id=src.warehouse_id OR dst.currency<>src.currency
      OR NULLIF(btrim(p_motive),'') IS NULL OR p_desired_date IS NULL THEN
     RAISE EXCEPTION 'Deux sites, même devise, motif et date requis' USING ERRCODE='22023';
   END IF;
 ELSIF NOT EXISTS(SELECT FROM public.list_cash_deposit_destinations(src.currency) d
      WHERE d.destination_type=p_kind AND d.id IS NOT DISTINCT FROM p_destination)
 THEN RAISE EXCEPTION 'Destination hors périmètre' USING ERRCODE='42501';
 END IF;
 INSERT INTO public.daily_cash_transfers(id,kind,source_id,source_site,destination_cash_id,
  destination_site,destination_bank_id,currency,amount,cash_notes,deposit_reference,desired_date,motive,initiated_by)
 VALUES(p_id,p_kind,src.id,src.warehouse_id,dst.id,dst.warehouse_id,
  CASE WHEN p_kind='banque' THEN p_destination END,src.currency,p_amount,p_cash_notes,
  NULLIF(btrim(p_deposit_reference),''),p_desired_date,NULLIF(btrim(p_motive),''),auth.uid())
 ON CONFLICT(id) DO NOTHING;
 IF NOT FOUND THEN
   SELECT * INTO STRICT prior FROM public.daily_cash_transfers WHERE id=p_id;
   IF ROW(prior.initiated_by,prior.kind,prior.source_id,coalesce(prior.destination_cash_id,prior.destination_bank_id),
          prior.amount,prior.motive,prior.desired_date,prior.cash_notes,prior.deposit_reference)
     IS DISTINCT FROM ROW(auth.uid(),p_kind,p_source,p_destination,p_amount,NULLIF(btrim(p_motive),''),
            p_desired_date,p_cash_notes,NULLIF(btrim(p_deposit_reference),''))
   THEN RAISE EXCEPTION 'Référence déjà utilisée' USING ERRCODE='22023'; END IF;
 ELSIF p_kind IN ('coffre','banque') AND (
   public.daily_control_counted_cash(p_cash_notes) IS DISTINCT FROM p_amount
   OR NULLIF(btrim(p_deposit_reference),'') IS NULL) THEN
   RAISE EXCEPTION 'Billetage et référence de dépôt obligatoires' USING ERRCODE='22023';
 ELSIF p_kind IN ('coffre','banque') AND p_amount > src.current_balance-public.daily_cash_reserved(src.id) THEN
   RAISE EXCEPTION 'Solde insuffisant : % % disponibles', src.current_balance-public.daily_cash_reserved(src.id), src.currency USING ERRCODE='22023';
 END IF;
 RETURN p_id;
END
$$;

CREATE FUNCTION public.describe_transfer_cash_session(p_register uuid,p_day date)
RETURNS text LANGUAGE sql STABLE SET search_path=''
AS $$
 SELECT concat_ws(' · ',w.name,c.currency,
   CASE session.status
     WHEN 'open' THEN CASE WHEN session.session_date=p_day THEN 'ouverture approuvée'
       ELSE 'session précédente ouverte : '||to_char(session.session_date,'DD/MM/YYYY') END
     WHEN 'pending_opening_approval' THEN 'ouverture en attente d’approbation'
     WHEN 'pending_closing_approval' THEN 'clôture en attente d’approbation'
     WHEN 'closed' THEN 'session clôturée'
     WHEN 'rejected' THEN 'ouverture rejetée'
     ELSE 'aucune ouverture approuvée'
   END)
 FROM public.cash_registers c JOIN public.warehouse_locations w ON w.id=c.warehouse_id
 LEFT JOIN LATERAL (
   SELECT s.status,s.session_date
   FROM public.daily_control_sessions s
   JOIN public.daily_control_cash_lines l ON l.session_id=s.id
   WHERE l.cash_register_id=c.id AND (s.session_date=p_day OR s.status NOT IN ('closed','rejected'))
   ORDER BY (s.status NOT IN ('closed','rejected')) DESC, s.session_date DESC, s.created_at DESC
   LIMIT 1
 ) session ON true
 WHERE c.id=p_register;
$$;
REVOKE ALL ON FUNCTION public.describe_transfer_cash_session(uuid,date) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.review_daily_cash_transfer(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers;
 expected_day date:=public.daily_control_day();
 usd_source public.treasury_usd_cost_basis;
 usd_dest public.treasury_usd_cost_basis;
 dest_kind text; dest_id uuid; dest_before numeric; source_before numeric; carried_cost numeric;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR NOT public.daily_control_has_role('comptable','manager','admin') THEN
   RAISE EXCEPTION 'Approbation hors périmètre' USING ERRCODE='42501';
 END IF;
 IF t.initiated_by=auth.uid() THEN
   RAISE EXCEPTION 'Un autre responsable doit décider de ce transfert' USING ERRCODE='42501';
 END IF;
 IF p_approve IS NULL THEN RAISE EXCEPTION 'Décision obligatoire' USING ERRCODE='22023'; END IF;
 IF t.status=(CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END) THEN RETURN; END IF;
 IF t.status<>'pending_approval' THEN RAISE EXCEPTION 'Demande déjà traitée' USING ERRCODE='22023'; END IF;
 IF NOT p_approve THEN
   IF NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Motif obligatoire' USING ERRCODE='22023'; END IF;
   UPDATE public.daily_cash_transfers SET status='rejected',approved_by=auth.uid(),reason=btrim(p_reason) WHERE id=p_id;
   RETURN;
 END IF;
 PERFORM FROM public.cash_registers c
   WHERE c.id IN (t.source_id,t.destination_cash_id) ORDER BY c.id FOR UPDATE;
 IF NOT EXISTS(SELECT FROM public.cash_registers c WHERE c.id=t.source_id AND c.warehouse_id=t.source_site)
  OR (t.kind='inter_sites' AND NOT EXISTS(
     SELECT FROM public.cash_registers c WHERE c.id=t.destination_cash_id AND c.warehouse_id=t.destination_site))
  THEN RAISE EXCEPTION 'Site de caisse modifié' USING ERRCODE='22023'; END IF;
 BEGIN
   PERFORM public.require_cash_available(t.source_id,t.amount);
 EXCEPTION WHEN object_not_in_prerequisite_state THEN
   IF t.kind='inter_sites' THEN
     RAISE EXCEPTION E'Caisse source · %\nOuverture approuvée requise le % (Kinshasa).\nSource · %\nDestination · %',
       SQLERRM,to_char(expected_day,'DD/MM/YYYY'),
       public.describe_transfer_cash_session(t.source_id,expected_day),
       public.describe_transfer_cash_session(t.destination_cash_id,expected_day) USING ERRCODE='55000';
   END IF;
   RAISE EXCEPTION 'Caisse source · %', SQLERRM USING ERRCODE='55000';
 END;
 IF t.kind='inter_sites' THEN
   BEGIN
     PERFORM public.require_cash_available(t.destination_cash_id,0);
   EXCEPTION WHEN object_not_in_prerequisite_state THEN
     RAISE EXCEPTION E'Caisse destinataire · %\nOuverture approuvée requise le % (Kinshasa).\nSource · %\nDestination · %',
       SQLERRM,to_char(expected_day,'DD/MM/YYYY'),
       public.describe_transfer_cash_session(t.source_id,expected_day),
       public.describe_transfer_cash_session(t.destination_cash_id,expected_day) USING ERRCODE='55000';
   END;
 END IF;
 IF t.currency='USD' THEN
   SELECT current_balance INTO source_before FROM public.cash_registers WHERE id=t.source_id;
   SELECT * INTO usd_source FROM public.treasury_usd_cost_basis
     WHERE account_kind='cash' AND account_id=t.source_id FOR UPDATE;
   IF source_before<t.amount OR usd_source.needs_reconciliation IS DISTINCT FROM false
      OR usd_source.usd_balance IS DISTINCT FROM source_before THEN
     RAISE EXCEPTION 'Le coût moyen USD de la caisse source doit être rapproché' USING ERRCODE='22023';
   END IF;
   carried_cost:=usd_source.cost_cdf*t.amount/source_before;
   IF t.kind<>'coffre' THEN
     dest_kind:=CASE WHEN t.kind='inter_sites' THEN 'cash' ELSE 'bank' END;
     dest_id:=coalesce(t.destination_cash_id,t.destination_bank_id);
     IF dest_kind='cash' THEN
       SELECT current_balance INTO STRICT dest_before FROM public.cash_registers WHERE id=dest_id;
     ELSE
       SELECT current_balance INTO STRICT dest_before FROM public.bank_accounts WHERE id=dest_id FOR UPDATE;
     END IF;
     SELECT * INTO usd_dest FROM public.treasury_usd_cost_basis
       WHERE account_kind=dest_kind AND account_id=dest_id FOR UPDATE;
     IF dest_before<>0 AND (usd_dest.needs_reconciliation IS DISTINCT FROM false
           OR usd_dest.usd_balance IS DISTINCT FROM dest_before) THEN
       RAISE EXCEPTION 'Le coût moyen USD de la destination doit être rapproché' USING ERRCODE='22023';
     END IF;
   END IF;
 END IF;
 PERFORM public.post_operational_treasury('transfer_cash_out',t.source_posting_id,t.id,'cash',t.source_id,t.currency,-t.amount);
 IF t.kind='inter_sites' THEN
   PERFORM public.post_operational_treasury('transfer_cash_in',t.destination_posting_id,t.id,'cash',t.destination_cash_id,t.currency,t.amount);
 ELSIF t.kind='banque' THEN
   PERFORM public.post_operational_treasury('transfer_cash_bank',t.destination_posting_id,t.id,'bank',t.destination_bank_id,t.currency,t.amount);
 ELSE
   INSERT INTO public.central_vault_postings(transfer_id,currency,amount,cost_cdf,created_by)
     VALUES(t.id,t.currency,t.amount,carried_cost,auth.uid());
   INSERT INTO public.central_vault_balances(currency,balance) VALUES(t.currency,t.amount)
     ON CONFLICT(singleton,currency) DO UPDATE SET balance=public.central_vault_balances.balance+excluded.balance;
 END IF;
 IF carried_cost IS NOT NULL AND t.kind<>'coffre' THEN
   INSERT INTO public.treasury_usd_cost_basis(account_kind,account_id,usd_balance,cost_cdf)
   VALUES(dest_kind,dest_id,dest_before+t.amount,
      carried_cost+CASE WHEN dest_before=0 THEN 0 ELSE usd_dest.cost_cdf END)
   ON CONFLICT(account_kind,account_id) DO UPDATE SET usd_balance=excluded.usd_balance,
     cost_cdf=excluded.cost_cdf,needs_reconciliation=false;
 END IF;
 UPDATE public.daily_cash_transfers SET status='approved',approved_by=auth.uid(),approved_at=now() WHERE id=p_id;
END
$$;

CREATE TABLE public.central_vault_first_funding (
 currency text PRIMARY KEY,
 transfer_id uuid NOT NULL REFERENCES public.central_vault_postings(transfer_id)
);
INSERT INTO public.central_vault_first_funding(currency,transfer_id)
 SELECT DISTINCT ON (currency) currency,transfer_id FROM public.central_vault_postings
 ORDER BY currency,created_at,transfer_id;
ALTER TABLE public.central_vault_first_funding ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.central_vault_first_funding FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.journal_central_vault_creation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE ref uuid:=gen_random_uuid();
BEGIN
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,direction,
  actor_user_id,source_table,source_id,event,impact_summary,metadata)
 VALUES (NEW.created_at,'creation_coffre',ref::text,'internal',NEW.created_by,'central_vault',
  ref,'created','Création du coffre central',jsonb_build_object('libelle',NEW.name));
 RETURN NEW;
END;
$$;
CREATE TRIGGER journal_central_vault_creation AFTER INSERT ON public.central_vault
 FOR EACH ROW EXECUTE FUNCTION public.journal_central_vault_creation();

CREATE FUNCTION public.journal_central_vault_first_funding()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE t public.daily_cash_transfers;
BEGIN
 INSERT INTO public.central_vault_first_funding(currency,transfer_id)
 VALUES(NEW.currency,NEW.transfer_id) ON CONFLICT(currency) DO NOTHING;
 IF FOUND THEN
  SELECT * INTO STRICT t FROM public.daily_cash_transfers WHERE id=NEW.transfer_id;
  INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
   direction,warehouse_id,actor_user_id,source_table,source_id,event,impact_summary,metadata)
  VALUES(NEW.created_at,'approvisionnement_initial_coffre',t.id::text,NEW.amount,NEW.currency,
   'internal',t.source_site,NEW.created_by,'central_vault_postings',t.id,'first_funding',
   'Premier approvisionnement dans cette devise',
   jsonb_build_object('caisse_source',t.source_id,'initiateur',t.initiated_by,
    'bordereau',t.deposit_reference,'billetage',t.cash_notes));
 END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER journal_central_vault_first_funding AFTER INSERT ON public.central_vault_postings
 FOR EACH ROW EXECUTE FUNCTION public.journal_central_vault_first_funding();
REVOKE ALL ON FUNCTION public.journal_central_vault_creation(),public.journal_central_vault_first_funding()
 FROM PUBLIC,anon,authenticated;

ALTER TABLE public.supplier_rebate_agreements
 ADD COLUMN rate_percent numeric,
 ADD COLUMN eligible_until date,
 ADD CONSTRAINT supplier_rebate_agreement_period CHECK (eligible_until > eligible_from),
 ADD CONSTRAINT supplier_rebate_agreement_rate CHECK (rate_percent > 0 AND rate_percent <= 100);
-- The existing contracts were all calculated at 5%. New contracts require an explicit rate.
UPDATE public.supplier_rebate_agreements SET rate_percent = 5;
ALTER TABLE public.supplier_rebate_agreements ALTER COLUMN rate_percent SET NOT NULL;

CREATE TABLE public.supplier_rebate_agreement_history (
 supplier_id uuid NOT NULL REFERENCES public.suppliers(id),
 eligible_from date NOT NULL,
 eligible_until date NOT NULL CHECK (eligible_until > eligible_from),
 rate_percent numeric NOT NULL CHECK (rate_percent > 0 AND rate_percent <= 100),
 PRIMARY KEY (supplier_id, eligible_from)
);
ALTER TABLE public.supplier_rebate_agreement_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.supplier_rebate_agreement_history FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.save_supplier_rebate_agreement(
 p_supplier_id uuid, p_eligible_from date, p_eligible_until date,
 p_rate_percent numeric, p_close boolean DEFAULT false
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE agreement public.supplier_rebate_agreements%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_rbac_permission('finance.rebates.agreements') THEN
  RAISE EXCEPTION 'Accès aux accords de ristourne refusé.' USING ERRCODE = '42501';
 END IF;
 PERFORM 1 FROM public.suppliers WHERE id = p_supplier_id FOR UPDATE;
 IF NOT FOUND OR p_eligible_from IS NULL OR p_close IS NULL THEN
  RAISE EXCEPTION 'Fournisseur et date de prise d’effet requis.' USING ERRCODE = '22023';
 END IF;
 SELECT * INTO agreement FROM public.supplier_rebate_agreements WHERE supplier_id = p_supplier_id;
 IF p_close THEN
  IF agreement.supplier_id IS NULL OR p_eligible_from <= agreement.eligible_from
     OR (agreement.eligible_until IS NOT NULL AND p_eligible_from >= agreement.eligible_until) THEN
   RAISE EXCEPTION 'Choisissez une date de clôture comprise dans la période de l’accord.' USING ERRCODE = '22023';
  END IF;
 ELSE
  IF p_rate_percent IS NULL OR NOT (p_rate_percent > 0 AND p_rate_percent <= 100)
     OR (p_eligible_until IS NOT NULL AND p_eligible_until <= p_eligible_from) THEN
   RAISE EXCEPTION 'Saisissez un taux entre 0 et 100 %% et une période valide.' USING ERRCODE = '22023';
  END IF;
  IF agreement.supplier_id IS NOT NULL AND p_eligible_from <= agreement.eligible_from THEN
   RAISE EXCEPTION 'La nouvelle période doit commencer après le début de l’accord précédent.' USING ERRCODE = '22023';
  END IF;
 END IF;
 IF EXISTS (SELECT 1 FROM public.supplier_rebate_receipts
     WHERE supplier_id = p_supplier_id AND period_start + interval '1 month' > p_eligible_from) THEN
  RAISE EXCEPTION 'La modification toucherait une période de ristourne déjà encaissée.' USING ERRCODE = '22023';
 END IF;
 IF p_close THEN
  UPDATE public.supplier_rebate_agreements SET eligible_until = p_eligible_from WHERE supplier_id = p_supplier_id;
 ELSE
  IF agreement.supplier_id IS NOT NULL THEN
   INSERT INTO public.supplier_rebate_agreement_history
   VALUES (p_supplier_id, agreement.eligible_from, least(agreement.eligible_until, p_eligible_from), agreement.rate_percent);
  END IF;
  INSERT INTO public.supplier_rebate_agreements(supplier_id, eligible_from, eligible_until, rate_percent, created_by)
  VALUES (p_supplier_id,p_eligible_from,p_eligible_until,p_rate_percent,auth.uid())
  ON CONFLICT (supplier_id) DO UPDATE SET eligible_from=excluded.eligible_from,
   eligible_until=excluded.eligible_until,rate_percent=excluded.rate_percent,
   created_by=excluded.created_by,created_at=now();
 END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.save_supplier_rebate_agreement(uuid,date,date,numeric,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_supplier_rebate_agreement(uuid,date,date,numeric,boolean) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.activate_supplier_rebate(uuid,date) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.supplier_rebate_monthly_due(p_period date)
RETURNS TABLE (supplier_id uuid, currency text, invoice_count bigint, net_basis numeric, expected numeric)
LANGUAGE sql STABLE SET search_path = '' AS $$
 SELECT b.supplier_id, b.currency, count(*), sum(b.merchandise_net),
        round(sum(b.merchandise_net * a.rate_percent / 100),2)
 FROM public.supplier_bills b
 JOIN (
  SELECT supplier_id, eligible_from, eligible_until, rate_percent FROM public.supplier_rebate_agreements
  UNION ALL
  SELECT supplier_id, eligible_from, eligible_until, rate_percent FROM public.supplier_rebate_agreement_history
 ) a ON a.supplier_id = b.supplier_id AND b.invoice_date >= a.eligible_from
    AND (a.eligible_until IS NULL OR b.invoice_date < a.eligible_until)
 WHERE b.invoice_date >= p_period AND b.invoice_date < p_period + interval '1 month'
 GROUP BY b.supplier_id,b.currency
$$;

CREATE OR REPLACE FUNCTION public.get_supplier_rebates(p_period date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT public.has_rbac_permission('finance.rebates') THEN
        RAISE EXCEPTION 'Rebate report denied' USING ERRCODE = '42501';
    END IF;
    IF p_period IS NULL OR extract(day FROM p_period) <> 1 THEN
        RAISE EXCEPTION 'Month start required' USING ERRCODE = '22023';
    END IF;
    SELECT jsonb_build_object(
        'suppliers', coalesce((SELECT jsonb_agg(jsonb_build_object(
            'id', s.id, 'name', s.company_name, 'eligible_from', a.eligible_from, 'eligible_until', a.eligible_until, 'rate_percent', a.rate_percent
        ) ORDER BY s.company_name) FROM public.suppliers s
          LEFT JOIN public.supplier_rebate_agreements a ON a.supplier_id = s.id
          WHERE s.is_active OR a.supplier_id IS NOT NULL),'[]'::jsonb),
        'lines', coalesce((SELECT jsonb_agg(to_jsonb(d) || jsonb_build_object(
            'name',s.company_name,
            'received',coalesce((SELECT sum(r.amount) FROM public.supplier_rebate_receipts r
                WHERE r.supplier_id=d.supplier_id AND r.period_start=p_period AND r.currency=d.currency),0),
            'receipts',coalesce((SELECT jsonb_agg(jsonb_build_object(
                'proof_path',r.proof_path,'amount',r.amount,'received_at',r.received_at
            ) ORDER BY r.received_at,r.id) FROM public.supplier_rebate_receipts r
                WHERE r.supplier_id=d.supplier_id AND r.period_start=p_period AND r.currency=d.currency),'[]'::jsonb)
        ) ORDER BY s.company_name,d.currency)
        FROM public.supplier_rebate_monthly_due(p_period) d JOIN public.suppliers s ON s.id=d.supplier_id),'[]'::jsonb),
        'legacy_bill_count', (SELECT count(*) FROM public.supplier_bills WHERE invoice_date IS NULL)
    ) INTO result;
    RETURN result;
END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
