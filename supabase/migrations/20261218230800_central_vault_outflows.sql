-- All physical cash registers belong to a site from this migration onward.
ALTER TABLE public.cash_registers ALTER COLUMN warehouse_id SET NOT NULL;
ALTER TABLE public.cash_registers ADD CONSTRAINT cash_registers_site_only CHECK (NOT is_global);

CREATE FUNCTION public.require_explicit_cash_register_site()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF NEW.warehouse_id IS NULL THEN
  RAISE EXCEPTION 'Un site est obligatoire pour la caisse' USING ERRCODE='23502';
 END IF;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.require_explicit_cash_register_site() FROM PUBLIC,anon,authenticated;
-- Runs before the legacy warehouse trigger, which could otherwise infer a site.
CREATE TRIGGER aa_require_explicit_cash_register_site BEFORE INSERT OR UPDATE OF warehouse_id
 ON public.cash_registers FOR EACH ROW EXECUTE FUNCTION public.require_explicit_cash_register_site();


CREATE TABLE public.central_vault_outflows (
 id uuid PRIMARY KEY,
 destination_type text NOT NULL CHECK(destination_type IN ('caisse','banque')),
 cash_id uuid REFERENCES public.cash_registers(id),
 bank_id uuid REFERENCES public.bank_accounts(id),
 warehouse_id uuid REFERENCES public.warehouse_locations(id),
 currency text NOT NULL CHECK(currency IN ('CDF','USD')),
 amount numeric(18,2) NOT NULL CHECK(amount>0),
 cash_notes jsonb NOT NULL,
 deposit_reference text,
 operation_date date NOT NULL,
 motive text,
 status text NOT NULL DEFAULT 'pending_approval' CHECK(status IN ('pending_approval','approved','rejected')),
 initiated_by uuid NOT NULL REFERENCES public.user_profiles(id),
 approved_by uuid REFERENCES public.user_profiles(id),
 approval_requires_admin boolean NOT NULL,
 rejection_reason text,
 created_at timestamptz NOT NULL DEFAULT now(),
 approved_at timestamptz,
 posting_id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 CHECK((destination_type='caisse' AND cash_id IS NOT NULL AND bank_id IS NULL AND warehouse_id IS NOT NULL AND motive IS NOT NULL)
    OR (destination_type='banque' AND bank_id IS NOT NULL AND cash_id IS NULL AND deposit_reference IS NOT NULL)),
 CHECK(approved_by IS NULL OR approved_by<>initiated_by)
);

