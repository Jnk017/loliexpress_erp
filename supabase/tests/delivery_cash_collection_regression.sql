BEGIN;
DO $$
DECLARE
 admin_id uuid := gen_random_uuid();
 driver_id uuid := gen_random_uuid();
 stranger_id uuid := gen_random_uuid();
 site uuid := gen_random_uuid();
 company uuid := gen_random_uuid();
 product uuid := gen_random_uuid();
 sale uuid := gen_random_uuid();
 mission uuid;
 invoice uuid := gen_random_uuid();
 result jsonb;
BEGIN
 INSERT INTO auth.users(id,email,email_confirmed_at)
 VALUES (admin_id,'uat-cod-admin-'||admin_id||'@example.test',now()),
        (driver_id,'uat-cod-driver-'||driver_id||'@example.test',now()),
        (stranger_id,'uat-cod-stranger-'||stranger_id||'@example.test',now());
 INSERT INTO public.warehouse_locations(id,name,is_active) VALUES(site,'UAT COD '||site,true);
 UPDATE public.user_profiles SET role='admin',is_active=true,must_change_password=false,warehouse_id=site WHERE id=admin_id;
 UPDATE public.user_profiles SET role='delivery_agent',is_active=true,must_change_password=false,warehouse_id=site
 WHERE id IN (driver_id,stranger_id);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',admin_id)::text,true);
 PERFORM public.admin_update_user_access(driver_id,'UAT Driver',NULL,NULL,'delivery_agent',ARRAY['delivery_agent'],ARRAY[site]);
 PERFORM public.admin_update_user_access(stranger_id,'UAT Unassigned Driver',NULL,NULL,'delivery_agent',ARRAY['delivery_agent'],ARRAY[site]);
 INSERT INTO public.customers(id,company_name,contact_person,email,phone,is_active,warehouse_id)
 VALUES(company,'UAT Company','QA','uat@example.test','+243000',true,site);
 INSERT INTO public.products(id,sku,name,unit_price,cost_price,currency,is_active)
 VALUES(product,'UAT-'||left(product::text,8),'UAT COD Item',100,50,'CDF',true);
 INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,created_by)
 VALUES(product,site,'in',2,admin_id);
 INSERT INTO public.sales_orders(id,order_number,customer_id,subtotal,total_amount,order_status,
   payment_status,currency,exchange_rate,payment_type,warehouse_id)
 VALUES(sale,'UAT-'||left(sale::text,8),company,100,100,'shipped','pending','CDF',1,'cash',site);
 INSERT INTO public.order_items(order_id,product_id,quantity,unit_price,line_total) VALUES(sale,product,1,100,100);
 mission := public.plan_order_delivery(sale,driver_id,site,'UAT address',current_date);
 INSERT INTO public.invoices(id,invoice_number,order_id,customer_id,due_date,subtotal,total_amount,
  amount_paid,payment_status,currency,exchange_rate,payment_condition)
 VALUES(invoice,'UAT-'||left(invoice::text,8),sale,company,now(),100,100,0,'pending','CDF',1,'Cash à la livraison');

 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',stranger_id)::text,true);
 IF public.delivery_cash_totals() <> '{}'::jsonb OR
    public.confirm_delivery_mission(mission,100)->>'code' IS DISTINCT FROM '42501'
 THEN RAISE EXCEPTION 'An unassigned driver obtained a mission or collected cash'; END IF;

 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',driver_id)::text,true);
 IF (public.delivery_cash_totals()->>'CDF')::numeric IS DISTINCT FROM 100::numeric OR NOT EXISTS (
   SELECT FROM public.list_scoped_delivery_missions() m
   WHERE m->>'id'=mission::text AND (m#>>'{sales_orders,cod_amount}')::numeric=100
     AND m#>>'{sales_orders,customers,company_name}'='UAT Company'
 ) THEN RAISE EXCEPTION 'Driver mission, customer or cash amount missing'; END IF;
 IF public.confirm_delivery_mission(mission,99)->>'success' IS DISTINCT FROM 'false'
    OR public.confirm_delivery(mission)->>'success' IS DISTINCT FROM 'false'
 THEN RAISE EXCEPTION 'Confirmation accepted a missing or incorrect amount'; END IF;
 result:=public.confirm_delivery_mission(mission,100);
 IF result->>'success' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Handover failed: %',result; END IF;
 IF public.confirm_delivery_mission(mission,100)->>'success' IS DISTINCT FROM 'true'
 THEN RAISE EXCEPTION 'Idempotent retry failed'; END IF;
 IF (SELECT payment_status::text FROM public.invoices WHERE id=invoice) IS DISTINCT FROM 'paid'
    OR (SELECT count(*) FROM public.payments WHERE invoice_id=invoice)<>1
    OR NOT EXISTS (SELECT FROM public.cash_registers c JOIN public.cash_movements m ON m.cash_register_id=c.id
                   WHERE c.delivery_driver_id=driver_id AND c.current_balance=100 AND m.amount=100)
    OR (SELECT quantity FROM public.inventory_stock WHERE product_id=product AND warehouse_id=site)<>1
    OR public.delivery_cash_totals()<>'{}'::jsonb
 THEN RAISE EXCEPTION 'Payment, drawer, stock, or outstanding amount did not reconcile'; END IF;
END $$;
SELECT 'COD: assignment, exact amount, paid invoice, drawer, stock, and retry verified' AS result;
ROLLBACK;
