BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path TO public, extensions;
SELECT plan(139);

-- Deterministic identities for all application roles plus isolation controls.
INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, created_at, updated_at
)
VALUES
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000001','authenticated','authenticated','admin@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000002','authenticated','authenticated','sales@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000003','authenticated','authenticated','warehouse@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000004','authenticated','authenticated','accounting@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000005','authenticated','authenticated','buyer@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000006','authenticated','authenticated','driver@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000007','authenticated','authenticated','customer1@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000008','authenticated','authenticated','customer2@test.local','hash',now(),now(),now()),
 ('00000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000009','authenticated','authenticated','driver2@test.local','hash',now(),now(),now())
ON CONFLICT (id) DO NOTHING;

UPDATE public.user_profiles
SET role = CASE id
    WHEN '10000000-0000-0000-0000-000000000001' THEN 'admin'::public.user_role
    WHEN '10000000-0000-0000-0000-000000000002' THEN 'sales_rep'::public.user_role
    WHEN '10000000-0000-0000-0000-000000000003' THEN 'warehouse_staff'::public.user_role
    WHEN '10000000-0000-0000-0000-000000000004' THEN 'comptable'::public.user_role
    WHEN '10000000-0000-0000-0000-000000000005' THEN 'acheteur'::public.user_role
    WHEN '10000000-0000-0000-0000-000000000006' THEN 'delivery_agent'::public.user_role
    WHEN '10000000-0000-0000-0000-000000000009' THEN 'delivery_agent'::public.user_role
    ELSE 'b2b_customer'::public.user_role
END,
is_active = true,
must_change_password = false
WHERE id::text LIKE '10000000-%';

INSERT INTO public.warehouse_locations (id, name, is_active)
VALUES ('40000000-0000-0000-0000-000000000001','RPC Warehouse',true);

UPDATE public.user_profiles SET warehouse_id='40000000-0000-0000-0000-000000000001'
WHERE id IN (
 '10000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000003',
 '10000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000006',
 '10000000-0000-0000-0000-000000000007','10000000-0000-0000-0000-000000000008',
 '10000000-0000-0000-0000-000000000009'
);
INSERT INTO public.user_warehouses(user_id,warehouse_id)
SELECT id,warehouse_id FROM public.user_profiles
WHERE id::text LIKE '10000000-%' AND warehouse_id='40000000-0000-0000-0000-000000000001'
ON CONFLICT DO NOTHING;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);

INSERT INTO public.customers (
    id, user_id, commercial_id, company_name, contact_person, email, phone, warehouse_id
)
VALUES
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000007','10000000-0000-0000-0000-000000000002','Customer One','Buyer One','one@test.local','001','40000000-0000-0000-0000-000000000001'),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000008',NULL,'Customer Two','Buyer Two','two@test.local','002','40000000-0000-0000-0000-000000000001');

INSERT INTO public.products (id, sku, name, unit_price, cost_price, currency, is_active)
VALUES
 ('30000000-0000-0000-0000-000000000001','RPC-P1','Product One',100,60,'CDF',true),
 ('30000000-0000-0000-0000-000000000002','RPC-P2','Product Two',50,20,'CDF',true);


INSERT INTO public.sales_orders (
    id, order_number, customer_id, sales_rep_id, subtotal, total_amount,
    order_status, payment_status, currency, exchange_rate, payment_type, notes, warehouse_id
)
VALUES
 ('50000000-0000-0000-0000-000000000001','ORD-FIXTURE-1','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002',100,100,'shipped','pending','CDF',1,'credit','delivery fixture','40000000-0000-0000-0000-000000000001'),
 ('50000000-0000-0000-0000-000000000002','ORD-FIXTURE-2','20000000-0000-0000-0000-000000000002',NULL,50,50,'shipped','pending','CDF',1,'cash','isolated fixture','40000000-0000-0000-0000-000000000001'),
 ('50000000-0000-0000-0000-000000000003','ORD-FIXTURE-3','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002',100,100,'shipped','pending','CDF',1,'cash','invalid delivery fixture','40000000-0000-0000-0000-000000000001');
INSERT INTO public.order_items (id, order_id, product_id, quantity, unit_price, line_total)
VALUES
 ('51000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',1,100,100),
 ('51000000-0000-0000-0000-000000000002','50000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000002',1,50,50);

INSERT INTO public.delivery_routes (id, route_name, driver_id, route_date, status)
VALUES
 ('60000000-0000-0000-0000-000000000001','Assigned route','10000000-0000-0000-0000-000000000006',CURRENT_DATE,'in_transit'),
 ('60000000-0000-0000-0000-000000000002','Other route','10000000-0000-0000-0000-000000000009',CURRENT_DATE,'in_transit');
INSERT INTO public.deliveries (id, order_id, route_id, delivery_address, status, warehouse_id)
VALUES
 ('61000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000001','Address One','in_transit','40000000-0000-0000-0000-000000000001'),
 ('61000000-0000-0000-0000-000000000002','50000000-0000-0000-0000-000000000002','60000000-0000-0000-0000-000000000002','Address Two','in_transit','40000000-0000-0000-0000-000000000001'),
 ('61000000-0000-0000-0000-000000000003','50000000-0000-0000-0000-000000000003','60000000-0000-0000-0000-000000000001','Address Three','pending','40000000-0000-0000-0000-000000000001');

INSERT INTO public.invoices (
    id, invoice_number, order_id, customer_id, due_date, subtotal,
    total_amount, amount_paid, payment_status, currency, exchange_rate
)
VALUES
 ('70000000-0000-0000-0000-000000000001','INV-TEST-1','50000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',now() + interval '30 days',100,100,0,'pending','CDF',1),
 ('70000000-0000-0000-0000-000000000002','INV-TEST-2','50000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000002',now() + interval '30 days',100,100,0,'pending','CDF',1);

