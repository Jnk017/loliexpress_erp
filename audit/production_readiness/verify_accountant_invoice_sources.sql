BEGIN;
CREATE TEMP TABLE qa_actors AS SELECT id, role FROM public.user_profiles
WHERE email IN ('admin@loliexpress.test','comptable@loliexpress.test','client-a@loliexpress.test')
  AND is_active AND NOT must_change_password;
GRANT SELECT ON qa_actors TO authenticated;
SELECT set_config('request.jwt.claim.sub',id::text,true) FROM qa_actors WHERE role='admin';
CREATE TEMP TABLE qa_sources AS SELECT gen_random_uuid() AS customer_id, gen_random_uuid() AS product_id, active
FROM (VALUES (true),(false)) AS flags(active);
GRANT SELECT ON qa_sources TO authenticated;
INSERT INTO public.customers(id, company_name, contact_person, email, phone, is_active)
SELECT customer_id,'Gate invoice source','QA',customer_id::text||'@example.invalid','000',active FROM qa_sources;
INSERT INTO public.products(id, sku, name, unit_price, currency, is_active)
SELECT product_id,product_id::text,'Gate invoice source',1,'CDF',active FROM qa_sources;
SET LOCAL ROLE authenticated;
DO $check$
BEGIN
  PERFORM set_config('request.jwt.claim.sub',id::text,true) FROM qa_actors WHERE role='comptable';
  IF NOT public.is_comptable()
     OR NOT EXISTS (SELECT 1 FROM public.customers c JOIN qa_sources q ON q.customer_id=c.id WHERE q.active)
     OR EXISTS (SELECT 1 FROM public.customers c JOIN qa_sources q ON q.customer_id=c.id WHERE NOT q.active)
     OR NOT EXISTS (SELECT 1 FROM public.products p JOIN qa_sources q ON q.product_id=p.id WHERE q.active)
     OR EXISTS (SELECT 1 FROM public.products p JOIN qa_sources q ON q.product_id=p.id WHERE NOT q.active)
     OR has_column_privilege(current_user,'public.products','cost_price','SELECT') THEN
    RAISE EXCEPTION 'Incorrect accounting source visibility';
  END IF;
  PERFORM set_config('request.jwt.claim.sub',id::text,true) FROM qa_actors WHERE role='b2b_customer';
  IF NOT public.is_b2b_customer()
     OR EXISTS (SELECT 1 FROM public.customers c JOIN qa_sources q ON q.customer_id=c.id) THEN
    RAISE EXCEPTION 'B2B customer must not read unrelated customers';
  END IF;
END;
$check$;
SELECT true AS accountant_invoice_sources_pass;
ROLLBACK;
