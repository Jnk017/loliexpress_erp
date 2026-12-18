CREATE TABLE public.daily_cash_transfers (
 id uuid PRIMARY KEY,
 kind text NOT NULL CHECK(kind IN ('coffre','banque','inter_sites')),
 source_id uuid NOT NULL REFERENCES public.cash_registers(id),
 source_site uuid NOT NULL REFERENCES public.warehouse_locations(id),
 destination_cash_id uuid REFERENCES public.cash_registers(id),
 destination_site uuid REFERENCES public.warehouse_locations(id),
 destination_bank_id uuid REFERENCES public.bank_accounts(id),
 currency text NOT NULL CHECK(currency IN ('CDF','USD')),
 amount numeric(18,2) NOT NULL CHECK(amount>0),
 cash_notes jsonb,
 deposit_reference text,
 desired_date date,
 motive text,
 status text NOT NULL DEFAULT 'pending_approval'
  CHECK(status IN ('pending_approval','approved','rejected','received','disputed')),
 initiated_by uuid NOT NULL REFERENCES public.user_profiles(id),
 approved_by uuid REFERENCES public.user_profiles(id),
 received_by uuid REFERENCES public.user_profiles(id),
 reason text,
 received_amount numeric(18,2),
 created_at timestamptz NOT NULL DEFAULT now(),
 approved_at timestamptz,
 received_at timestamptz,
 source_posting_id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 destination_posting_id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 CHECK ((kind='inter_sites' AND destination_cash_id IS NOT NULL AND destination_site<>source_site
           AND destination_bank_id IS NULL AND desired_date IS NOT NULL)
     OR (kind='banque' AND destination_bank_id IS NOT NULL AND destination_cash_id IS NULL
          AND deposit_reference IS NOT NULL)
     OR (kind='coffre' AND destination_cash_id IS NULL AND destination_bank_id IS NULL AND cash_notes IS NOT NULL))
);
CREATE INDEX daily_cash_transfers_reserve_idx ON public.daily_cash_transfers(destination_cash_id)
 WHERE status IN ('approved','disputed') AND kind='inter_sites';

