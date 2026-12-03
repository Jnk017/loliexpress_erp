-- Fixture for the disposable Supabase project loli-invoice-pdf-qa only.
BEGIN;
DO $fixture$
DECLARE
  accountant uuid;
  customer constant uuid := 'b14ee53b-c2b2-4beb-a829-99c887de0351';
  product constant uuid := 'b14ee53b-c2b2-4beb-a829-99c887de0352';
  order_id_fixture constant uuid := 'b14ee53b-c2b2-4beb-a829-99c887de0353';
BEGIN
  SELECT id INTO STRICT accountant FROM auth.users WHERE email='qa-invoice-pdf@example.invalid';
  UPDATE public.user_profiles SET role='comptable', is_active=true, must_change_password=false
    WHERE id=accountant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Fixture user profile missing'; END IF;

  PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
  INSERT INTO public.customers(id,company_name,contact_person,email,phone,is_active)
    VALUES (customer,'001 QA client facture 035','QA','qa-pdf-customer@example.invalid','000',true);
  INSERT INTO public.products(id,sku,name,unit_price,currency,is_active)
    VALUES (product,'QA-INVOICE-035','001 QA article facture 035',99,'CDF',true);
  INSERT INTO public.sales_orders(id,order_number,customer_id,sales_rep_id,subtotal,tax_amount,
    discount_amount,total_amount,order_status,payment_status,currency,exchange_rate,payment_type)
    VALUES (order_id_fixture,'QA-FACTURE-035',customer,accountant,50,0,10,40,'confirmed','pending','CDF',1,'credit');
  INSERT INTO public.order_items(order_id,product_id,quantity,unit_price,line_total)
    VALUES (order_id_fixture,product,2,25,50);
END;
$fixture$;
COMMIT;
