BEGIN;

INSERT INTO public.permissions(code) VALUES ('finance.expenses.request');
INSERT INTO public.role_permissions(role_code,permission_code)
SELECT role_code,'finance.expenses.request' FROM (VALUES
 ('admin'),('manager'),('cashier'),('sales_rep'),('comptable'),('warehouse_staff'),
 ('acheteur'),('delivery_agent'),('waiter'),('chef')
) AS staff(role_code);

CREATE TABLE public.expense_categories (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    label text NOT NULL CHECK (char_length(btrim(label)) BETWEEN 1 AND 100)
);
CREATE UNIQUE INDEX expense_category_normalized ON public.expense_categories (lower(btrim(label)));
ALTER TABLE public.expense_categories ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.expense_categories FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.expense_categories TO authenticated;
INSERT INTO public.expense_categories(label) VALUES ('Transport'),('Fournitures'),('Entretien');
INSERT INTO public.expense_categories(label)
SELECT DISTINCT btrim(category) FROM public.expenses
WHERE char_length(btrim(category)) BETWEEN 1 AND 100
ON CONFLICT DO NOTHING;
CREATE POLICY staff_read_expense_categories ON public.expense_categories
FOR SELECT TO authenticated USING (public.has_rbac_permission('finance.expenses.request'));

REVOKE INSERT, UPDATE ON public.expenses FROM PUBLIC, anon, authenticated;
CREATE POLICY staff_read_own_expenses ON public.expenses
FOR SELECT TO authenticated USING (
    requested_by=(SELECT auth.uid()) AND public.has_rbac_permission('finance.expenses.request')
);
CREATE POLICY staff_read_own_expense_history ON public.expense_approval_history
FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.expenses e
    WHERE e.id=expense_approval_history.expense_id AND e.requested_by=(SELECT auth.uid()))
);
REVOKE INSERT, UPDATE, DELETE ON public.expense_approval_history FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.create_expense_category(p_label text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE category_id uuid;
BEGIN
  IF NOT public.has_rbac_permission('finance.expenses.request') THEN
    RAISE EXCEPTION 'Expense request denied' USING ERRCODE='42501';
  END IF;
  IF coalesce(char_length(btrim(p_label)),0) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Invalid expense category' USING ERRCODE='22023';
  END IF;
  INSERT INTO public.expense_categories(label) VALUES (btrim(p_label))
    ON CONFLICT ((lower(btrim(label)))) DO NOTHING RETURNING id INTO category_id;
  IF category_id IS NULL THEN
    SELECT id INTO category_id FROM public.expense_categories
    WHERE lower(btrim(label))=lower(btrim(p_label));
  END IF;
  RETURN category_id;
END;
$$;

CREATE FUNCTION public.submit_expense_request(
    p_category_id uuid, p_description text, p_amount numeric, p_currency text,
    p_beneficiary text, p_urgency text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE request_id uuid; category_label text;
BEGIN
  IF NOT public.has_rbac_permission('finance.expenses.request') THEN
    RAISE EXCEPTION 'Expense request denied' USING ERRCODE='42501';
  END IF;
  IF coalesce(char_length(btrim(p_description)),0) NOT BETWEEN 1 AND 500
    OR coalesce(char_length(btrim(p_beneficiary)),0)>160
    OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity')
    OR p_amount<=0 OR p_amount>=1e10 OR p_amount<>round(p_amount,2)
    OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
    OR p_urgency IS NULL OR p_urgency NOT IN ('low','normal','high','urgent') THEN
    RAISE EXCEPTION 'Invalid expense request' USING ERRCODE='22023';
  END IF;
  SELECT label INTO category_label FROM public.expense_categories WHERE id=p_category_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown expense category' USING ERRCODE='22023'; END IF;
  INSERT INTO public.expenses(category,description,amount,currency,status,requested_by,
      created_by,expense_date,beneficiary,urgency)
  VALUES (category_label,btrim(p_description),p_amount,p_currency,'pending_approval',
      auth.uid(),auth.uid(),timezone('Africa/Kinshasa',now())::date,nullif(btrim(p_beneficiary),''),p_urgency)
  RETURNING id INTO request_id;
  INSERT INTO public.expense_approval_history(expense_id,action,performed_by)
  VALUES(request_id,'submitted',auth.uid());
  RETURN request_id;
END;
$$;

CREATE FUNCTION public.review_expense_request(p_expense_id uuid,p_approve boolean,p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('finance.expenses.approve') THEN
    RAISE EXCEPTION 'Expense review denied' USING ERRCODE='42501';
  END IF;
  IF p_approve IS NULL OR coalesce(char_length(btrim(p_comment)),0)>500
     OR (NOT p_approve AND nullif(btrim(p_comment),'') IS NULL) THEN
    RAISE EXCEPTION 'Invalid expense decision' USING ERRCODE='22023';
  END IF;
  UPDATE public.expenses SET
      status=CASE WHEN p_approve THEN 'pending_payment' ELSE 'rejected' END,
      approved_by=CASE WHEN p_approve THEN auth.uid() END,
      approved_at=CASE WHEN p_approve THEN now() END,
      rejection_reason=CASE WHEN NOT p_approve THEN btrim(p_comment) END,
      updated_at=now()
  WHERE id=p_expense_id AND status='pending_approval';
  IF NOT FOUND THEN RAISE EXCEPTION 'Pending expense required' USING ERRCODE='22023'; END IF;
  INSERT INTO public.expense_approval_history(expense_id,action,performed_by,comment)
  VALUES (p_expense_id,CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    auth.uid(),nullif(btrim(p_comment),''));
END;
$$;

REVOKE ALL ON FUNCTION public.create_expense_category(text),
    public.submit_expense_request(uuid,text,numeric,text,text,text),
    public.review_expense_request(uuid,boolean,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_expense_category(text),
    public.submit_expense_request(uuid,text,numeric,text,text,text),
    public.review_expense_request(uuid,boolean,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.pay_expense_from_account(
  p_expense_id uuid,p_kind text,p_account_id uuid
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE expense public.expenses%ROWTYPE;
BEGIN
  IF NOT public.has_rbac_permission('finance.expenses.pay') THEN
    RAISE EXCEPTION 'Expense payment denied' USING ERRCODE='42501';
  END IF;
  SELECT * INTO STRICT expense FROM public.expenses WHERE id=p_expense_id FOR UPDATE;
  IF expense.status IN ('paid','executed') AND EXISTS (
    SELECT FROM public.operational_treasury_postings WHERE source_type='expense' AND source_id=p_expense_id
  ) THEN
    PERFORM public.post_operational_treasury('expense',expense.id,expense.id,
      p_kind,p_account_id,expense.currency,-expense.amount);
    RETURN;
  END IF;
  IF coalesce(expense.status,'') NOT IN ('pending_payment','approved') OR expense.approved_by IS NULL
    OR expense.amount IS NULL OR expense.amount<=0
    OR expense.amount::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Approved unpaid expense required' USING ERRCODE='22023';
  END IF;
  PERFORM public.post_operational_treasury('expense',expense.id,expense.id,
    p_kind,p_account_id,expense.currency,-expense.amount);
  UPDATE public.expenses SET status='paid',paid_by=auth.uid(),paid_at=now(),updated_at=now()
    WHERE id=p_expense_id;
  INSERT INTO public.expense_approval_history(expense_id,action,performed_by)
    VALUES (p_expense_id,'paid',auth.uid());
END;
$fn$;

COMMIT;