CREATE TABLE public.central_vault_postings (
 transfer_id uuid PRIMARY KEY REFERENCES public.daily_cash_transfers(id),
 currency text NOT NULL CHECK(currency ~ '^[A-Z]{3}$'),
 amount numeric(18,2) NOT NULL CHECK(amount>0),
 cost_cdf numeric CHECK(cost_cdf>0),
 created_by uuid NOT NULL REFERENCES public.user_profiles(id),
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.central_vault_postings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.central_vault_postings FROM PUBLIC,anon,authenticated;

ALTER TABLE public.daily_cash_transfers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.daily_cash_transfers FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.daily_cash_transfers TO authenticated;
CREATE POLICY daily_cash_transfers_read ON public.daily_cash_transfers FOR SELECT TO authenticated USING(
 public.daily_control_has_role('admin','manager','comptable')
 OR (public.daily_control_has_role('site_manager') AND public.can_access_warehouse(source_site))
 OR (kind='inter_sites' AND status IN ('approved','received','disputed')
       AND public.daily_control_has_role('cashier') AND public.can_access_warehouse(destination_site))
);

CREATE FUNCTION public.submit_daily_cash_transfer(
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
 IF p_kind='coffre' AND public.daily_control_counted_cash(p_cash_notes) IS DISTINCT FROM p_amount
   OR p_kind='banque' AND NULLIF(btrim(p_deposit_reference),'') IS NULL THEN
   RAISE EXCEPTION 'Billetage ou référence de dépôt obligatoire' USING ERRCODE='22023';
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
 END IF;
 RETURN p_id;
END
$$;

CREATE FUNCTION public.review_daily_cash_transfer(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers;
 usd_source public.treasury_usd_cost_basis;
 usd_dest public.treasury_usd_cost_basis;
 dest_kind text; dest_id uuid; dest_before numeric; source_before numeric; carried_cost numeric;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR NOT (CASE WHEN t.kind='inter_sites' THEN public.daily_control_has_role('manager','admin')
            ELSE public.daily_control_has_role('comptable') END) THEN
   RAISE EXCEPTION 'Approbation hors périmètre' USING ERRCODE='42501';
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

CREATE FUNCTION public.receive_daily_cash_transfer(p_id uuid,p_received numeric,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers; next_status text;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR t.kind<>'inter_sites' OR NOT public.daily_control_has_role('cashier')
    OR NOT EXISTS(SELECT FROM public.user_warehouses w
      WHERE w.user_id=auth.uid() AND w.warehouse_id=t.destination_site) THEN
   RAISE EXCEPTION 'Réception hors périmètre' USING ERRCODE='42501';
 END IF;
 IF p_received IS NULL OR p_received<0 OR p_received>=1e16 OR p_received<>round(p_received,2) THEN
   RAISE EXCEPTION 'Montant reçu invalide' USING ERRCODE='22023';
 END IF;
 next_status:=CASE WHEN p_received=t.amount THEN 'received' ELSE 'disputed' END;
 IF next_status='disputed' AND NULLIF(btrim(p_reason),'') IS NULL THEN
   RAISE EXCEPTION 'Motif de l’écart obligatoire' USING ERRCODE='22023';
 END IF;
 IF t.status=next_status AND t.received_by=auth.uid() AND t.received_amount=p_received THEN RETURN; END IF;
 IF t.status<>'approved' THEN RAISE EXCEPTION 'Réception déjà traitée ou non autorisée' USING ERRCODE='22023'; END IF;
 PERFORM FROM public.cash_registers c WHERE c.id=t.destination_cash_id FOR UPDATE;
 PERFORM public.require_daily_control_open('cash',t.destination_site,t.destination_cash_id);
 UPDATE public.daily_cash_transfers SET status=next_status,received_amount=p_received,
   received_by=auth.uid(),received_at=now(),reason=NULLIF(btrim(p_reason),'') WHERE id=p_id;
END
$$;

CREATE FUNCTION public.daily_cash_reserved(p_register uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(sum(t.amount),0) FROM public.daily_cash_transfers t
 WHERE t.destination_cash_id=p_register AND t.kind='inter_sites' AND t.status IN ('approved','disputed');
$$;
REVOKE ALL ON FUNCTION public.daily_cash_reserved(uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.guard_reserved_daily_cash()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE held numeric;
BEGIN
 IF NEW.current_balance < OLD.current_balance THEN
   held:=public.daily_cash_reserved(OLD.id);
   IF NEW.current_balance<held THEN RAISE EXCEPTION 'Fonds en transit indisponibles' USING ERRCODE='22023'; END IF;
 END IF;
 RETURN NEW;
END
$$;
CREATE TRIGGER guard_reserved_daily_cash BEFORE UPDATE OF current_balance ON public.cash_registers
FOR EACH ROW EXECUTE FUNCTION public.guard_reserved_daily_cash();

CREATE FUNCTION public.journal_daily_cash_transfer()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE site uuid; actor uuid; category text;
BEGIN
 IF TG_OP='UPDATE' AND NEW.status=OLD.status THEN RETURN NEW; END IF;
 category:=CASE NEW.kind WHEN 'inter_sites' THEN 'transfert_inter_sites' ELSE 'transfert_coffre_banque' END;
 actor:=auth.uid();
 FOREACH site IN ARRAY ARRAY[NEW.source_site,NEW.destination_site] LOOP
   IF site IS NULL THEN CONTINUE; END IF;
   INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
    direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
   VALUES(now(),category,NEW.id::text,NEW.amount,NEW.currency,'internal',site,
    (SELECT w.name FROM public.warehouse_locations w WHERE w.id=site),actor,
    (SELECT p.full_name FROM public.user_profiles p WHERE p.id=actor),'daily_cash_transfers',NEW.id,
    NEW.status||':'||site::text,'Transfert de trésorerie · '||NEW.status,
    jsonb_strip_nulls(jsonb_build_object('initiateur',NEW.initiated_by,'approbateur',NEW.approved_by,
      'destinataire',NEW.received_by,'montant_recu',NEW.received_amount,'motif',NEW.reason)));
 END LOOP;
 RETURN NEW;
END
$$;
CREATE TRIGGER journal_daily_cash_transfer AFTER INSERT OR UPDATE OF status ON public.daily_cash_transfers
FOR EACH ROW EXECUTE FUNCTION public.journal_daily_cash_transfer();

REVOKE ALL ON FUNCTION public.submit_daily_cash_transfer(uuid,text,uuid,uuid,numeric,text,date,jsonb,text),
 public.review_daily_cash_transfer(uuid,boolean,text),public.receive_daily_cash_transfer(uuid,numeric,text),
 public.guard_reserved_daily_cash(),public.journal_daily_cash_transfer() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.submit_daily_cash_transfer(uuid,text,uuid,uuid,numeric,text,date,jsonb,text),
 public.review_daily_cash_transfer(uuid,boolean,text),public.receive_daily_cash_transfer(uuid,numeric,text)
 TO authenticated;