CREATE TABLE public.central_vault_debits (
 transfer_id uuid PRIMARY KEY REFERENCES public.central_vault_outflows(id),
 currency text NOT NULL,
 amount numeric(18,2) NOT NULL CHECK(amount>0),
 cost_cdf numeric CHECK(cost_cdf>0),
 created_by uuid NOT NULL REFERENCES public.user_profiles(id),
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.central_vault_outflows ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.central_vault_debits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.central_vault_outflows,public.central_vault_debits FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.central_vault_outflows TO authenticated;
CREATE POLICY central_vault_outflows_read ON public.central_vault_outflows FOR SELECT TO authenticated
 USING(public.can_read_central_vault());

CREATE FUNCTION public.list_central_vault_outflow_destinations(p_currency text,p_site uuid DEFAULT NULL)
RETURNS TABLE(id uuid,destination_type text,label text,warehouse_id uuid)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM public.require_central_vault_visibility();
 RETURN QUERY
  SELECT c.id,'caisse'::text,c.name::text,c.warehouse_id FROM public.cash_registers c
   JOIN public.warehouse_locations w ON w.id=c.warehouse_id AND w.is_active
   WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.currency=p_currency
     AND (p_site IS NULL OR c.warehouse_id=p_site)
  UNION ALL
  SELECT b.id,'banque',b.account_name,b.warehouse_id FROM public.bank_accounts b
   WHERE p_site IS NULL AND b.is_active AND b.account_channel='bank_transfer' AND b.currency=p_currency;
END
$$;

-- The poster is internal. The requester or approver takes the row lock first.
CREATE FUNCTION public.post_central_vault_outflow(p_id uuid,p_approver uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.central_vault_outflows; available numeric; dst_before numeric;
 dst_basis public.treasury_usd_cost_basis; kind text; dst uuid; carried_cost numeric; vault_cost numeric;
BEGIN
 SELECT * INTO STRICT t FROM public.central_vault_outflows WHERE id=p_id FOR UPDATE;
 IF t.status='approved' THEN RETURN; END IF;
 IF t.status<>'pending_approval' THEN RAISE EXCEPTION 'Sortie du coffre déjà traitée' USING ERRCODE='55000'; END IF;
 kind:=CASE WHEN t.destination_type='caisse' THEN 'cash' ELSE 'bank' END;
 dst:=coalesce(t.cash_id,t.bank_id);
 -- All transfer directions lock the receiving/source account before the vault balance.
 IF kind='cash' THEN
   SELECT c.current_balance INTO dst_before FROM public.cash_registers c
    WHERE c.id=dst AND c.is_active AND c.currency=t.currency AND c.warehouse_id=t.warehouse_id
      AND c.delivery_driver_id IS NULL FOR UPDATE;
 ELSE
   SELECT b.current_balance INTO dst_before FROM public.bank_accounts b
    WHERE b.id=dst AND b.is_active AND b.currency=t.currency AND b.account_channel='bank_transfer' FOR UPDATE;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Compte destinataire indisponible' USING ERRCODE='22023'; END IF;
 SELECT b.balance INTO available FROM public.central_vault_balances b
  WHERE b.currency=t.currency FOR UPDATE;
 IF available IS NULL OR available<t.amount THEN
   RAISE EXCEPTION 'Solde du coffre insuffisant' USING ERRCODE='22023';
 END IF;
 IF t.currency='USD' THEN
   SELECT coalesce(sum(value),0) INTO vault_cost FROM (
     SELECT p.cost_cdf AS value FROM public.central_vault_postings p WHERE p.currency='USD'
     UNION ALL SELECT -d.cost_cdf FROM public.central_vault_debits d WHERE d.currency='USD'
   ) costs;
   IF vault_cost<=0 THEN RAISE EXCEPTION 'Coût USD du coffre à rapprocher' USING ERRCODE='22023'; END IF;
   carried_cost:=vault_cost*t.amount/available;
   SELECT * INTO dst_basis FROM public.treasury_usd_cost_basis
    WHERE account_kind=kind AND account_id=dst FOR UPDATE;
   IF dst_before>0 AND (dst_basis.needs_reconciliation IS DISTINCT FROM false
     OR dst_basis.usd_balance IS DISTINCT FROM dst_before) THEN
    RAISE EXCEPTION 'Coût USD du destinataire à rapprocher' USING ERRCODE='22023';
   END IF;
 END IF;
 UPDATE public.central_vault_balances SET balance=balance-t.amount WHERE currency=t.currency;
 INSERT INTO public.central_vault_debits(transfer_id,currency,amount,cost_cdf,created_by)
 VALUES(t.id,t.currency,t.amount,carried_cost,auth.uid());
 PERFORM public.post_operational_treasury(
  CASE kind WHEN 'cash' THEN 'vault_transfer_cash_in' ELSE 'vault_transfer_bank_in' END,
  t.posting_id,t.id,kind,dst,t.currency,t.amount);
 IF carried_cost IS NOT NULL THEN
   INSERT INTO public.treasury_usd_cost_basis(account_kind,account_id,usd_balance,cost_cdf)
   VALUES(kind,dst,dst_before+t.amount,carried_cost+CASE WHEN dst_before=0 THEN 0 ELSE dst_basis.cost_cdf END)
   ON CONFLICT(account_kind,account_id) DO UPDATE SET usd_balance=excluded.usd_balance,
     cost_cdf=excluded.cost_cdf,needs_reconciliation=false;
 END IF;
 UPDATE public.central_vault_outflows SET status='approved',approved_by=p_approver,approved_at=now() WHERE id=p_id;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
  direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(now(),CASE kind WHEN 'cash' THEN 'transfert_coffre_caisse' ELSE 'transfert_coffre_banque' END,
  t.id::text,t.amount,t.currency,'internal',t.warehouse_id,
  (SELECT w.name FROM public.warehouse_locations w WHERE w.id=t.warehouse_id),
  t.initiated_by,(SELECT p.full_name FROM public.user_profiles p WHERE p.id=t.initiated_by),
  'central_vault_outflows',t.id,'approved','Sortie du coffre',
  jsonb_strip_nulls(jsonb_build_object('initiateur',t.initiated_by,'approbateur',p_approver,'billetage',t.cash_notes,
    'bordereau',t.deposit_reference,'motif',t.motive,'destinataire',dst,'destination_type',t.destination_type,
    'date_operation',t.operation_date)));
END
$$;

CREATE FUNCTION public.submit_central_vault_outflow(
 p_id uuid,p_type text,p_destination uuid,p_currency text,p_amount numeric,p_notes jsonb,
 p_date date,p_motive text DEFAULT NULL,p_deposit_reference text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE site uuid; prior public.central_vault_outflows;
 direct boolean; requires_admin boolean;
BEGIN
 PERFORM public.require_central_vault_visibility();
 IF p_id IS NULL OR p_destination IS NULL OR coalesce(p_type,'') NOT IN ('caisse','banque')
  OR coalesce(p_currency,'') NOT IN ('CDF','USD')
  OR p_amount IS NULL OR p_amount NOT BETWEEN 0.01 AND 9999999999999999.99
  OR p_amount<>round(p_amount,2) OR public.daily_control_counted_cash(p_notes) IS DISTINCT FROM p_amount
  OR p_date IS NULL OR (p_type='banque' AND (p_date>public.daily_control_day() OR NULLIF(btrim(p_deposit_reference),'') IS NULL))
  OR (p_type='caisse' AND NULLIF(btrim(p_motive),'') IS NULL) THEN
  RAISE EXCEPTION 'Vérifiez la destination, la date, le montant, le billetage et les justificatifs' USING ERRCODE='22023';
 END IF;
 SELECT d.warehouse_id INTO site FROM public.list_central_vault_outflow_destinations(p_currency) d
 WHERE d.id=p_destination AND d.destination_type=p_type;
 IF NOT FOUND THEN RAISE EXCEPTION 'Destination du coffre interdite' USING ERRCODE='42501'; END IF;
 requires_admin:=public.daily_control_has_role('comptable') AND public.daily_control_has_role('manager');
 direct:=NOT requires_admin AND public.daily_control_has_role('admin','manager');
 INSERT INTO public.central_vault_outflows(id,destination_type,cash_id,bank_id,warehouse_id,currency,
  amount,cash_notes,deposit_reference,operation_date,motive,initiated_by,approval_requires_admin)
 VALUES(p_id,p_type,CASE WHEN p_type='caisse' THEN p_destination END,CASE WHEN p_type='banque' THEN p_destination END,
  site,p_currency,p_amount,p_notes,NULLIF(btrim(p_deposit_reference),''),p_date,NULLIF(btrim(p_motive),''),auth.uid(),requires_admin)
 ON CONFLICT(id) DO NOTHING;
 IF NOT FOUND THEN
  SELECT * INTO STRICT prior FROM public.central_vault_outflows WHERE id=p_id;
  IF ROW(prior.initiated_by,prior.destination_type,coalesce(prior.cash_id,prior.bank_id),prior.currency,
       prior.amount,prior.cash_notes,prior.operation_date,prior.motive,prior.deposit_reference)
     IS DISTINCT FROM ROW(auth.uid(),p_type,p_destination,p_currency,p_amount,p_notes,p_date,
                           NULLIF(btrim(p_motive),''),NULLIF(btrim(p_deposit_reference),'')) THEN
   RAISE EXCEPTION 'Référence déjà utilisée' USING ERRCODE='22023';
  END IF;
  RETURN p_id;
 END IF;
 IF direct THEN PERFORM public.post_central_vault_outflow(p_id,NULL); END IF;
 RETURN p_id;
END
$$;

CREATE FUNCTION public.review_central_vault_outflow(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.central_vault_outflows;
BEGIN
 SELECT * INTO t FROM public.central_vault_outflows WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR t.initiated_by=auth.uid() OR NOT public.can_read_central_vault()
  OR NOT (CASE WHEN t.approval_requires_admin THEN public.daily_control_has_role('admin')
          ELSE public.daily_control_has_role('admin','manager') END) THEN
  RAISE EXCEPTION 'Approbation de sortie refusée' USING ERRCODE='42501';
 END IF;
 IF t.status=(CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END) AND t.approved_by=auth.uid() THEN RETURN; END IF;
 IF p_approve IS NULL OR t.status<>'pending_approval' THEN RAISE EXCEPTION 'Sortie déjà décidée' USING ERRCODE='55000'; END IF;
 IF p_approve THEN
  PERFORM public.post_central_vault_outflow(p_id,auth.uid());
 ELSE
  IF NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Motif de rejet obligatoire' USING ERRCODE='22023'; END IF;
  UPDATE public.central_vault_outflows SET status='rejected',approved_by=auth.uid(),rejection_reason=btrim(p_reason)
   WHERE id=p_id;
 END IF;
END
$$;

REVOKE ALL ON FUNCTION public.list_central_vault_outflow_destinations(text,uuid),
 public.post_central_vault_outflow(uuid,uuid),public.submit_central_vault_outflow(uuid,text,uuid,text,numeric,jsonb,date,text,text),
 public.review_central_vault_outflow(uuid,boolean,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_central_vault_outflow_destinations(text,uuid),
 public.submit_central_vault_outflow(uuid,text,uuid,text,numeric,jsonb,date,text,text),
 public.review_central_vault_outflow(uuid,boolean,text) TO authenticated;

-- Keep the previous deposit RPC and journal contract while enforcing the new bordereau rule.
DO $$
DECLARE definition text; revised text;
BEGIN
 definition:=pg_get_functiondef('public.submit_daily_cash_transfer(uuid,text,uuid,uuid,numeric,text,date,jsonb,text)'::regprocedure);
 revised:=replace(definition,'OR p_kind=''banque'' AND NULLIF(btrim(p_deposit_reference),'''') IS NULL',
    'OR p_kind IN (''banque'',''coffre'') AND NULLIF(btrim(p_deposit_reference),'''') IS NULL');
 IF revised=definition THEN RAISE EXCEPTION 'Contrat de dépôt précédent introuvable'; END IF;
 EXECUTE revised;
 definition:=pg_get_functiondef('public.journal_daily_cash_transfer()'::regprocedure);
 revised:=replace(definition,'''destinataire'',NEW.received_by,','''bordereau'',NEW.deposit_reference,''billetage'',NEW.cash_notes,''destinataire'',NEW.received_by,');
 IF revised=definition THEN RAISE EXCEPTION 'Journal de dépôt précédent introuvable'; END IF;
 EXECUTE revised;
END $$;

CREATE OR REPLACE FUNCTION public.accounting_treasury_lines(
 p_start timestamptz,p_end timestamptz,p_currency text
) RETURNS TABLE(id uuid,occurred_at timestamptz,account text,channel text,
 reference text,description text,signed_amount numeric)
LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT m.id,m.created_at,c.name::text,'cash',coalesce(m.daily_transfer_id,m.related_entity_id)::text,
   coalesce(m.related_entity_type,m.reason),CASE m.movement_type WHEN 'in' THEN m.amount ELSE -m.amount END
 FROM public.cash_movements m JOIN public.cash_registers c ON c.id=m.cash_register_id
 WHERE (public.has_rbac_permission('finance.treasury') OR public.has_rbac_permission('reports.site'))
   AND public.can_access_warehouse(c.warehouse_id)
   AND (c.delivery_driver_id IS NULL OR public.can_read_central_vault())
   AND m.currency=p_currency AND m.created_at>=p_start AND m.created_at<p_end AND m.movement_type IN ('in','out')
 UNION ALL
 SELECT t.id,coalesce(t.transaction_date,t.created_at),b.account_name,b.account_channel,
   coalesce(t.daily_transfer_id::text,t.reference),t.description,CASE t.transaction_type WHEN 'credit' THEN t.amount ELSE -t.amount END
 FROM public.bank_transactions t JOIN public.bank_accounts b ON b.id=t.bank_account_id
 WHERE public.has_rbac_permission('finance.treasury') AND NOT public.daily_control_has_role('cashier')
   AND public.can_access_warehouse(b.warehouse_id) AND t.currency=p_currency
   AND coalesce(t.transaction_date,t.created_at)>=p_start AND coalesce(t.transaction_date,t.created_at)<p_end
   AND t.transaction_type IN ('credit','debit')
 UNION ALL
 SELECT p.transfer_id,p.created_at,v.name,'coffre',p.transfer_id::text,'transfer_cash_vault',p.amount
 FROM public.central_vault_postings p CROSS JOIN public.central_vault v
 WHERE public.can_read_central_vault() AND p.currency=p_currency AND p.created_at>=p_start AND p.created_at<p_end
 UNION ALL
 SELECT d.transfer_id,d.created_at,v.name,'coffre',d.transfer_id::text,'transfer_vault_out',-d.amount
 FROM public.central_vault_debits d CROSS JOIN public.central_vault v
 WHERE public.can_read_central_vault() AND d.currency=p_currency AND d.created_at>=p_start AND d.created_at<p_end
$$;

DO $$
DECLARE src text; revised text;
BEGIN
 src:=pg_get_functiondef('public.get_accounting_dashboard_without_forex(timestamptz,timestamptz,text,boolean)'::regprocedure);
 revised:=replace(src,'FROM public.cash_registers c WHERE c.is_active AND public.can_access_warehouse(c.warehouse_id)',
   'FROM public.cash_registers c WHERE c.is_active AND public.can_access_warehouse(c.warehouse_id)
      AND (c.delivery_driver_id IS NULL OR public.can_read_central_vault())');
 IF src=revised THEN RAISE EXCEPTION 'Liste des caisses du tableau financier introuvable'; END IF;
 EXECUTE revised;
END $$;

CREATE OR REPLACE FUNCTION public.get_accounting_dashboard(
 p_start timestamptz,p_end timestamptz,p_currency text,p_include_position boolean DEFAULT true
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE dashboard jsonb; vault_accounts jsonb;
BEGIN
 dashboard:=public.get_accounting_dashboard_without_forex(p_start,p_end,p_currency,p_include_position);
 IF p_include_position AND public.can_read_central_vault() THEN
   SELECT coalesce(jsonb_agg(jsonb_build_object('id','vault-'||b.currency,'name',v.name,
     'currency',b.currency,'channel','coffre','balance',b.balance) ORDER BY b.currency),'[]') INTO vault_accounts
   FROM public.central_vault v JOIN public.central_vault_balances b USING(singleton);
   dashboard:=jsonb_set(dashboard,'{accounts}',coalesce(dashboard->'accounts','[]')||vault_accounts);
 END IF;
 RETURN dashboard||jsonb_build_object('counterForexSpreadCdf',(
   SELECT coalesce(sum(f.result_cdf),0) FROM public.treasury_fx_results f
   JOIN public.forex_cash_requests r ON r.id=f.source_id
   JOIN public.cash_registers c ON c.id=r.usd_register_id
   WHERE f.source_type='forex_usd' AND f.recognized_at>=p_start AND f.recognized_at<p_end
      AND public.can_access_warehouse(c.warehouse_id)
 ));
END
$$;