INSERT INTO public.suppliers (id, company_name)
VALUES ('80000000-0000-0000-0000-000000000001','Supplier One');
INSERT INTO public.purchases (id, purchase_number, supplier_id, total_amount, currency, warehouse_id)
VALUES ('81000000-0000-0000-0000-000000000001','PO-TEST-1','80000000-0000-0000-0000-000000000001',60,'CDF','40000000-0000-0000-0000-000000000001');
UPDATE public.products SET supplier_id='80000000-0000-0000-0000-000000000001'
WHERE id='30000000-0000-0000-0000-000000000001';

INSERT INTO public.purchase_items (id, purchase_id, product_id, quantity, unit_cost, total_cost)
VALUES ('82000000-0000-0000-0000-000000000001','81000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',1,60,60);
INSERT INTO public.expenses (id, category, description, amount, expense_date, created_by, requested_by, warehouse_id, status)
VALUES ('83000000-0000-0000-0000-000000000001','test','Test expense',10,CURRENT_DATE,'10000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000001','pending_payment');
INSERT INTO public.document_attachments (
    id, entity_type, entity_id, file_name, file_path, file_size, mime_type, uploaded_by
)
VALUES
 ('84000000-0000-0000-0000-000000000001','invoice','70000000-0000-0000-0000-000000000001','invoice-one.pdf','one/invoice.pdf',100,'application/pdf','10000000-0000-0000-0000-000000000001'),
 ('84000000-0000-0000-0000-000000000002','invoice','70000000-0000-0000-0000-000000000002','invoice-two.pdf','two/invoice.pdf',100,'application/pdf','10000000-0000-0000-0000-000000000001');
INSERT INTO storage.objects (id, bucket_id, name, owner)
VALUES
 ('85000000-0000-0000-0000-000000000001','erp-documents','one/invoice.pdf','10000000-0000-0000-0000-000000000001'),
 ('85000000-0000-0000-0000-000000000002','erp-documents','two/invoice.pdf','10000000-0000-0000-0000-000000000001');

INSERT INTO public.cash_registers(id,name,currency,warehouse_id,opening_balance,current_balance)
VALUES
 ('86000000-0000-0000-0000-000000000001','RPC Settlement Cash','CDF','40000000-0000-0000-0000-000000000001',0,0),
 ('86000000-0000-0000-0000-000000000002','RPC Settlement USD','USD','40000000-0000-0000-0000-000000000001',0,0);

-- Start the ordinary operating day via the same RPCs used by Gate.
DO $daily_fixture$
DECLARE cash_session uuid:=gen_random_uuid(); usd_session uuid:=gen_random_uuid(); stock_session uuid:=gen_random_uuid();
 site constant uuid:='40000000-0000-0000-0000-000000000001';
 cashier constant uuid:='10000000-0000-0000-0000-00000000000a';
BEGIN
 INSERT INTO auth.users(id,email,email_confirmed_at) VALUES(cashier,'daily-cashier@test.local',now());
 PERFORM set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
 PERFORM public.admin_update_user_access(cashier,'Caissier fixture',NULL,NULL,NULL,ARRAY['cashier'],ARRAY[site]);
 PERFORM set_config('request.jwt.claim.sub',cashier::text,true);
 PERFORM public.submit_daily_control_opening(cash_session,'cash',site,
   '{"86000000-0000-0000-0000-000000000001":[]}'::jsonb);
 PERFORM public.submit_daily_control_opening(usd_session,'cash',site,
   '{"86000000-0000-0000-0000-000000000002":[]}'::jsonb);
 PERFORM set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',true);
 PERFORM public.submit_daily_control_opening(stock_session,'stock',site,'{}');
 PERFORM set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',true);
 PERFORM public.review_daily_control_opening(cash_session,true);
 PERFORM public.review_daily_control_opening(usd_session,true);
 PERFORM public.review_daily_control_opening(stock_session,true);
END
$daily_fixture$;

-- create_order_with_items: normal, multi-line and tampering/rollback paths.
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":2,"unit_price":100}]',
 'normal order','CDF',1,'cash',0)$$, 'normal order succeeds');
SELECT is((SELECT subtotal FROM public.sales_orders WHERE notes='normal order'),200.00::numeric,'subtotal is server-calculated');
SELECT is((SELECT total_amount FROM public.sales_orders WHERE notes='normal order'),200.00::numeric,'total without privileged discount is server-calculated');
SELECT matches((SELECT order_number FROM public.sales_orders WHERE notes='normal order'),'^ORD-','order number is generated by PostgreSQL');
SELECT is((SELECT count(*) FROM public.order_items oi JOIN public.sales_orders so ON so.id=oi.order_id WHERE so.notes='normal order'),1::bigint,'normal order line is inserted');
RESET ROLE;
SELECT ok(EXISTS(SELECT 1 FROM public.audit_logs
 WHERE record_id=(SELECT id FROM public.sales_orders WHERE notes='normal order')
   AND table_name='sales_orders' AND action_type='insert'
   AND user_id='10000000-0000-0000-0000-000000000002'),'normal order is audited');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1},{"product_id":"30000000-0000-0000-0000-000000000002","quantity":3}]',
 'multi order','CDF',1,'cash',0)$$, 'multi-product order succeeds');
SELECT is((SELECT subtotal FROM public.sales_orders WHERE notes='multi order'),250.00::numeric,'multi-product subtotal is correct');
SELECT is((SELECT count(*) FROM public.order_items oi JOIN public.sales_orders so ON so.id=oi.order_id WHERE so.notes='multi order'),2::bigint,'all multi-product lines are inserted');
SELECT throws_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001','[{"product_id":"ffffffff-0000-0000-0000-000000000001","quantity":1}]',
 'missing product','CDF',1,'cash',0)$$,'22023',NULL,'missing product is rejected');
SELECT throws_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001','[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit_price":1}]',
 'tampered price','CDF',1,'cash',0)$$,'22023',NULL,'tampered price is rejected');
SELECT throws_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001','[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1}]',
 'excessive discount','CDF',1,'cash',50)$$,'42501',NULL,'excessive sales discount is rejected');
SELECT throws_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001','[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1}]',
 'invalid rate','USD',0,'cash',0)$$,'22023',NULL,'invalid exchange rate is rejected');
