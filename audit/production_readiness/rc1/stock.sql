-- Gate only. Fixtures are rolled back; generated document sequences may advance.
-- Reproduces the current sale-unit gap, then checks delivery and CMP with 24 base units.
DO $qa$
DECLARE
  actor uuid; supplier uuid:=gen_random_uuid(); product uuid:=gen_random_uuid();
  customer uuid:=gen_random_uuid(); depot uuid:=gen_random_uuid();
  purchase public.purchases; sale public.sales_orders; package_sale public.sales_orders;
  line uuid; delivery uuid; balance integer; cost numeric; value_cdf numeric;
BEGIN
  SELECT id INTO STRICT actor FROM public.user_profiles
  WHERE role='admin' AND is_active AND NOT must_change_password LIMIT 1;
  PERFORM set_config('request.jwt.claim.sub',actor::text,true);
  INSERT INTO public.suppliers(id,company_name,is_active) VALUES(supplier,'QA RC1',true);
  INSERT INTO public.customers(id,company_name,contact_person,email,phone,is_active)
  VALUES(customer,'QA RC1','QA',customer||'@example.invalid','000',true);
  INSERT INTO public.warehouse_locations(id,name,is_active) VALUES(depot,'QA RC1 '||depot,true);
  SET LOCAL ROLE authenticated;
  INSERT INTO public.products(id,sku,name,unit_price,currency,is_active,supplier_id,inventory_packaging)
  VALUES(product,product::text,'QA RC1 emballage',375,'CDF',true,supplier,
      '{"base_unit":"bouteille","packages":{"Paquet":12,"Palette":1680}}');
  purchase := public.create_destination_purchase(supplier,
      jsonb_build_array(jsonb_build_object('product_id',product,'quantity',1,
        'unit_cost',500000,'purchase_unit','Palette','base_units_per_purchase_unit',1680)),
      'CDF',1,'QA RC1','resale');
  RESET ROLE;
  SELECT id INTO STRICT line FROM public.purchase_items WHERE purchase_id=purchase.id;
  SET LOCAL ROLE authenticated;
  PERFORM public.receive_purchase_item(line,depot,1,gen_random_uuid());
  RESET ROLE;
  SELECT s.quantity,v.value_cdf INTO STRICT balance,value_cdf
    FROM public.inventory_stock s JOIN public.inventory_valuations v ON v.stock_id=s.id
    WHERE s.product_id=product AND s.warehouse_id=depot;
  IF balance<>1680 OR value_cdf<>500000 THEN RAISE EXCEPTION 'Receipt mismatch'; END IF;

  SET LOCAL ROLE authenticated;
  package_sale := public.create_order_with_items(customer,jsonb_build_array(
    jsonb_build_object('product_id',product,'quantity',2,'sale_unit','Paquet')));
  sale := public.create_order_with_items(customer,jsonb_build_array(
    jsonb_build_object('product_id',product,'quantity',24)));
  PERFORM public.transition_order_status(sale.id,'confirmed');
  PERFORM public.transition_order_status(sale.id,'processing');
  PERFORM public.transition_order_status(sale.id,'shipped');
  RESET ROLE;
  IF (SELECT quantity FROM public.order_items WHERE order_id=package_sale.id) IS DISTINCT FROM 2 THEN
      RAISE EXCEPTION 'Unité de vente: le résultat ne correspond plus au défaut reproduit';
  END IF;
  INSERT INTO public.deliveries(order_id,delivery_address,status)
      VALUES(sale.id,'QA RC1','pending') RETURNING id INTO delivery;
  SET LOCAL ROLE authenticated;
  PERFORM public.assign_delivery_warehouse(delivery,depot);
  IF (public.confirm_delivery(delivery)->>'success') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'Handover failed';
  END IF;
  RESET ROLE;
  SELECT s.quantity,v.value_cdf INTO STRICT balance,value_cdf
    FROM public.inventory_stock s JOIN public.inventory_valuations v ON v.stock_id=s.id
    WHERE s.product_id=product AND s.warehouse_id=depot;
  SELECT -c.value_delta_cdf INTO STRICT cost
    FROM public.stock_movements m JOIN public.inventory_movement_costs c ON m.id=c.movement_id
    WHERE m.reference_id=delivery AND c.quantity_delta=-24;
  IF balance<>1656 OR round(value_cdf/balance,2)<>297.62 OR round(cost,2)<>7142.86 THEN
    RAISE EXCEPTION 'Handover or moving-average cost mismatch';
  END IF;
  RAISE SQLSTATE 'P9999';
EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
END;
$qa$;
