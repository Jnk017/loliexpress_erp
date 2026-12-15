BEGIN;
DO $verify$
DECLARE
  actor uuid := gen_random_uuid();
  customer uuid := gen_random_uuid();
  product uuid := gen_random_uuid();
  order_id_fixture uuid := gen_random_uuid();
  invoice public.invoices%ROWTYPE;
  frozen_line public.invoice_lines%ROWTYPE;
  update_rejected boolean := false;
  delete_rejected boolean := false;
BEGIN
  INSERT INTO auth.users(id,email) VALUES (actor, actor::text||'@example.invalid');
  UPDATE public.user_profiles SET role='admin',is_active=true WHERE id=actor;
  PERFORM set_config('request.jwt.claim.sub',actor::text,true);
  INSERT INTO public.customers(id,company_name,contact_person,email,phone,is_active)
    VALUES (customer,'QA PDF','QA',customer::text||'@example.invalid','000',true);
  INSERT INTO public.products(id,sku,name,unit_price,currency,is_active)
    VALUES (product,product::text,'QA PDF',25,'CDF',true);
  INSERT INTO public.sales_orders(id,customer_id,sales_rep_id,subtotal,tax_amount,discount_amount,total_amount,order_status,payment_status,currency,exchange_rate,payment_type)
    VALUES (order_id_fixture,customer,actor,50,0,10,40,'confirmed','pending','CDF',1,'credit');
  INSERT INTO public.order_items(order_id,product_id,quantity,unit_price,line_total)
    VALUES (order_id_fixture,product,2,25,50);
  invoice := public.issue_order_invoice(order_id_fixture,now()+interval '30 days');
  UPDATE public.products SET unit_price=99 WHERE id=product;
  SELECT * INTO STRICT frozen_line FROM public.invoice_lines WHERE invoice_id=invoice.id;
  BEGIN
    UPDATE public.invoice_lines SET net_line_total=198 WHERE id=frozen_line.id;
  EXCEPTION WHEN SQLSTATE 'P4103' THEN update_rejected := true;
  END;
  BEGIN
    DELETE FROM public.invoice_lines WHERE id=frozen_line.id;
  EXCEPTION WHEN SQLSTATE 'P4103' THEN delete_rejected := true;
  END;
  IF frozen_line.original_qty<>2 OR frozen_line.net_unit_price<>20
     OR frozen_line.net_line_total<>40 OR invoice.total_amount<>40
     OR NOT update_rejected OR NOT delete_rejected THEN
    RAISE EXCEPTION 'Issued PDF source failed snapshot or immutability checks';
  END IF;
END;
$verify$;
SELECT true AS frozen_invoice_pdf_lines_pass;
ROLLBACK;