SELECT is((SELECT count(*) FROM public.sales_orders WHERE notes IN ('missing product','tampered price','excessive discount','invalid rate')),0::bigint,'all failed orders roll back their headers');
SELECT lives_ok($$SELECT public.transition_order_status(
 (SELECT id FROM public.sales_orders WHERE notes='normal order'),'confirmed')$$,'assigned sales order status transition succeeds');
RESET ROLE;
SELECT ok(EXISTS(SELECT 1 FROM public.audit_logs
 WHERE table_name='sales_orders' AND record_id=(SELECT id FROM public.sales_orders WHERE notes='normal order')
   AND action_type='update' AND new_values->>'order_status'='confirmed'),'order status transition is audited');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$UPDATE public.sales_orders SET subtotal=1 WHERE notes='normal order'$$,'42501',NULL,'direct sales order financial update is denied');
SELECT throws_ok($$SELECT public.transition_order_status('50000000-0000-0000-0000-000000000002','cancelled')$$,'42501','Order transition denied','sales cannot transition an unassigned order');
SELECT throws_ok($$SELECT public.create_order_with_items(
 '20000000-0000-0000-0000-000000000002','[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1}]',
 'unassigned customer','CDF',1,'cash',0)$$,'42501',NULL,'sales representative cannot order for an unassigned customer');
RESET ROLE;

-- adjust_stock: positive, negative, correction, negative balance and role denial.
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.adjust_stock('30000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',10,'receipt')$$,'stock receipt succeeds');
SELECT is((SELECT quantity FROM public.inventory_stock WHERE product_id='30000000-0000-0000-0000-000000000001' AND warehouse_id='40000000-0000-0000-0000-000000000001'),10,'stock receipt updates balance');
SELECT lives_ok($$SELECT public.adjust_stock('30000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',-3,'issue')$$,'stock issue succeeds');
SELECT lives_ok($$SELECT public.adjust_stock('30000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',2,'count correction')$$,'stock correction succeeds');
SELECT is((SELECT quantity FROM public.inventory_stock WHERE product_id='30000000-0000-0000-0000-000000000001' AND warehouse_id='40000000-0000-0000-0000-000000000001'),9,'signed movements preserve correct stock');
SELECT throws_ok($$SELECT public.adjust_stock('30000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',-10,'negative attempt')$$,'22003','Stock adjustment would create an invalid balance','negative stock is rejected');
RESET ROLE;
SELECT ok(EXISTS(SELECT 1 FROM public.audit_logs
 WHERE record_id=(SELECT id FROM public.inventory_stock WHERE product_id='30000000-0000-0000-0000-000000000001'
   AND warehouse_id='40000000-0000-0000-0000-000000000001') AND new_values->>'delta'='-3'),
 'stock changes are audited');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity) VALUES ('30000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001','in',1)$$,'42501',NULL,'direct stock movement writes are denied');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.adjust_stock('30000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',1,'unauthorized')$$,'42501','Stock adjustment denied','sales role cannot adjust stock');
RESET ROLE;

-- confirm_delivery: valid, duplicate, unassigned and invalid status paths.
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000006',true);
SET LOCAL ROLE authenticated;
SELECT is((public.confirm_delivery_mission('61000000-0000-0000-0000-000000000001')->>'success')::boolean,true,
 'assigned driver confirms shipped delivery');
SELECT is((SELECT status::text FROM public.deliveries WHERE id='61000000-0000-0000-0000-000000000001'),'delivered','delivery status is delivered');
RESET ROLE;
SELECT is((SELECT order_status::text FROM public.sales_orders WHERE id='50000000-0000-0000-0000-000000000001'),'delivered','order status follows delivery');
SELECT ok(EXISTS(SELECT FROM public.audit_logs WHERE record_id='61000000-0000-0000-0000-000000000001' AND new_values->>'operation'='customer_handover'),'delivery confirmation is audited');
SET LOCAL ROLE authenticated;
SELECT is((public.confirm_delivery_mission('61000000-0000-0000-0000-000000000001')->>'success')::boolean,true,
 'duplicate confirmation is idempotent');
SELECT is(public.confirm_delivery_mission('61000000-0000-0000-0000-000000000002')->>'code','42501','unassigned driver is rejected');
SELECT is((public.confirm_delivery_mission('61000000-0000-0000-0000-000000000003')->>'success')::boolean,false,'invalid delivery status is rejected');
WITH attempted AS (
 UPDATE public.deliveries SET status='delivered' WHERE id='61000000-0000-0000-0000-000000000003' RETURNING id
)
SELECT is((SELECT count(*) FROM attempted),0::bigint,'direct delivery confirmation cannot update any row');
RESET ROLE;

-- receive_invoice_payment: partial, complete, overpayment, currency and role validation.
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.receive_invoice_payment('70000000-0000-0000-0000-000000000001',30,'CDF','PARTIAL','cash','86000000-0000-0000-0000-000000000001',gen_random_uuid(),'cash')$$,'partial payment succeeds');
SELECT is((SELECT payment_status::text FROM public.invoices WHERE id='70000000-0000-0000-0000-000000000001'),'partial','invoice is partial');
SELECT lives_ok($$SELECT public.receive_invoice_payment('70000000-0000-0000-0000-000000000001',70,'CDF','FINAL','cash','86000000-0000-0000-0000-000000000001',gen_random_uuid(),'cash')$$,'final payment succeeds');
SELECT is((SELECT payment_status::text FROM public.invoices WHERE id='70000000-0000-0000-0000-000000000001'),'paid','invoice is paid');
RESET ROLE;
SELECT is((SELECT payment_status::text FROM public.sales_orders WHERE id='50000000-0000-0000-0000-000000000001'),'paid','order payment status is synchronized');
SELECT is((SELECT count(*) FROM public.payments WHERE invoice_id='70000000-0000-0000-0000-000000000001'),2::bigint,'payment history contains both entries');
SELECT ok(EXISTS(SELECT 1 FROM public.audit_logs a JOIN public.payments p ON a.record_id=p.id
 WHERE p.invoice_id='70000000-0000-0000-0000-000000000001' AND a.table_name='payments' AND a.new_values->>'rpc'='record_payment'),'payments are audited');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.receive_invoice_payment('70000000-0000-0000-0000-000000000002',101,'CDF','OVER','cash','86000000-0000-0000-0000-000000000001',gen_random_uuid(),'cash')$$,'22023',NULL,'overpayment is rejected');
