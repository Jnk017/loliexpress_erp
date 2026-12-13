BEGIN;

-- Capture a site when a request is created. Existing unassigned history is
-- finance-only until its origin is known.
ALTER TABLE public.expenses ADD COLUMN warehouse_id uuid
  REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;

CREATE FUNCTION public.set_expense_warehouse()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF auth.uid() IS NOT NULL THEN
    NEW.warehouse_id := public.assigned_warehouse();
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.set_expense_warehouse() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER set_expense_warehouse BEFORE INSERT ON public.expenses
  FOR EACH ROW EXECUTE FUNCTION public.set_expense_warehouse();

INSERT INTO public.permissions(code) VALUES ('finance.expenses.pay_site_cash');
INSERT INTO public.role_permissions(role_code,permission_code)
  VALUES ('cashier','finance.expenses.pay_site_cash');

CREATE FUNCTION public.can_cashier_pay_expense(p_expense_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce((
    SELECT public.has_rbac_permission('finance.expenses.pay_site_cash')
    AND e.warehouse_id = public.assigned_warehouse()
    AND e.status IN ('pending_payment','approved','paid','executed')
    AND e.approved_by IS NOT NULL
    AND lower(btrim(e.category)) <> 'personnel'
    AND NOT EXISTS (SELECT FROM public.personnel_payments p WHERE p.expense_id=e.id)
    FROM public.expenses e WHERE e.id=p_expense_id
  ),false)
$$;
REVOKE ALL ON FUNCTION public.can_cashier_pay_expense(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_cashier_pay_expense(uuid) TO authenticated;

CREATE POLICY cashier_read_site_expenses ON public.expenses FOR SELECT TO authenticated
  USING (public.can_cashier_pay_expense(id));

CREATE FUNCTION public.list_expense_payment_accounts(p_expense_id uuid)
RETURNS TABLE (
  kind text, id uuid, name text, currency text, balance numeric,
  rate numeric, payment_amount numeric
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  e public.expenses;
  finance boolean := public.has_rbac_permission('finance.expenses.pay');
  buyer numeric;
  seller numeric;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE expenses.id=p_expense_id;
  IF auth.uid() IS NULL OR (NOT finance AND NOT public.can_cashier_pay_expense(e.id)) THEN
    RAISE EXCEPTION 'Expense payment denied' USING ERRCODE='42501';
  END IF;
  IF e.id IS NULL OR coalesce(e.status,'') NOT IN ('pending_payment','approved') OR e.approved_by IS NULL
    OR coalesce(e.currency,'') NOT IN ('USD','CDF') OR e.amount IS NULL OR e.amount <= 0 THEN
    RAISE EXCEPTION 'Approved unpaid expense required' USING ERRCODE='22023';
  END IF;

  SELECT x.buyer_rate,x.seller_rate INTO buyer,seller
  FROM public.exchange_rates x WHERE x.currency_pair='USD/CDF' AND x.effective_at<=now()
  ORDER BY x.effective_at DESC,x.id DESC LIMIT 1;
  RETURN QUERY
    WITH accounts AS (
      SELECT 'cash'::text AS account_kind, c.id, c.name::text AS account_name,
          c.currency,c.current_balance
        FROM public.cash_registers c
        WHERE c.is_active AND c.delivery_driver_id IS NULL
          AND public.can_access_warehouse(c.warehouse_id)
          AND (finance OR c.warehouse_id=e.warehouse_id)
      UNION ALL
      SELECT 'bank'::text,b.id,b.account_name::text,b.currency,b.current_balance
        FROM public.bank_accounts b WHERE b.is_active AND finance
    ), quoted AS (
      SELECT a.*, CASE WHEN a.currency=e.currency THEN NULL
             WHEN e.currency='USD' THEN seller ELSE buyer END AS applied_rate
        FROM accounts a WHERE a.currency IN ('USD','CDF')
    )
    SELECT q.account_kind,q.id,q.account_name,q.currency,q.current_balance,q.applied_rate,
      CASE WHEN q.currency=e.currency THEN e.amount
           WHEN q.applied_rate>0 AND q.applied_rate<'Infinity'::numeric THEN
             round(CASE WHEN e.currency='USD' THEN e.amount*q.applied_rate
                        ELSE e.amount/q.applied_rate END,2)
      END
    FROM quoted q ORDER BY (q.currency=e.currency) DESC,q.account_kind,q.account_name,q.id;
END;
$$;

CREATE FUNCTION public.pay_expense_from_account(
  p_expense_id uuid,p_kind text,p_account_id uuid,
  p_payment_currency text,p_expected_rate numeric,p_expected_amount numeric
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  e public.expenses;
  posted public.operational_treasury_postings;
  quote record;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE id=p_expense_id FOR UPDATE;
  IF auth.uid() IS NULL OR (NOT public.has_rbac_permission('finance.expenses.pay')
      AND NOT public.can_cashier_pay_expense(e.id)) THEN
    RAISE EXCEPTION 'Expense payment denied' USING ERRCODE='42501';
  END IF;
  IF e.status IN ('paid','executed') THEN
    SELECT * INTO posted FROM public.operational_treasury_postings
    WHERE source_type='expense' AND source_id=p_expense_id;
    IF FOUND AND ROW(posted.account_kind,posted.account_id,posted.currency,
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
  UPDATE public.expenses SET status='paid',paid_by=auth.uid(),paid_at=now(),updated_at=now()
    WHERE id=e.id;
  INSERT INTO public.expense_approval_history(expense_id,action,performed_by)
    VALUES(e.id,'paid',auth.uid());
END;
$$;

-- Keep existing clients working for same-currency settlements.
CREATE OR REPLACE FUNCTION public.pay_expense_from_account(
  p_expense_id uuid,p_kind text,p_account_id uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE e public.expenses;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE id=p_expense_id;
  PERFORM public.pay_expense_from_account(p_expense_id,p_kind,p_account_id,e.currency,NULL,e.amount);
END;
$$;

CREATE FUNCTION public.get_expense_activity(p_expense_id uuid)
RETURNS TABLE(action text,actor_name text,actor_id uuid,created_at timestamptz,comment text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE e public.expenses;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE id=p_expense_id;
  IF e.id IS NULL OR auth.uid() IS NULL OR NOT coalesce(
    e.requested_by=auth.uid() OR public.has_rbac_permission('finance.expenses.approve')
    OR (public.has_rbac_permission('finance.expenses.pay')
        AND e.status IN ('pending_payment','approved','paid','executed'))
    OR public.can_cashier_pay_expense(e.id),false) THEN
    RAISE EXCEPTION 'Expense activity denied' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT h.action::text,u.full_name::text,h.performed_by,h.created_at,h.comment
    FROM public.expense_approval_history h
    LEFT JOIN public.user_profiles u ON u.id=h.performed_by
    WHERE h.expense_id=p_expense_id ORDER BY h.created_at,h.id;
END;
$$;

REVOKE ALL ON FUNCTION public.list_expense_payment_accounts(uuid),
  public.pay_expense_from_account(uuid,text,uuid,text,numeric,numeric),
  public.get_expense_activity(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.list_expense_payment_accounts(uuid),
  public.pay_expense_from_account(uuid,text,uuid,text,numeric,numeric),
  public.get_expense_activity(uuid) TO authenticated;

COMMIT;
