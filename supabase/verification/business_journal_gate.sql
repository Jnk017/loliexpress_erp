BEGIN;
DO $$
DECLARE
 a uuid; manager uuid:=gen_random_uuid(); cashier uuid; b2b uuid; buyer uuid;
 sa uuid; sb uuid; own_customer uuid; other_customer uuid;
 marker text:='UAT-JOURNAL-'||gen_random_uuid()::text;
BEGIN
 SELECT id INTO STRICT a FROM public.user_profiles WHERE email='uat-admin@loliexpress.test';
 SELECT id INTO STRICT cashier FROM public.user_profiles WHERE email='uat-cashier@loliexpress.test';
 SELECT id INTO STRICT buyer FROM public.user_profiles WHERE email='uat-acheteur@loliexpress.test';
 SELECT id INTO STRICT b2b FROM public.user_profiles WHERE email='uat-b2b-customer@loliexpress.test';
 SELECT id INTO STRICT sa FROM public.warehouse_locations WHERE name='ISPT KIN';
 SELECT id INTO sb FROM public.warehouse_locations WHERE id<>sa AND is_active AND stock_purpose='resale' LIMIT 1;
 SELECT id INTO STRICT own_customer FROM public.customers WHERE user_id=b2b AND is_active;
 SELECT id INTO other_customer FROM public.customers WHERE id<>own_customer LIMIT 1;
 IF sb IS NULL OR other_customer IS NULL THEN RAISE EXCEPTION 'Missing data for isolation test'; END IF;
 INSERT INTO auth.users(id,email,email_confirmed_at) VALUES(manager,manager::text||'@uat-journal.test',now());
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
 PERFORM public.admin_update_user_access(manager,'Gérant recette journal',NULL,NULL,NULL,ARRAY['site_manager'],ARRAY[sa]);
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,direction,warehouse_id,actor_user_id,customer_id,source_table,source_id,event,impact_summary,currency,amount)
 SELECT now(),kind,marker,'internal',site,actor,customer,'uat_fixture',gen_random_uuid(),'recorded','Essai',currency,42
 FROM (VALUES ('encaissement',sa,cashier,own_customer,'CDF'),
              ('facture',sa,buyer,other_customer,'USD'),
              ('achat',sb,cashier,NULL,'CDF'),
              ('facture',sb,buyer,other_customer,'CDF')) v(kind,site,actor,customer,currency);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF (SELECT count(*) FROM public.get_operation_journal(p_start=>now()-interval '1 second',p_end=>now()+interval '1 second') WHERE reference_document=marker)<>4
 THEN RAISE EXCEPTION 'Admin scope'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager,'role','authenticated')::text,true);
 IF (SELECT count(*) FROM public.operation_journal WHERE reference_document=marker)<>2 OR
    EXISTS(SELECT FROM public.get_operation_journal(p_site=>sb) WHERE reference_document=marker)
 THEN RAISE EXCEPTION 'Manager site isolation'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier,'role','authenticated')::text,true);
 IF (SELECT count(*) FROM public.operation_journal WHERE reference_document=marker)<>1 OR
    EXISTS(SELECT FROM public.get_operation_journal(p_actor=>buyer) WHERE reference_document=marker) OR
    NOT EXISTS(SELECT FROM public.get_operation_journal(p_type=>'encaissement',p_site=>sa,p_actor=>cashier,p_currency=>'CDF') WHERE reference_document=marker)
 THEN RAISE EXCEPTION 'Cashier actor or warehouse isolation'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',b2b,'role','authenticated')::text,true);
 IF (SELECT count(*) FROM public.operation_journal WHERE reference_document=marker)<>1
 THEN RAISE EXCEPTION 'B2B company isolation'; END IF;
END
$$;
SELECT 'Admin 4, Gérant de site 2, Caissier 1, B2B 1 ; filtres cumulés et refus hors périmètre vérifiés' AS preuve;
ROLLBACK;
