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
 caissier uuid:=gen_random_uuid(); keeper uuid:=gen_random_uuid(); comptable uuid:=gen_random_uuid();
 register_id uuid; stock_session uuid:=gen_random_uuid(); site_session uuid:=gen_random_uuid(); cod_session uuid;
 usd_drawer uuid; usd_site uuid; disputed_session uuid; usd_site_session uuid:=gen_random_uuid();
 billets jsonb:='[{"denomination":100,"quantity":1}]';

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
 INSERT INTO auth.users(id,email,email_confirmed_at)
 SELECT x,x::text||'@cod-fixture.test',now() FROM unnest(ARRAY[caissier,keeper,comptable]) x;
 PERFORM public.admin_update_user_access(caissier,'Caissier COD',NULL,NULL,NULL,ARRAY['cashier'],ARRAY[site]);
 PERFORM public.admin_update_user_access(keeper,'Magasinier COD',NULL,NULL,'warehouse_staff',ARRAY['warehouse_staff'],ARRAY[site]);
 PERFORM public.admin_update_user_access(comptable,'Comptable COD',NULL,NULL,'comptable',ARRAY['comptable'],ARRAY[]::uuid[]);
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
 VALUES('Caisse COD recette','CDF',0,0,true,site) RETURNING id INTO register_id;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
 VALUES('Caisse COD USD recette','USD',0,0,true,site) RETURNING id INTO usd_site;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',keeper)::text,true);
 PERFORM public.submit_daily_control_opening(stock_session,'stock',site,'{}');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',caissier)::text,true);
 PERFORM public.submit_daily_control_opening(site_session,'cash',site,
   jsonb_build_object(register_id,'[]'::jsonb));
 PERFORM public.submit_daily_control_opening(usd_site_session,'cash',site,jsonb_build_object(usd_site,'[]'::jsonb));
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',comptable)::text,true);
 PERFORM public.review_daily_control_opening(stock_session,true);
 PERFORM public.review_daily_control_opening(site_session,true);
 PERFORM public.review_daily_control_opening(usd_site_session,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',admin_id)::text,true);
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
 IF public.confirm_delivery_mission(mission,100)->>'code' IS DISTINCT FROM '55000' THEN
   RAISE EXCEPTION 'Le COD encaisse avant ouverture automatique';
 END IF;
 cod_session:=public.accept_cod_delivery(mission);
 IF NOT EXISTS(SELECT FROM public.cod_cash_sessions WHERE id=cod_session AND status='open' AND session_date=public.daily_control_day())
   OR public.accept_cod_delivery(mission) IS DISTINCT FROM cod_session THEN
   RAISE EXCEPTION 'Acceptation COD non idempotente';
 END IF;
 result:=public.confirm_cod_delivery_with_notes(mission,'[{"denomination":100,"quantity":1}]');
 IF result->>'success' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Handover failed: %',result; END IF;
 IF public.confirm_cod_delivery_with_notes(mission,'[{"denomination":100,"quantity":1}]')->>'success' IS DISTINCT FROM 'true'
 THEN RAISE EXCEPTION 'Idempotent retry failed'; END IF;
 IF (SELECT payment_status::text FROM public.invoices WHERE id=invoice) IS DISTINCT FROM 'paid'
    OR (SELECT count(*) FROM public.payments WHERE invoice_id=invoice)<>1
    OR NOT EXISTS (SELECT FROM public.cash_registers c JOIN public.cash_movements m ON m.cash_register_id=c.id
                   WHERE c.delivery_driver_id=driver_id AND c.current_balance=100 AND m.amount=100)
    OR (SELECT quantity FROM public.inventory_stock WHERE product_id=product AND warehouse_id=site)<>1
    OR public.delivery_cash_totals()<>'{}'::jsonb
 THEN RAISE EXCEPTION 'Payment, drawer, stock, or outstanding amount did not reconcile'; END IF;
 PERFORM public.submit_cod_cash_closing(cod_session,billets);
 IF (SELECT status FROM public.cod_cash_sessions WHERE id=cod_session)<>'pending_approval' THEN
  RAISE EXCEPTION 'Clôture COD non soumise';
 END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',comptable)::text,true);
 PERFORM public.reject_cod_cash_closing(cod_session,'Billetage à reprendre');
 IF (SELECT status FROM public.cod_cash_sessions WHERE id=cod_session)<>'open'
    OR NOT EXISTS(SELECT FROM public.operation_journal j WHERE j.source_id=cod_session
      AND j.event LIKE 'closing_rejected_%' AND j.metadata->>'motif'='Billetage à reprendre')
 THEN RAISE EXCEPTION 'Rejet COD ou motif absent du journal'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',driver_id)::text,true);
 PERFORM public.submit_cod_cash_closing(cod_session,billets);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',comptable)::text,true);
 PERFORM public.approve_cod_cash_closing(cod_session);
 IF (SELECT status FROM public.cod_cash_sessions WHERE id=cod_session)<>'awaiting_handoff'
  OR (SELECT current_balance FROM public.cash_registers WHERE id=register_id)<>0 THEN
  RAISE EXCEPTION 'Le circuit a crédité avant remise';
 END IF;
 UPDATE public.cod_cash_sessions SET approved_at=now()-interval '5 hours' WHERE id=cod_session;
 IF NOT EXISTS(SELECT FROM public.list_cod_cash_alerts(4) a WHERE a.id=cod_session) THEN
  RAISE EXCEPTION 'Alerte de retard absente';
 END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',caissier)::text,true);
 PERFORM public.receive_cod_cash(cod_session,register_id,billets);
 PERFORM public.receive_cod_cash(cod_session,register_id,billets);
 IF (SELECT status FROM public.cod_cash_sessions WHERE id=cod_session)<>'handed_over'
  OR (SELECT current_balance FROM public.cash_registers WHERE id=register_id)<>100
  OR (SELECT count(*) FROM public.cash_movements WHERE cod_cash_session_id=cod_session)<>2
  OR (SELECT sum(signed_amount) FROM public.operational_treasury_postings WHERE operation_id=cod_session)<>0
  OR (SELECT count(*) FROM public.operation_journal WHERE reference_document=cod_session::text
     AND operation_type='remise_cash_cod_caissier' AND event='handed_over')<>1
 THEN RAISE EXCEPTION 'Remise COD non rapprochée ou dupliquée'; END IF;
 -- Fixture separation for the discrepancy, using a second currency.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',admin_id)::text,true);
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id,delivery_driver_id)
 VALUES('COD USD fictif','USD',0,20,true,site,driver_id) RETURNING id INTO usd_drawer;
 INSERT INTO public.cod_cash_sessions(cash_register_id,warehouse_id,driver_id,currency,status,declared_amount,
   declared_notes,approved_by,approved_at)
 VALUES(usd_drawer,site,driver_id,'USD','awaiting_handoff',20,'[{"denomination":20,"quantity":1}]',comptable,now())
 RETURNING id INTO disputed_session;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',caissier)::text,true);
 BEGIN
  PERFORM public.receive_cod_cash(disputed_session,usd_site,'[{"denomination":10,"quantity":1}]');
  RAISE EXCEPTION 'Litige sans motif accepté';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM public.receive_cod_cash(disputed_session,usd_site,'[{"denomination":10,"quantity":1}]','Montant manquant');
 IF (SELECT status FROM public.cod_cash_sessions WHERE id=disputed_session)<>'disputed'
  OR (SELECT current_balance FROM public.cash_registers WHERE id=usd_site)<>0 THEN
  RAISE EXCEPTION 'Une remise contestée a été créditée';
 END IF;
END $$;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path TO public,extensions;
SELECT plan(1);
SELECT pass('COD: acceptation, facture soldée, stock, approbation, remise, alerte et litige vérifiés');
SELECT * FROM finish();
ROLLBACK;
