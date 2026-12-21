BEGIN;

INSERT INTO public.permissions(code) VALUES ('fx.requests.review'), ('finance.expenses.settle')
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions(role_code,permission_code)
VALUES ('admin','fx.requests.review'), ('manager','fx.requests.review'),
       ('comptable','fx.requests.review'), ('comptable','finance.expenses.settle')
ON CONFLICT DO NOTHING;

DELETE FROM public.role_permissions
WHERE role_code='comptable' AND permission_code='fx.rates.set';

CREATE OR REPLACE FUNCTION public.can_review_forex_request(p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL
    AND public.has_rbac_permission('fx.requests.review')
    AND CASE WHEN p_site IS NULL THEN public.has_cross_site_visibility()
             ELSE public.can_access_warehouse(p_site) END
$$;

ALTER POLICY forex_cash_requests_read ON public.forex_cash_requests
USING (
  requested_by=(SELECT auth.uid())
  OR public.can_review_forex_request(warehouse_id)
);

GRANT EXECUTE ON FUNCTION public.can_review_forex_request(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.execute_approved_forex_request(
    p_id uuid, p_usd_register uuid, p_cdf_register uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    pending public.forex_cash_requests%ROWTYPE;
    balance_before numeric;
    basis public.treasury_usd_cost_basis%ROWTYPE;
    v_usd_cost numeric;
BEGIN
    IF actor IS NULL OR NOT public.has_rbac_permission('fx.requests.review') THEN
        RAISE EXCEPTION 'Approbation de change refusée' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
      SELECT FROM public.cash_registers usd JOIN public.cash_registers cdf
        ON cdf.warehouse_id=usd.warehouse_id
      JOIN public.warehouse_locations w ON w.id=usd.warehouse_id AND w.is_active
      WHERE usd.id=p_usd_register AND cdf.id=p_cdf_register
        AND usd.currency='USD' AND cdf.currency='CDF' AND usd.is_active AND cdf.is_active
        AND usd.delivery_driver_id IS NULL AND cdf.delivery_driver_id IS NULL
        AND public.can_access_warehouse(usd.warehouse_id)
      FOR SHARE OF w
    ) THEN RAISE EXCEPTION 'Sélectionnez deux caisses actives du même site' USING ERRCODE='22023'; END IF;
    SELECT * INTO STRICT pending FROM public.forex_cash_requests WHERE id=p_id FOR UPDATE;
    IF pending.executed_at IS NOT NULL THEN
        IF pending.usd_register_id IS DISTINCT FROM p_usd_register
           OR pending.cdf_register_id IS DISTINCT FROM p_cdf_register THEN
            RAISE EXCEPTION 'Cette opération a déjà été exécutée' USING ERRCODE = '22023';
        END IF;
        RETURN;
    END IF;
    -- Always lock the USD register first to follow the other USD settlement paths.
    SELECT current_balance INTO STRICT balance_before FROM public.cash_registers
    WHERE id=p_usd_register AND currency='USD' AND is_active FOR UPDATE;
    PERFORM 1 FROM public.cash_registers
    WHERE id=p_cdf_register AND currency='CDF' AND is_active FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Caisse CDF indisponible' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO basis FROM public.treasury_usd_cost_basis
    WHERE account_kind='cash' AND account_id=p_usd_register FOR UPDATE;
    IF balance_before > 0 AND (NOT FOUND OR basis.needs_reconciliation
      OR basis.usd_balance IS DISTINCT FROM balance_before) THEN
        RAISE EXCEPTION 'Le coût moyen USD de la caisse doit être rapproché' USING ERRCODE = '22023';
    END IF;
    IF NOT pending.buy_usd THEN
        IF balance_before < pending.usd_amount THEN
            RAISE EXCEPTION 'Solde USD insuffisant' USING ERRCODE = '22023';
        END IF;
        v_usd_cost := basis.cost_cdf * pending.usd_amount / balance_before;
    END IF;

    PERFORM public.post_operational_treasury(
        'forex_usd',pending.id,pending.id,'cash',p_usd_register,'USD',
        CASE WHEN pending.buy_usd THEN pending.usd_amount ELSE -pending.usd_amount END);
    PERFORM public.post_operational_treasury(
        'forex_cdf',pending.id,pending.id,'cash',p_cdf_register,'CDF',
        CASE WHEN pending.buy_usd THEN -pending.cdf_amount ELSE pending.cdf_amount END);
    IF pending.buy_usd THEN
        INSERT INTO public.treasury_usd_cost_basis(account_kind,account_id,usd_balance,cost_cdf)
        VALUES ('cash',p_usd_register,balance_before + pending.usd_amount,
            (CASE WHEN balance_before = 0 THEN 0 ELSE basis.cost_cdf END) + pending.cdf_amount)
        ON CONFLICT (account_kind,account_id) DO UPDATE SET
            usd_balance=excluded.usd_balance, cost_cdf=excluded.cost_cdf, needs_reconciliation=false;
    ELSE
        INSERT INTO public.treasury_fx_results(source_type,source_id,reference_value_cdf,settlement_value_cdf)
        VALUES ('forex_usd',pending.id,pending.cdf_amount,v_usd_cost);
    END IF;

    UPDATE public.forex_cash_requests SET approved_by=actor, executed_at=now(),
      usd_register_id=p_usd_register,cdf_register_id=p_cdf_register WHERE id=pending.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.authorize_personnel_cash_payment(p_expense_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE target public.expenses; site uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.daily_control_has_role('comptable') THEN
    RAISE EXCEPTION 'Personnel cash authorization denied' USING ERRCODE='42501';
  END IF;
  SELECT * INTO target FROM public.expenses WHERE id=p_expense_id FOR UPDATE;
  IF target.id IS NULL OR target.status NOT IN ('pending_payment','approved') OR target.approved_by IS NULL THEN
    RAISE EXCEPTION 'Dépense approuvée requise' USING ERRCODE='22023';
  END IF;
  SELECT pe.warehouse_id INTO site FROM public.personnel_payments pp
    JOIN public.personnel_employees pe ON pp.employee_id=pe.id
    WHERE pp.expense_id=p_expense_id;
  site := coalesce(site,target.warehouse_id);
  IF site IS NULL OR NOT public.can_access_warehouse(site) THEN
    RAISE EXCEPTION 'Site de la dépense indisponible' USING ERRCODE='42501';
  END IF;
  INSERT INTO public.personnel_cash_handoffs(expense_id,authorized_by,warehouse_id)
  VALUES(p_expense_id,auth.uid(),site) ON CONFLICT (expense_id) DO NOTHING;
  IF FOUND THEN
    UPDATE public.expenses SET warehouse_id=site,status='pending_payment',updated_at=now() WHERE id=p_expense_id;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.can_cashier_pay_expense(p_expense_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce((
    SELECT public.has_rbac_permission('finance.expenses.pay_site_cash')
      AND e.warehouse_id=public.assigned_warehouse()
      AND e.status IN ('pending_payment','approved','paid','executed')
      AND e.approved_by IS NOT NULL
      AND public.daily_control_has_role('cashier')
      AND NOT public.daily_control_has_role('admin','manager')
      AND EXISTS (SELECT FROM public.personnel_cash_handoffs h
                  WHERE h.expense_id=e.id AND h.warehouse_id=e.warehouse_id
                    AND h.authorized_by<>auth.uid())
    FROM public.expenses e WHERE e.id=p_expense_id
  ), false)
$$;

CREATE OR REPLACE FUNCTION public.confirm_personnel_cash_payment(
  p_expense_id uuid,p_account_id uuid,p_payment_currency text,
  p_expected_rate numeric,p_expected_amount numeric,p_notes jsonb
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE handoff public.personnel_cash_handoffs; target public.expenses;
BEGIN
  SELECT * INTO target FROM public.expenses WHERE id=p_expense_id FOR UPDATE;
  SELECT * INTO handoff FROM public.personnel_cash_handoffs WHERE expense_id=p_expense_id FOR UPDATE;
  IF handoff.expense_id IS NULL OR NOT public.can_cashier_pay_expense(p_expense_id)
     OR NOT EXISTS (SELECT FROM public.cash_registers c
       WHERE c.id=p_account_id AND c.warehouse_id=handoff.warehouse_id
         AND c.is_active AND c.delivery_driver_id IS NULL AND c.currency=p_payment_currency) THEN
    RAISE EXCEPTION 'Personnel cashier confirmation denied' USING ERRCODE='42501';
  END IF;
  IF target.status NOT IN ('paid','executed') THEN
    PERFORM public.require_daily_control_open('cash',handoff.warehouse_id,p_account_id);
  END IF;
  IF public.cash_denominations_total(p_notes) IS DISTINCT FROM p_expected_amount
     OR EXISTS (
       SELECT FROM jsonb_array_elements(p_notes) n
       WHERE NOT ((n->>'denomination')::numeric=ANY(
         CASE p_payment_currency
           WHEN 'CDF' THEN ARRAY[20000,10000,5000,1000,500,200,100,50]::numeric[]
           WHEN 'USD' THEN ARRAY[100,50,20,10,5,2,1,.50,.25,.10,.05,.01]::numeric[]
           ELSE ARRAY[]::numeric[]
         END
       ))
     ) THEN
    RAISE EXCEPTION 'Cash count does not match the disbursement' USING ERRCODE='22023';
  END IF;
  IF target.status IN ('paid','executed') THEN
    IF ROW(handoff.paid_by,handoff.cash_account_id,handoff.notes)
       IS DISTINCT FROM ROW(auth.uid(),p_account_id,p_notes) THEN
      RAISE EXCEPTION 'Personnel expense already paid' USING ERRCODE='22023';
    END IF;
  ELSE
    UPDATE public.personnel_cash_handoffs
      SET paid_by=auth.uid(),cash_account_id=p_account_id,notes=p_notes
      WHERE expense_id=p_expense_id;
  END IF;
  PERFORM public.pay_expense_from_account(p_expense_id,'cash',p_account_id,
    p_payment_currency,p_expected_rate,p_expected_amount);
END;
$$;

ALTER TABLE public.expenses ADD COLUMN settlement_reference text;

CREATE FUNCTION public.settle_expense_from_account(
  p_expense_id uuid,p_kind text,p_account_id uuid,
  p_payment_currency text,p_expected_rate numeric,p_expected_amount numeric,
  p_reference text
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  e public.expenses;
  posted public.operational_treasury_postings;
  quote record;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE id=p_expense_id FOR UPDATE;
  IF auth.uid() IS NULL OR p_kind IS NULL OR NOT (
    (p_kind='cash' AND public.can_cashier_pay_expense(e.id)
      AND EXISTS (SELECT FROM public.personnel_cash_handoffs h WHERE h.expense_id=e.id
        AND h.paid_by=auth.uid() AND h.cash_account_id=p_account_id AND h.notes IS NOT NULL
        AND public.cash_denominations_total(h.notes)=p_expected_amount))
    OR (p_kind='bank' AND public.daily_control_has_role('comptable')
      AND NOT EXISTS (SELECT FROM public.personnel_cash_handoffs h WHERE h.expense_id=e.id))
  ) THEN
    RAISE EXCEPTION 'Paiement refusé : suivez le circuit de règlement de la dépense'
      USING ERRCODE='42501';
  END IF;
  IF p_kind='bank' AND coalesce(length(btrim(p_reference)),0) NOT BETWEEN 1 AND 160 THEN
    RAISE EXCEPTION 'Référence de règlement obligatoire' USING ERRCODE='22023';
  END IF;
  IF e.status IN ('paid','executed') THEN
    SELECT * INTO posted FROM public.operational_treasury_postings
    WHERE source_type='expense' AND source_id=p_expense_id;
    IF FOUND AND e.settlement_reference IS NOT DISTINCT FROM nullif(btrim(p_reference),'')
       AND ROW(posted.account_kind,posted.account_id,posted.currency,
                     posted.applied_exchange_rate,-posted.signed_amount)
       IS NOT DISTINCT FROM ROW(p_kind,p_account_id,p_payment_currency,
                                p_expected_rate,p_expected_amount) THEN
      RETURN;
    END IF;
    RAISE EXCEPTION 'Expense already paid' USING ERRCODE='22023';
  END IF;

  SELECT * INTO quote FROM public.list_expense_payment_accounts(p_expense_id) q
    WHERE q.kind=p_kind AND q.id=p_account_id;
  IF NOT FOUND OR quote.currency IS DISTINCT FROM p_payment_currency THEN
    RAISE EXCEPTION 'Payment account unavailable' USING ERRCODE='22023';
  END IF;
  IF quote.payment_amount IS NULL OR quote.payment_amount<=0
      OR quote.payment_amount>=1e16
      OR quote.rate IS DISTINCT FROM p_expected_rate
      OR quote.payment_amount IS DISTINCT FROM p_expected_amount THEN
    RAISE EXCEPTION 'Payment quote changed or unavailable' USING ERRCODE='22023';
  END IF;

  PERFORM public.post_operational_treasury('expense',e.id,e.id,
    p_kind,p_account_id,quote.currency,-quote.payment_amount);
  UPDATE public.operational_treasury_postings
    SET document_currency=e.currency,document_amount=e.amount,
        applied_exchange_rate=quote.rate,
        payment_method=CASE WHEN p_kind='cash' THEN 'cash'
          ELSE (SELECT account_channel FROM public.bank_accounts WHERE id=p_account_id) END
    WHERE source_type='expense' AND source_id=e.id;
  UPDATE public.expenses SET status='paid',paid_by=auth.uid(),paid_at=now(),updated_at=now(),
      settlement_reference=nullif(btrim(p_reference),'')
    WHERE id=e.id;
  INSERT INTO public.expense_approval_history(expense_id,action,performed_by,comment)
    VALUES(e.id,'paid',auth.uid(),nullif(btrim(p_reference),''));
END;
$$;

REVOKE ALL ON FUNCTION public.settle_expense_from_account(uuid,text,uuid,text,numeric,numeric,text)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.settle_expense_from_account(uuid,text,uuid,text,numeric,numeric,text)
 TO authenticated;

CREATE OR REPLACE FUNCTION public.pay_expense_from_account(
  p_expense_id uuid,p_kind text,p_account_id uuid,
  p_payment_currency text,p_expected_rate numeric,p_expected_amount numeric
)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $$
  SELECT public.settle_expense_from_account(p_expense_id,p_kind,p_account_id,
    p_payment_currency,p_expected_rate,p_expected_amount,NULL);
$$;


CREATE OR REPLACE FUNCTION public.review_daily_cash_transfer(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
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
 BEGIN
   PERFORM public.require_cash_available(t.source_id,t.amount);
 EXCEPTION WHEN object_not_in_prerequisite_state THEN
   RAISE EXCEPTION 'Caisse source · %', SQLERRM USING ERRCODE='55000';
 END;
 IF t.kind='inter_sites' THEN
   BEGIN
     PERFORM public.require_cash_available(t.destination_cash_id,0);
   EXCEPTION WHEN object_not_in_prerequisite_state THEN
     RAISE EXCEPTION 'Caisse destinataire · %', SQLERRM USING ERRCODE='55000';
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


CREATE FUNCTION public.submit_cash_register_opening(
  p_id uuid,p_site uuid,p_counts jsonb,p_reason text,p_responsible uuid,p_comment text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE request_id uuid; existing public.daily_control_sessions;
BEGIN
  SELECT * INTO existing FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
  IF FOUND THEN
    IF existing.initiated_by=auth.uid() AND existing.warehouse_id=p_site
       AND existing.cash_register_id IS NOT NULL
       AND ROW(existing.opening_variance_reason,existing.opening_responsible_id,existing.opening_variance_comment)
           IS NOT DISTINCT FROM ROW(p_reason,p_responsible,nullif(btrim(p_comment),''))
       AND p_counts=(SELECT jsonb_object_agg(l.cash_register_id,l.opening_notes)
                     FROM public.daily_control_cash_lines l WHERE l.session_id=p_id)
    THEN RETURN p_id; END IF;
    RAISE EXCEPTION 'Référence d’ouverture déjà utilisée' USING ERRCODE='22023';
  END IF;
  request_id:=public.submit_daily_control_opening(p_id,'cash',p_site,p_counts);
  IF EXISTS (SELECT FROM public.daily_control_cash_lines l WHERE l.session_id=request_id
             AND l.opening_theoretical<>l.opening_amount) THEN
    IF p_reason NOT IN ('casse','erreur_saisie','vol','autre')
       OR p_reason IS NULL OR NOT public.daily_cash_variance_responsible(p_site,p_responsible)
       OR coalesce(length(btrim(p_comment)),0) NOT BETWEEN 1 AND 500 THEN
      RAISE EXCEPTION 'Motif, explication et responsable du site obligatoires en cas d’écart'
        USING ERRCODE='22023';
    END IF;
    UPDATE public.daily_control_sessions SET opening_variance_reason=p_reason,
      opening_responsible_id=p_responsible,opening_variance_comment=btrim(p_comment)
    WHERE id=request_id;
  END IF;
  RETURN request_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_cash_register_opening(uuid,uuid,jsonb,text,uuid,text)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.submit_cash_register_opening(uuid,uuid,jsonb,text,uuid,text)
 TO authenticated;

CREATE OR REPLACE FUNCTION public.submit_cash_register_closing(p_id uuid,p_counts jsonb,
 p_reason text DEFAULT NULL,p_responsible uuid DEFAULT NULL,p_comment text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; comment_text text:=nullif(btrim(p_comment),'');
BEGIN
 SELECT * INTO s FROM public.daily_control_sessions WHERE id=p_id;
 IF s.cash_register_id IS NULL OR s.initiated_by IS DISTINCT FROM auth.uid()
     OR NOT public.can_access_warehouse(s.warehouse_id)
     OR NOT public.daily_control_has_role('cashier') THEN
   RAISE EXCEPTION 'Clôture de caisse hors périmètre' USING ERRCODE='42501';
 END IF;
 -- Use the same lock order as the shared closing RPC.
 PERFORM FROM public.cash_registers WHERE id=s.cash_register_id FOR UPDATE;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.status='pending_closing_approval' AND
    (s.variance_responsible_id IS DISTINCT FROM p_responsible OR s.variance_comment IS DISTINCT FROM comment_text)
 THEN RAISE EXCEPTION 'La clôture a déjà été soumise' USING ERRCODE='55000'; END IF;
 IF s.status='open' THEN
   UPDATE public.daily_control_sessions SET variance_responsible_id=p_responsible,
     variance_comment=comment_text WHERE id=p_id;
 END IF;
 PERFORM public.submit_daily_control_closing_internal(p_id,p_counts,p_reason);
 IF coalesce(length(comment_text),0) NOT BETWEEN 1 AND 500
    AND EXISTS (SELECT FROM public.daily_control_cash_lines WHERE session_id=p_id AND variance<>0)
 THEN RAISE EXCEPTION 'Expliquez l’écart de clôture' USING ERRCODE='22023'; END IF;
END
$$;


CREATE FUNCTION public.require_explained_cash_opening()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  IF NEW.opening_amount<>NEW.opening_theoretical AND EXISTS (
    SELECT FROM public.daily_control_sessions s
    WHERE s.id=NEW.session_id AND s.cash_register_id IS NOT NULL
      AND s.status IN ('pending_opening_approval','open')
      AND (
        s.opening_variance_reason IS NULL
        OR NOT public.daily_cash_variance_responsible(s.warehouse_id,s.opening_responsible_id)
        OR coalesce(length(btrim(s.opening_variance_comment)),0) NOT BETWEEN 1 AND 500
      )
  ) THEN
    RAISE EXCEPTION 'Motif, explication et responsable du site obligatoires en cas d’écart'
      USING ERRCODE='22023';
  END IF;
  RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER require_explained_cash_opening
AFTER INSERT ON public.daily_control_cash_lines
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION public.require_explained_cash_opening();

REVOKE ALL ON FUNCTION public.require_explained_cash_opening() FROM PUBLIC,anon,authenticated;


CREATE FUNCTION public.list_expense_requesters(p_ids uuid[])
RETURNS TABLE(expense_id uuid,full_name text,cash_handoff boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
  SELECT e.id,p.full_name::text,h.expense_id IS NOT NULL
  FROM public.expenses e
  LEFT JOIN public.user_profiles p ON p.id=e.requested_by
  LEFT JOIN public.personnel_cash_handoffs h ON h.expense_id=e.id
  WHERE e.id=ANY(p_ids)
    AND auth.uid() IS NOT NULL
    AND (
      e.requested_by=auth.uid()
      OR (public.can_access_warehouse(e.warehouse_id) AND
          (public.has_rbac_permission('finance.expenses.approve')
          OR public.daily_control_has_role('comptable')))
      OR public.can_cashier_pay_expense(e.id)
    )
$$;
REVOKE ALL ON FUNCTION public.list_expense_requesters(uuid[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_expense_requesters(uuid[]) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_expense_activity(p_expense_id uuid)
RETURNS TABLE(action text,actor_name text,actor_id uuid,created_at timestamptz,comment text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE e public.expenses;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE id=p_expense_id;
  IF e.id IS NULL OR auth.uid() IS NULL OR NOT coalesce(
    e.requested_by=auth.uid()
    OR (public.can_access_warehouse(e.warehouse_id)
        AND public.has_rbac_permission('finance.expenses.approve'))
    OR (public.can_access_warehouse(e.warehouse_id)
        AND public.daily_control_has_role('comptable')
        AND e.status IN ('pending_payment','approved','paid','executed'))
    OR public.can_cashier_pay_expense(e.id),false) THEN
    RAISE EXCEPTION 'Expense activity denied' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT h.action::text,u.full_name::text,h.performed_by,h.created_at,h.comment
    FROM public.expense_approval_history h
    LEFT JOIN public.user_profiles u ON u.id=h.performed_by
    WHERE h.expense_id=p_expense_id
    UNION ALL
    SELECT j.impact_summary,p.full_name::text,p.id,j.operation_date,
           concat_ws(' · ',j.metadata->>'motif',j.metadata->>'commentaire',
                     'Session '||j.reference_document)
    FROM public.operation_journal j
    LEFT JOIN public.user_profiles p ON p.id=e.requested_by
    WHERE j.source_id=e.id AND j.source_table='daily_control_sessions'
      AND j.operation_type IN ('perte_caisse','perte_stock')
    ORDER BY 4;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_personnel_cash_disbursement()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  IF NEW.status IN ('paid','executed') AND OLD.status IS DISTINCT FROM NEW.status
     AND EXISTS (SELECT FROM public.personnel_payments p WHERE p.expense_id=NEW.id)
     AND NOT EXISTS (SELECT FROM public.personnel_cash_handoffs h
       WHERE h.expense_id=NEW.id AND h.paid_by=auth.uid()
         AND h.notes IS NOT NULL AND h.cash_account_id IS NOT NULL)
     AND NOT (
       public.daily_control_has_role('comptable') AND NEW.settlement_reference IS NOT NULL
       AND EXISTS (SELECT FROM public.operational_treasury_postings p
         WHERE p.source_type='expense' AND p.source_id=NEW.id AND p.account_kind='bank')
     )
  THEN RAISE EXCEPTION 'Règlement du personnel non confirmé' USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.review_cash_register_opening(p_id uuid,p_approve boolean,
 p_rejection text DEFAULT NULL,p_motive text DEFAULT NULL,p_responsible uuid DEFAULT NULL,p_comment text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
   RAISE EXCEPTION 'Approbation réservée au Comptable' USING ERRCODE='42501';
 END IF;
 IF p_approve THEN
   UPDATE public.daily_control_sessions
     SET opening_variance_reason=coalesce(opening_variance_reason,p_motive),
         opening_responsible_id=coalesce(p_responsible,opening_responsible_id),
         opening_variance_comment=coalesce(opening_variance_comment,nullif(btrim(p_comment),''))
   WHERE id=p_id AND cash_register_id IS NOT NULL AND status='pending_opening_approval'
     AND EXISTS (SELECT FROM public.daily_control_cash_lines l
                 WHERE l.session_id=p_id AND l.opening_amount<>l.opening_theoretical);
 END IF;
 PERFORM public.review_daily_control_opening(p_id,p_approve,p_rejection);
END
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
