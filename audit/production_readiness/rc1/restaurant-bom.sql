-- Gate only. Fixtures are rolled back; generated document sequences may advance.
DO $qa$
DECLARE
  actor uuid; supplier uuid:=gen_random_uuid(); meat uuid:=gen_random_uuid();
  bread uuid:=gen_random_uuid(); cash uuid:=gen_random_uuid(); kitchen uuid; dish uuid;
  ticket uuid:=gen_random_uuid(); recipe uuid; purchase public.purchases; line record;
BEGIN
  SELECT id INTO STRICT actor FROM public.user_profiles
  WHERE role='admin' AND is_active AND NOT must_change_password LIMIT 1;
  PERFORM set_config('request.jwt.claim.sub',actor::text,true);
  INSERT INTO public.suppliers(id,company_name,is_active) VALUES(supplier,'QA RC1 Cuisine',true);
  INSERT INTO public.products(id,sku,name,unit_price,currency,is_active,supplier_id,inventory_packaging)
  VALUES(meat,meat::text,'QA Viande',10,'CDF',true,supplier,
      '{"base_unit":"g","packages":{"Kg":1000}}'),
        (bread,bread::text,'QA Pain',100,'CDF',true,supplier,
      '{"base_unit":"pièce","packages":{}}');
  INSERT INTO public.cash_registers(id,name,currency,opening_balance,current_balance,is_active)
  VALUES(cash,'QA Cuisine','CDF',0,0,true);

  SET LOCAL ROLE authenticated;
  kitchen:=public.create_kitchen_warehouse('QA RC1 '||supplier::text);
  dish:=public.save_restaurant_recipe(NULL,'QA Brochette',4500,'CDF',
      jsonb_build_array(jsonb_build_object('product_id',meat,'quantity',150,'stock_unit','g'),
      jsonb_build_object('product_id',bread,'quantity',1,'stock_unit','pièce')));
  RESET ROLE;
  SELECT id INTO STRICT recipe FROM public.restaurant_recipes WHERE dish_id=dish AND version=1;
  SET LOCAL ROLE authenticated;
  PERFORM public.create_restaurant_ticket(ticket,recipe,kitchen,1);
  BEGIN
    PERFORM public.transition_restaurant_ticket(ticket,'prepare');
    RAISE EXCEPTION 'Stock insuffisant accepté';
  EXCEPTION WHEN SQLSTATE 'P4302' THEN NULL;
  END;
  purchase:=public.create_destination_purchase(supplier,jsonb_build_array(
      jsonb_build_object('product_id',meat,'quantity',1,'unit_cost',10000,'purchase_unit','Kg'),
      jsonb_build_object('product_id',bread,'quantity',10,'unit_cost',100,'purchase_unit','pièce')),
      'CDF',1,'QA RC1 Cuisine','kitchen');
  RESET ROLE;
  FOR line IN SELECT id,quantity FROM public.purchase_items WHERE purchase_id=purchase.id LOOP
    SET LOCAL ROLE authenticated;
    PERFORM public.receive_purchase_item(line.id,kitchen,line.quantity,gen_random_uuid());
    RESET ROLE;
  END LOOP;
  SET LOCAL ROLE authenticated;
  PERFORM public.transition_restaurant_ticket(ticket,'prepare');
  PERFORM public.transition_restaurant_ticket(ticket,'sell','cash',cash);
  RESET ROLE;
  IF (SELECT quantity FROM public.inventory_stock WHERE product_id=meat AND warehouse_id=kitchen) IS DISTINCT FROM 850
      OR (SELECT quantity FROM public.inventory_stock WHERE product_id=bread AND warehouse_id=kitchen) IS DISTINCT FROM 9
      OR (SELECT prepared_cost_cdf FROM public.restaurant_tickets WHERE id=ticket AND status='sold') IS DISTINCT FROM 1600
      OR (SELECT current_balance FROM public.cash_registers WHERE id=cash) IS DISTINCT FROM 4500
  THEN RAISE EXCEPTION 'Consommation, coût ou encaissement incorrect'; END IF;
  RAISE SQLSTATE 'P9999';
EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
END;
$qa$;
