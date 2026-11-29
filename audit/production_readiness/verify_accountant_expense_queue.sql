BEGIN;
CREATE TEMP TABLE qa_actors AS
SELECT id, role FROM public.user_profiles
WHERE email IN ('admin@loliexpress.test','comptable@loliexpress.test','client-a@loliexpress.test')
  AND is_active AND NOT must_change_password;
GRANT SELECT ON qa_actors TO authenticated;
SELECT set_config('request.jwt.claim.sub',id::text,true) FROM qa_actors WHERE role='admin';
CREATE TEMP TABLE qa_expense_ids AS
SELECT gen_random_uuid() AS id, status
FROM (VALUES ('pending_approval'), ('pending_payment')) AS fixtures(status);
GRANT SELECT ON qa_expense_ids TO authenticated;
INSERT INTO public.expenses(id,category,description,amount,expense_date,currency,status,requested_by,created_by,approved_by)
SELECT id,'QA','Gate expense queue',1,current_date,'CDF',status,auth.uid(),auth.uid(),auth.uid()
FROM qa_expense_ids;
SET LOCAL ROLE authenticated;
DO $verify$
DECLARE
  affected integer;
BEGIN
  PERFORM set_config('request.jwt.claim.sub',id::text,true) FROM qa_actors WHERE role='comptable';
  IF NOT public.is_comptable()
     OR (SELECT count(*) FROM public.expenses e JOIN qa_expense_ids f USING (id)) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.expenses e JOIN qa_expense_ids f USING (id) WHERE f.status='pending_payment') THEN
    RAISE EXCEPTION 'Accountants must see the approved fixture only';
  END IF;
  UPDATE public.expenses SET status='paid' WHERE id IN (SELECT id FROM qa_expense_ids);
  GET DIAGNOSTICS affected = ROW_COUNT;
  IF affected <> 0 THEN
    RAISE EXCEPTION 'Accountants must use the payment RPC';
  END IF;
  PERFORM set_config('request.jwt.claim.sub',id::text,true) FROM qa_actors WHERE role='b2b_customer';
  IF NOT public.is_b2b_customer() OR EXISTS (SELECT 1 FROM public.expenses e JOIN qa_expense_ids f USING (id)) THEN
    RAISE EXCEPTION 'B2B customers must not read private expenses';
  END IF;
END;
$verify$;
SELECT true AS accountant_expense_queue_pass;
ROLLBACK;
