CREATE TABLE public.personnel_cash_handoffs (
  expense_id uuid PRIMARY KEY REFERENCES public.expenses(id) ON DELETE RESTRICT,
  authorized_by uuid NOT NULL REFERENCES public.user_profiles(id),
  authorized_at timestamptz NOT NULL DEFAULT now(),
  warehouse_id uuid NOT NULL REFERENCES public.warehouse_locations(id),
  paid_by uuid REFERENCES public.user_profiles(id),
  cash_account_id uuid REFERENCES public.cash_registers(id),
  notes jsonb
);
ALTER TABLE public.personnel_cash_handoffs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.personnel_cash_handoffs FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.authorize_personnel_cash_payment(p_expense_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE target public.expenses; site uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('personnel.manage')
     OR NOT public.has_rbac_permission('finance.expenses.pay') THEN
    RAISE EXCEPTION 'Personnel cash authorization denied' USING ERRCODE='42501';
  END IF;
  SELECT * INTO target FROM public.expenses WHERE id=p_expense_id FOR UPDATE;
  IF target.status NOT IN ('pending_payment','approved') OR target.approved_by IS NULL THEN
    RAISE EXCEPTION 'Approved personnel expense required' USING ERRCODE='22023';
  END IF;
  SELECT pe.warehouse_id INTO site FROM public.personnel_payments pp
    JOIN public.personnel_employees pe ON pp.employee_id=pe.id
    WHERE pp.expense_id=p_expense_id;
  IF site IS NULL OR NOT public.can_access_warehouse(site) THEN
    RAISE EXCEPTION 'Employee site unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO public.personnel_cash_handoffs(expense_id,authorized_by,warehouse_id)
  VALUES(p_expense_id,auth.uid(),site) ON CONFLICT (expense_id) DO NOTHING;
  IF FOUND THEN
    UPDATE public.expenses SET warehouse_id=site,updated_at=now() WHERE id=p_expense_id;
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
      AND (
        (lower(btrim(e.category))<>'personnel'
         AND NOT EXISTS (SELECT FROM public.personnel_payments p WHERE p.expense_id=e.id))
        OR EXISTS (SELECT FROM public.personnel_cash_handoffs h
                   WHERE h.expense_id=e.id AND h.warehouse_id=e.warehouse_id
                     AND h.authorized_by<>auth.uid())
      )
    FROM public.expenses e WHERE e.id=p_expense_id
  ), false)
$$;

CREATE FUNCTION public.guard_personnel_cash_disbursement()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NEW.status IN ('paid','executed')
     AND OLD.status IS DISTINCT FROM NEW.status
     AND EXISTS (SELECT FROM public.personnel_payments p WHERE p.expense_id=NEW.id)
     AND NOT EXISTS (SELECT FROM public.personnel_cash_handoffs h
       WHERE h.expense_id=NEW.id AND h.paid_by=auth.uid()
         AND h.notes IS NOT NULL AND h.cash_account_id IS NOT NULL)
  THEN
    RAISE EXCEPTION 'Personnel payment requires cashier confirmation and cash count'
      USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER guard_personnel_cash_disbursement BEFORE UPDATE OF status ON public.expenses
FOR EACH ROW EXECUTE FUNCTION public.guard_personnel_cash_disbursement();

CREATE FUNCTION public.confirm_personnel_cash_payment(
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

REVOKE ALL ON FUNCTION public.guard_personnel_cash_disbursement(),
  public.authorize_personnel_cash_payment(uuid),
  public.confirm_personnel_cash_payment(uuid,uuid,text,numeric,numeric,jsonb)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.authorize_personnel_cash_payment(uuid),
  public.confirm_personnel_cash_payment(uuid,uuid,text,numeric,numeric,jsonb)
TO authenticated;
