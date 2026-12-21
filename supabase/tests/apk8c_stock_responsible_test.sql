BEGIN;
DO $$
DECLARE
 admin_id uuid; accountant uuid; site uuid:=gen_random_uuid(); keeper uuid:=gen_random_uuid();
 session_id uuid:=gen_random_uuid(); product uuid:=gen_random_uuid(); count_ref uuid; blocked boolean;
BEGIN
 SELECT user_id INTO STRICT admin_id FROM public.user_roles WHERE role_code='admin' ORDER BY user_id LIMIT 1;
 SELECT user_id INTO STRICT accountant FROM public.user_roles WHERE role_code='comptable' ORDER BY user_id LIMIT 1;
 INSERT INTO public.warehouse_locations(id,name,is_active) VALUES(site,'APK 8c stock '||site,true);
 INSERT INTO auth.users(id,email,email_confirmed_at) VALUES(keeper,keeper||'@example.test',now());
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 PERFORM public.admin_update_user_access(keeper,'Magasinier test #8c',NULL,NULL,'warehouse_staff',ARRAY['warehouse_staff'],ARRAY[site]);
 INSERT INTO public.products(id,name,sku,unit_price,cost_price,currency,is_active)
 VALUES(product,'Stock test 8c','T8C-'||left(product::text,12),100,10,'CDF',true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',keeper,'role','authenticated')::text,true);
 PERFORM public.submit_daily_control_opening(session_id,'stock',site,'{}');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_opening(session_id,true);
 INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,created_by)
 VALUES(product,site,'in',10,accountant);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',keeper,'role','authenticated')::text,true);
 IF NOT EXISTS(SELECT FROM public.list_stock_count_responsibles(site) WHERE id=keeper) THEN
   RAISE EXCEPTION 'Responsable du site absent du sélecteur';
 END IF;
 blocked:=false;
 BEGIN
   PERFORM public.record_physical_stock_count(product,site,10,8,'Casse',NULL);
 EXCEPTION WHEN invalid_parameter_value THEN blocked:=true;
 END;
 IF NOT blocked THEN RAISE EXCEPTION 'Écart sans responsable accepté'; END IF;
 blocked:=false;
 BEGIN
   PERFORM public.record_physical_stock_count(product,site,10,8,'Casse',admin_id);
 EXCEPTION WHEN invalid_parameter_value THEN blocked:=true;
 END;
 IF NOT blocked THEN RAISE EXCEPTION 'Responsable hors site accepté'; END IF;
 count_ref:=public.record_physical_stock_count(product,site,10,8,'Casse',keeper);
 IF NOT EXISTS(SELECT FROM public.audit_logs a
   WHERE a.new_values->>'physical_count_id'=count_ref::text
     AND a.new_values->>'responsible_user_id'=keeper::text)
   OR (SELECT quantity FROM public.inventory_stock WHERE product_id=product AND warehouse_id=site)<>8
 THEN RAISE EXCEPTION 'Comptage et responsable non rapprochés'; END IF;
END
$$;
SELECT 'Inventaire : responsable du site obligatoire et tracé pour un écart' AS scenario;
ROLLBACK;