SELECT throws_ok($$SELECT public.receive_invoice_payment('70000000-0000-0000-0000-000000000002',10,'USD','WRONG','cash','86000000-0000-0000-0000-000000000001',gen_random_uuid(),'cash')$$,'22023',NULL,'wrong currency is rejected');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.receive_invoice_payment('70000000-0000-0000-0000-000000000002',10,'CDF','UNAUTHORIZED','cash','86000000-0000-0000-0000-000000000001',gen_random_uuid(),'cash')$$,'42501',NULL,'sales role cannot record payments');
RESET ROLE;

-- First-login password setup cannot be bypassed through profile writes.
UPDATE public.user_profiles SET must_change_password=true WHERE id='10000000-0000-0000-0000-000000000007';
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000007',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$UPDATE public.user_profiles SET must_change_password=false WHERE id='10000000-0000-0000-0000-000000000007'$$,'42501',NULL,'profile flag cannot be cleared directly');
SELECT throws_ok($$SELECT public.complete_password_setup()$$,'42501',NULL,
 'password verification rejects an unchanged credential');
RESET ROLE;
UPDATE auth.users SET encrypted_password='test-only-new-hash' WHERE id='10000000-0000-0000-0000-000000000007';
SET LOCAL ROLE authenticated;
SELECT is((SELECT must_change_password FROM public.user_profiles WHERE id='10000000-0000-0000-0000-000000000007'),false,'password setup flag clears after the Auth password change');
RESET ROLE;

-- RLS: B2B isolation across customer, order, item, document, delivery and payment data.
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000007',true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*) FROM public.customers WHERE id='20000000-0000-0000-0000-000000000001'),1::bigint,'B2B reads own customer');
SELECT is((SELECT count(*) FROM public.customers WHERE id='20000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer');
SELECT is((SELECT count(*) FROM public.sales_orders WHERE customer_id='20000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer orders');
SELECT is((SELECT count(*) FROM public.order_items WHERE order_id='50000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer order items');
SELECT is((SELECT count(*) FROM public.deliveries WHERE id='61000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer delivery');
SELECT is((SELECT count(*) FROM public.document_attachments WHERE id='84000000-0000-0000-0000-000000000001'),1::bigint,'B2B reads a document for own invoice');
SELECT is((SELECT count(*) FROM public.document_attachments WHERE id='84000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer document');
SELECT is((SELECT count(*) FROM storage.objects WHERE id='85000000-0000-0000-0000-000000000001'),1::bigint,'B2B can download own invoice object');
SELECT is((SELECT count(*) FROM storage.objects WHERE id='85000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot download another customer object');
SELECT is((SELECT count(*) FROM public.invoices WHERE id='70000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer invoice');
SELECT is((SELECT count(*) FROM public.payments WHERE invoice_id='70000000-0000-0000-0000-000000000002'),0::bigint,'B2B cannot read another customer payments');
SELECT is((SELECT count(*) FROM public.purchases),0::bigint,'B2B cannot read purchases');
SELECT is((SELECT count(*) FROM public.expenses),0::bigint,'B2B cannot read expenses');
SELECT throws_ok($$INSERT INTO public.expenses(category,description,amount,expense_date,created_by,requested_by) VALUES ('forbidden','forbidden',1,CURRENT_DATE,auth.uid(),auth.uid())$$,'42501',NULL,'B2B cannot create internal expenses');
SELECT ok(NOT has_column_privilege('authenticated','public.products','cost_price','SELECT'),'product cost is not exposed to authenticated clients');
SELECT throws_ok($$INSERT INTO public.sales_orders(order_number,customer_id,subtotal,total_amount) VALUES ('DIRECT-B2B','20000000-0000-0000-0000-000000000001',1,1)$$,'42501',NULL,'B2B direct order insert is denied');
RESET ROLE;

-- RLS: role-specific positive and negative access checks.
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*) FROM public.customers WHERE id='20000000-0000-0000-0000-000000000001'),1::bigint,'sales reads assigned customer');
SELECT is((SELECT count(*) FROM public.customers WHERE id='20000000-0000-0000-0000-000000000002'),0::bigint,'sales cannot read unassigned customer');
SELECT is((SELECT count(*) FROM public.sales_orders WHERE id='50000000-0000-0000-0000-000000000002'),0::bigint,'sales cannot read unassigned order');
SELECT is((SELECT count(*) FROM public.payments),0::bigint,'sales cannot read payments');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*) FROM public.inventory_stock WHERE product_id='30000000-0000-0000-0000-000000000001'),1::bigint,'warehouse reads inventory');
SELECT is((SELECT count(*) FROM public.sales_orders WHERE id='50000000-0000-0000-0000-000000000002'),0::bigint,'warehouse cannot read sales orders');
SELECT is((SELECT count(*) FROM public.payments),0::bigint,'warehouse cannot read payments');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',true);
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) FROM public.invoices) >= 2,'accounting reads invoices');
SELECT ok((SELECT count(*) FROM public.payments) >= 2,'accounting reads payments');
SELECT ok(EXISTS(SELECT 1 FROM public.expenses WHERE id='83000000-0000-0000-0000-000000000001'),'accounting reads fixture expense');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000005',true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*) FROM public.purchases WHERE id='81000000-0000-0000-0000-000000000001'),1::bigint,'buyer reads purchases');
SELECT is((SELECT count(*) FROM public.purchase_items WHERE id='82000000-0000-0000-0000-000000000001'),1::bigint,'buyer reads purchase items');
SELECT is((SELECT count(*) FROM public.payments),0::bigint,'buyer cannot read customer payments');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000006',true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*) FROM public.delivery_routes WHERE id='60000000-0000-0000-0000-000000000001'),1::bigint,'driver reads assigned route');
SELECT is((SELECT count(*) FROM public.delivery_routes WHERE id='60000000-0000-0000-0000-000000000002'),0::bigint,'driver cannot read another route');
SELECT is((SELECT count(*) FROM public.deliveries WHERE id='61000000-0000-0000-0000-000000000002'),0::bigint,'driver cannot read another delivery');
SELECT is((SELECT count(*) FROM public.sales_orders WHERE id='50000000-0000-0000-0000-000000000002'),0::bigint,'driver cannot read another delivery order');
SELECT is((SELECT count(*) FROM public.customers WHERE id='20000000-0000-0000-0000-000000000002'),0::bigint,'driver cannot read another delivery customer');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) FROM public.user_profiles) >= 9,'admin reads all profiles');
SELECT ok((SELECT count(*) FROM public.customers) >= 2,'admin reads all customers');
SELECT ok((SELECT count(*) FROM public.security_events) >= 0,'admin can read security events');
RESET ROLE;

CREATE FUNCTION pg_temp.approve_test_tariff(customer uuid,product uuid,unit_name text,currency text,price numeric)
RETURNS void LANGUAGE sql AS $$
  SELECT public.approve_customer_pricing_proposal(public.propose_customer_pricing(customer,
    jsonb_build_array(jsonb_build_object('product_id',product,'sale_unit',unit_name,
      'currency',currency,'price',price)), 'Recette tarifaire'))
$$;

-- Packaged negotiated pricing through the production RPCs.
UPDATE public.products SET unit_price=500,
 sale_packaged_prices='{"Palette":630000,"Paquet":4500}'::jsonb,
 inventory_packaging=jsonb_build_object('base_unit',unit_of_measure,'packages','{"Palette":1680,"Paquet":12}'::jsonb)
WHERE id='30000000-0000-0000-0000-000000000001';
INSERT INTO public.exchange_rates(currency_pair,rate,buyer_rate,seller_rate,effective_at)
VALUES('USD/CDF',2300,2275,2325,now())
ON CONFLICT(currency_pair) DO UPDATE SET rate=excluded.rate,buyer_rate=excluded.buyer_rate,
  seller_rate=excluded.seller_rate,effective_at=excluded.effective_at;
INSERT INTO auth.users(id,email,email_confirmed_at)
VALUES('10000000-0000-0000-0000-000000000010','priced-cashier@test.local',now());
SELECT public.admin_update_user_access('10000000-0000-0000-0000-000000000010','Tariff cashier',
  NULL,NULL,NULL,ARRAY['cashier'],ARRAY['40000000-0000-0000-0000-000000000001'::uuid]);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.approve_test_tariff(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','CDF',500000)$$,'admin saves an exact packaged tariff');
SELECT results_eq($$SELECT price,catalog_price FROM public.list_customer_packaged_prices(
 '20000000-0000-0000-0000-000000000001')$$,
 $$VALUES (500000::numeric,630000::numeric)$$,'admin sees negotiated and public package prices');
SELECT is(public.quote_order_sale_price('20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001','Paquet','CDF'),
  4500::numeric,'negotiated palette leaves the package catalogue price intact');
SELECT is(public.quote_order_sale_price('20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001','pièce','CDF'),
  500::numeric,'negotiated palette leaves the base catalogue price intact');
SELECT is(public.quote_order_sale_price('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','Palette','CDF'),
  630000::numeric,'public palette price is independent of the bottle price');
SELECT is(public.quote_order_sale_price('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','Paquet','CDF'),
  4500::numeric,'public pack price is independent of the bottle price');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000007',true);
SET LOCAL ROLE authenticated;
SELECT results_eq($$SELECT (packaged_prices->0->>'price')::numeric
 FROM public.get_b2b_packaged_catalog_offers(ARRAY['30000000-0000-0000-0000-000000000001'::uuid])$$,
 $$VALUES (500000::numeric)$$,'B2B catalogue shows its own negotiated palette');
SELECT throws_ok($$SELECT public.quote_order_sale_price(
 '20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001',
 'Palette','CDF')$$,'42501',NULL,'B2B cannot ask for another customer price');
SELECT is((public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit":"Palette"}]',
 'negotiated B2B','CDF')).total_amount,500000::numeric,'B2B order totals exactly 500000 CDF');
SELECT is((public.create_order_with_items('20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":2,"unit":"Palette"},{"product_id":"30000000-0000-0000-0000-000000000001","quantity":5,"unit":"Paquet"}]',
 'mixed package B2B','CDF')).total_amount,1022500::numeric,'mixed units retain their independent prices in one B2B order');
SELECT results_eq($$SELECT u->>'unit',(u->>'price')::numeric,(u->>'negotiated')::boolean
 FROM public.get_b2b_packaged_catalog_offers(ARRAY['30000000-0000-0000-0000-000000000001'::uuid]) o
 CROSS JOIN LATERAL jsonb_array_elements(o.packaged_prices) u ORDER BY u->>'unit'$$,
 $$VALUES ('Palette',500000::numeric,true),('Paquet',4500::numeric,false)$$,
 'B2B catalogue distinguishes negotiated and standard units');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
SET LOCAL ROLE authenticated;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000010',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.set_customer_packaged_price(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','CDF',1)$$,'42501',NULL,'cashier can consume but cannot set a negotiated tariff');
SELECT is((public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":2,"unit":"Palette","sale_unit_price":500000}]',
 'negotiated POS','CDF')).total_amount,1000000::numeric,'POS prices two palettes without rounding the bottle price');
SELECT is((public.create_order_with_items(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":7,"unit":"Palette"}]',
 'negotiated USD POS','USD',2300)).total_amount,1521.74::numeric,
 'CDF tariff converts at the order rate and rounds after multiplying by seven');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
SET LOCAL ROLE authenticated;
SELECT is(public.quote_order_sale_price(
 '20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001',
 'Palette','CDF'),630000::numeric,'another customer receives public pricing');
SELECT is((public.issue_manual_invoice(gen_random_uuid(),'20000000-0000-0000-0000-000000000001','CDF',
 jsonb_build_object('issue_date',(now() AT TIME ZONE 'Africa/Kinshasa')::date,'payment_mode','cash',
 'home_delivery',false,'delivery_fee',0,'expected_total',500000,
 'items','[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit":"Palette","unit_price":500000}]'::jsonb)
 )->'invoice'->>'total_amount')::numeric,500000::numeric,'manual B2B invoice is issued with the packaged tariff');
SELECT is((public.create_order_with_items('20000000-0000-0000-0000-000000000002',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit":"Palette"}]',
 'public palette','CDF')).total_amount,630000::numeric,'public palette produces 630000 CDF');
SELECT is((public.create_order_with_items('20000000-0000-0000-0000-000000000002',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":140,"unit":"Paquet"}]',
 'public packs','CDF')).total_amount,630000::numeric,'public packs produces 630000 CDF');
SELECT is((public.create_order_with_items('20000000-0000-0000-0000-000000000002',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1680,"unit":"pièce"}]',
 'public bottles','CDF')).total_amount,840000::numeric,'public bottles produces 840000 CDF');
SELECT results_eq($$SELECT i.quantity FROM public.order_items i
 JOIN public.sales_orders o ON o.id=i.order_id
 WHERE o.notes IN ('public bottles','public packs','public palette') ORDER BY o.notes$$,
 $$VALUES (1680),(1680),(1680)$$,'all public sale packaging choices persist 1680 stock units');
SELECT lives_ok($$SELECT pg_temp.approve_test_tariff(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','CDF',510000)$$,'editing a package tariff succeeds');
SELECT lives_ok($$SELECT pg_temp.approve_test_tariff(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','USD',225)$$,'explicit USD tariff can coexist with CDF tariff');
SELECT is(public.quote_order_sale_price(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','USD'),225::numeric,'exact-currency price takes precedence');
SELECT lives_ok($$SELECT pg_temp.approve_test_tariff(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','USD',NULL), pg_temp.approve_test_tariff(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','CDF',NULL)$$,'admin can remove both packaged tariffs');
SELECT is(public.quote_order_sale_price(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',
 'Palette','CDF'),630000::numeric,'catalogue price resumes after removal');
RESET ROLE;
SELECT results_eq($$SELECT i.quantity,i.sale_unit_price,i.line_total
 FROM public.order_items i JOIN public.sales_orders o ON o.id=i.order_id
 WHERE o.notes='negotiated B2B'$$,
 $$VALUES (1680,500000::numeric,500000::numeric)$$,'historical order retains the exact tariff after edits and deletion');
SELECT ok(EXISTS(SELECT 1 FROM public.audit_logs WHERE table_name='customer_packaged_prices'
 AND user_id='10000000-0000-0000-0000-000000000001' AND action_type='update'
 AND (old_values->>'price')::numeric=500000 AND (new_values->>'price')::numeric=510000),
 'price audit records actor and both values');
SELECT ok(EXISTS(SELECT 1 FROM public.manual_invoice_details
 WHERE snapshot->'invoice'->>'customer_id'='20000000-0000-0000-0000-000000000001'
   AND (snapshot->'lines'->0->>'unit_price')::numeric=500000
   AND (snapshot->'lines'->0->>'line_total')::numeric=500000),
 'manual invoice snapshot persists after editing and deleting the tariff');
SELECT results_eq($$SELECT action_type::text FROM public.audit_logs
 WHERE table_name='customer_packaged_prices' AND user_id='10000000-0000-0000-0000-000000000001'
   AND coalesce(new_values,old_values)->>'currency'='CDF'
 ORDER BY action_type::text$$,$$VALUES ('delete'),('insert'),('update')$$,
 'tariff audit captures creation, update and deletion');
SELECT is(500000::numeric - public.inventory_weighted_issue(500000,1680,1680),0::numeric,
 'a palette sold at its weighted acquisition value has zero gross margin');

SET LOCAL ROLE authenticated;
SELECT is((public.issue_manual_invoice(gen_random_uuid(),'20000000-0000-0000-0000-000000000002','CDF',
 jsonb_build_object('issue_date',(now() AT TIME ZONE 'Africa/Kinshasa')::date,'payment_mode','cash',
 'home_delivery',false,'delivery_fee',0,'expected_total',630000,
 'items','[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit":"Palette","unit_price":630000}]'::jsonb)
 )->'invoice'->>'total_amount')::numeric,630000::numeric,'manual invoice uses the independent public palette price');
SELECT pg_temp.approve_test_tariff('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','Paquet','CDF',4000);
SELECT is((public.create_order_with_items('20000000-0000-0000-0000-000000000002',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":140,"unit":"Paquet"}]',
 'negotiated packs only','CDF')).total_amount,560000::numeric,'140 negotiated packs use the per-pack price, not the pallet tariff');
SELECT is(public.quote_order_sale_price('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','Palette','CDF'),
  630000::numeric,'a negotiated pack leaves the public palette price intact');
SELECT pg_temp.approve_test_tariff('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','Palette','CDF',500000);
SELECT pg_temp.approve_test_tariff('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','pièce','CDF',475);
SELECT is((public.create_order_with_items('20000000-0000-0000-0000-000000000002',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit":"Palette"},{"product_id":"30000000-0000-0000-0000-000000000001","quantity":2,"unit":"Paquet"},{"product_id":"30000000-0000-0000-0000-000000000001","quantity":1,"unit":"pièce"}]',
 'all package prices negotiated','CDF')).total_amount,508475::numeric,'three independent negotiated prices apply in the same order');
RESET ROLE;
UPDATE public.products SET sale_packaged_prices=jsonb_set(sale_packaged_prices,'{Palette}','640000')
WHERE id='30000000-0000-0000-0000-000000000001';
SELECT results_eq($$SELECT i.sale_unit_price,i.line_total FROM public.order_items i
 JOIN public.sales_orders o ON o.id=i.order_id WHERE o.notes='public palette'$$,
 $$VALUES (630000::numeric,630000::numeric)$$,'editing public palette price leaves the previous order intact');
SELECT is((SELECT (sale_packaged_prices->>'Paquet')::numeric FROM public.products WHERE id='30000000-0000-0000-0000-000000000001'),
  4500::numeric,'editing public palette price leaves public pack price unchanged');

SELECT ok(EXISTS(SELECT 1 FROM public.manual_invoice_details
 WHERE snapshot->'invoice'->>'customer_id'='20000000-0000-0000-0000-000000000002'
   AND (snapshot->'lines'->0->>'unit_price')::numeric=630000
   AND (snapshot->'lines'->0->>'line_total')::numeric=630000),
 'issued public palette invoice stays at 630000 after the catalogue price changes');

-- Deliver the same negotiated order against the weighted cost of a received palette.
DO $$
DECLARE
  product constant uuid := '30000000-0000-0000-0000-000000000001';
  site constant uuid := '40000000-0000-0000-0000-000000000001';
  supplier constant uuid := '80000000-0000-0000-0000-000000000001';
  sale uuid := (SELECT id FROM public.sales_orders WHERE notes='negotiated B2B');
  remaining integer := (SELECT quantity FROM public.inventory_stock WHERE product_id=product AND warehouse_id=site);
  purchase uuid := gen_random_uuid();
  purchase_line uuid := gen_random_uuid();
  invoice uuid;
  mission uuid;
  receipt constant uuid := '88000000-0000-0000-0000-000000000001';
  admin constant uuid := '10000000-0000-0000-0000-000000000001';
  driver constant uuid := '10000000-0000-0000-0000-000000000006';
  day date := (now() AT TIME ZONE 'Africa/Kinshasa')::date;
  period date := date_trunc('month',day)::date;
  proof text := admin::text || '/' || receipt::text || '.pdf';
  base text := (SELECT unit_of_measure FROM public.products WHERE id=product);
  cash constant uuid := '86000000-0000-0000-0000-000000000001';
  report_before jsonb;
  report_after jsonb;
  balance_before numeric;
  line record;
BEGIN
  PERFORM public.adjust_stock(product,site,-remaining,'Reset test quantity before priced receipt');
  INSERT INTO public.purchases(id,supplier_id,purchase_date,total_amount,currency,exchange_rate,status,payment_status,warehouse_id)
    VALUES(purchase,supplier,now(),500000,'CDF',1,'pending','pending',site);
  INSERT INTO public.purchase_items(id,purchase_id,product_id,quantity,unit_cost,total_cost,purchase_unit,stock_unit,base_units_per_purchase_unit)
    VALUES(purchase_line,purchase,product,1,500000,500000,'Palette',base,1680);
  PERFORM public.receive_purchase_item(purchase_line,site,1,gen_random_uuid());
  PERFORM public.transition_order_status(sale,'confirmed');
  PERFORM public.transition_order_status(sale,'processing');
  PERFORM public.transition_order_status(sale,'shipped');
  UPDATE public.sales_orders SET payment_type='credit' WHERE id=sale;
  invoice := (public.issue_order_invoice(sale,now()+interval '30 days')).id;
  mission := public.plan_order_delivery(sale,driver,site,'Recette palette',day);
  PERFORM set_config('request.jwt.claim.sub',driver::text,true);
  IF public.confirm_delivery_mission(mission)->>'success' IS DISTINCT FROM 'true'
    THEN RAISE EXCEPTION 'Negotiated sale delivery failed'; END IF;
  PERFORM set_config('request.jwt.claim.sub',admin::text,true);
  IF coalesce((SELECT quantity FROM public.inventory_stock WHERE product_id=product AND warehouse_id=site),0) <> 0
    THEN RAISE EXCEPTION 'Delivered palette did not consume all 1680 received base units'; END IF;

  SELECT amount,cost INTO STRICT line
  FROM public.report_accounting_lines(now()-interval '1 hour',now()+interval '1 hour','CDF')
  WHERE kind='sale' AND id=invoice;
  IF line.amount IS DISTINCT FROM 500000::numeric OR line.cost IS DISTINCT FROM 500000::numeric
    THEN RAISE EXCEPTION 'Negotiated sale or CMP did not reconcile: %',line; END IF;

  BEGIN
    PERFORM public.save_supplier_rebate_agreement(supplier,period,NULL,NULL);
    RAISE EXCEPTION 'Rebate agreement accepted an omitted rate';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  PERFORM public.save_supplier_rebate_agreement(supplier,period,NULL,5);
  PERFORM public.register_supplier_bill_with_tax_details(purchase,'RPC-PALETTE-BILL',day,510000,day,500000,10000);
  INSERT INTO storage.objects(bucket_id,name,owner) VALUES('supplier-rebate-proofs',proof,admin);
  SELECT current_balance INTO STRICT balance_before FROM public.cash_registers WHERE id=cash;
  report_before := public.get_report_profit(now()-interval '1 hour',now()+interval '1 hour','CDF');
  PERFORM public.receive_supplier_rebate(receipt,supplier,period,'CDF',25000,proof,'cash',cash);
  PERFORM public.receive_supplier_rebate(receipt,supplier,period,'CDF',25000,proof,'cash',cash);
  report_after := public.get_report_profit(now()-interval '1 hour',now()+interval '1 hour','CDF');
  IF (report_after->>'netProfit')::numeric IS DISTINCT FROM (report_before->>'netProfit')::numeric+25000
  OR report_after->'grossProfit' IS DISTINCT FROM report_before->'grossProfit'
  OR (SELECT current_balance FROM public.cash_registers WHERE id=cash) IS DISTINCT FROM balance_before+25000
  OR (SELECT count(*) FROM public.cash_movements WHERE related_entity_id=receipt
      AND movement_type='in' AND currency='CDF' AND amount=25000 AND cash_register_id=cash)<>1
  OR NOT EXISTS (
    SELECT 1 FROM public.supplier_rebate_receipts WHERE id=receipt AND amount=25000 AND expected_at_receipt=25000
  ) OR (SELECT count(*) FROM public.operational_treasury_postings
        WHERE source_id=receipt AND signed_amount=25000) <> 1 THEN
    RAISE EXCEPTION 'Rebate failed to reconcile independently of sales';
  END IF;
  PERFORM public.save_supplier_rebate_agreement(
    supplier,(period + interval '1 month')::date,NULL,7.5);
  PERFORM public.save_supplier_rebate_agreement(
    supplier,(period + interval '2 months')::date,NULL,NULL,true);
  IF (SELECT expected FROM public.supplier_rebate_monthly_due(period)
       WHERE supplier_id=supplier AND currency='CDF') IS DISTINCT FROM 25000::numeric THEN
    RAISE EXCEPTION 'The rate revision or closure changed an already collected period';
  END IF;
END;
$$;
SELECT pass('invoice and weighted stock cost both equal 500000 CDF; 25000 CDF rebate credits cash and net profit once without changing gross margin');

-- Pricing proposals: permissions, atomic decision and notification.
CREATE TEMP TABLE pricing_proposal_fixtures(label text PRIMARY KEY,id uuid NOT NULL);
GRANT SELECT,INSERT ON pricing_proposal_fixtures TO authenticated;
INSERT INTO auth.users(id,email,email_confirmed_at) VALUES
 ('10000000-0000-0000-0000-000000000011','pricing-manager@test.local',now()),
 ('10000000-0000-0000-0000-000000000012','pricing-site-manager@test.local',now());
SELECT public.admin_update_user_access('10000000-0000-0000-0000-000000000011','Pricing manager',
 NULL,NULL,NULL,ARRAY['manager'],ARRAY[]::uuid[]);
SELECT public.admin_update_user_access('10000000-0000-0000-0000-000000000012','Pricing site manager',
 NULL,NULL,NULL,ARRAY['site_manager'],ARRAY['40000000-0000-0000-0000-000000000001'::uuid]);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
SELECT throws_ok($$SELECT public.propose_customer_pricing(
 '20000000-0000-0000-0000-000000000002','[]','Hors portefeuille')$$,'42501',NULL,
 'commercial cannot propose for a customer outside their portfolio');
INSERT INTO pricing_proposal_fixtures SELECT 'group',public.propose_customer_pricing(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000001","sale_unit":"Palette","price":500000,"currency":"CDF"},
   {"product_id":"30000000-0000-0000-0000-000000000001","sale_unit":"Paquet","price":4000,"currency":"CDF"},
   {"product_id":"30000000-0000-0000-0000-000000000002","sale_unit":"pièce","price":40,"currency":"CDF"}]',
 'Accord groupé');
SELECT is(public.quote_order_sale_price(
 '20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001','Palette','CDF'),
 640000::numeric,'pending proposal leaves catalogue price unchanged');
SELECT throws_ok($$SELECT public.approve_customer_pricing_proposal(
 (SELECT id FROM pricing_proposal_fixtures WHERE label='group'))$$,'42501',NULL,
 'commercial cannot approve their own proposal');
INSERT INTO pricing_proposal_fixtures SELECT 'reject',public.propose_customer_pricing(
 '20000000-0000-0000-0000-000000000001',
 '[{"product_id":"30000000-0000-0000-0000-000000000002","sale_unit":"pièce","price":45,"currency":"CDF"}]',
 'Demande à rejeter');
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000012',true);
SELECT throws_ok($$SELECT public.approve_customer_pricing_proposal(
 (SELECT id FROM pricing_proposal_fixtures WHERE label='group'))$$,'42501',NULL,
 'site manager cannot approve pricing');
SELECT is((SELECT count(*) FROM public.customer_pricing_proposals WHERE id=
 (SELECT id FROM pricing_proposal_fixtures WHERE label='group')),0::bigint,
 'site manager cannot read another requester proposal');
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',true);
SELECT throws_ok($$SELECT public.propose_customer_pricing(
 '20000000-0000-0000-0000-000000000001','[]','Comptabilité')$$,'42501',NULL,
 'accounting cannot propose negotiated pricing');
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000011',true);
SELECT lives_ok($$SELECT pg_temp.approve_test_tariff(
 '20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000002','pièce','CDF',45)$$,
 'global manager can submit and self approve');
RESET ROLE;
UPDATE public.products SET is_active=false WHERE id='30000000-0000-0000-0000-000000000002';
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.approve_customer_pricing_proposal(
 (SELECT id FROM pricing_proposal_fixtures WHERE label='group'))$$,'22023',NULL,
 'an inactive product prevents processing the whole proposal');
RESET ROLE;
SELECT ok(NOT EXISTS(SELECT FROM public.customer_packaged_prices
 WHERE customer_id='20000000-0000-0000-0000-000000000001'),
 'a failed group approval applies no partial prices');
UPDATE public.products SET is_active=true WHERE id='30000000-0000-0000-0000-000000000002';
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.approve_customer_pricing_proposal(
 (SELECT id FROM pricing_proposal_fixtures WHERE label='group'))$$,'manager approves a grouped proposal');
SELECT throws_ok($$SELECT public.reject_customer_pricing_proposal(
 (SELECT id FROM pricing_proposal_fixtures WHERE label='reject'),' ')$$,'22023',NULL,'rejection requires a reason');
SELECT lives_ok($$SELECT public.reject_customer_pricing_proposal(
 (SELECT id FROM pricing_proposal_fixtures WHERE label='reject'),'Tarif insuffisant')$$,
 'global manager rejects with a reason');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.customer_packaged_prices t
 WHERE t.customer_id='20000000-0000-0000-0000-000000000001'
   AND (t.sale_unit,t.price) IN (('palette',500000),('paquet',4000),('pièce',40))),
 3::bigint,'all group lines are applied atomically');
SELECT ok(EXISTS(SELECT FROM public.notification_queue
 WHERE recipient_id='10000000-0000-0000-0000-000000000002'
   AND related_entity_id=(SELECT id FROM pricing_proposal_fixtures WHERE label='reject')
   AND message LIKE '%Tarif insuffisant%'),'the commercial receives the rejection reason');
SELECT is((SELECT count(*) FROM public.operation_journal
 WHERE source_id=(SELECT id FROM pricing_proposal_fixtures WHERE label='group')
   AND operation_type IN ('tarif_negocie_propose','tarif_negocie_approuve')),
 2::bigint,'journal records proposal and approval');

SELECT * FROM finish();
ROLLBACK;
