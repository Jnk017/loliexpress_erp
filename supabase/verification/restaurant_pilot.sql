DO $smoke$
DECLARE
    actor uuid;
    supplier uuid := gen_random_uuid();
    ingredient uuid := gen_random_uuid();
    purchase uuid := gen_random_uuid();
    line uuid := gen_random_uuid();
    resale uuid := gen_random_uuid();
    kitchen uuid;
    cash uuid := gen_random_uuid();
    receipt uuid := gen_random_uuid();
    dish uuid;
    recipe uuid;
    revised uuid;
    sold uuid := gen_random_uuid();
    cancelled uuid := gen_random_uuid();
    lost uuid := gen_random_uuid();
    shortage uuid := gen_random_uuid();
    label text := 'QA Restaurant ' || gen_random_uuid()::text;
BEGIN
    SELECT id INTO STRICT actor FROM public.user_profiles
    WHERE role='admin' AND is_active AND NOT must_change_password ORDER BY id LIMIT 1;
    PERFORM set_config('request.jwt.claim.sub',actor::text,true);
    PERFORM set_config('request.jwt.claim.role','authenticated',true);

    INSERT INTO public.suppliers(id,company_name,is_active) VALUES (supplier,label,true);
    INSERT INTO public.products(id,sku,name,unit_price,currency,is_active,supplier_id,inventory_packaging)
    VALUES (ingredient,ingredient::text,label,400,'CDF',true,supplier,
        '{"base_unit":"bouteille","packages":{"Palette":1680}}');
    kitchen := public.create_kitchen_warehouse(label);
    INSERT INTO public.warehouse_locations(id,name,is_active,stock_purpose)
    VALUES (resale,label || ' revente',true,'resale');
    INSERT INTO public.cash_registers(id,name,currency,opening_balance,current_balance,is_active)
    VALUES (cash,label,'CDF',0,0,true);
    -- Supply a fixture purchase number so this test leaves the live sequence untouched.
    INSERT INTO public.purchases(id,purchase_number,supplier_id,total_amount,currency,exchange_rate,status,stock_purpose,created_by)
    VALUES (purchase,'QA-' || purchase::text,supplier,500000,'CDF',1,'pending','kitchen',actor);
    INSERT INTO public.purchase_items(id,purchase_id,product_id,quantity,unit_cost,total_cost,purchase_unit)
    VALUES (line,purchase,ingredient,1,500000,500000,'Palette');

    BEGIN
        PERFORM public.receive_purchase_item(line,resale,1,receipt);
        RAISE EXCEPTION 'Resale warehouse accepted a kitchen purchase';
    EXCEPTION WHEN SQLSTATE 'P4301' THEN NULL;
    END;
    PERFORM public.receive_purchase_item(line,kitchen,1,receipt);
    PERFORM public.receive_purchase_item(line,kitchen,1,receipt);
    IF NOT EXISTS (
        SELECT 1 FROM public.inventory_stock s JOIN public.inventory_valuations v ON v.stock_id=s.id
        WHERE s.product_id=ingredient AND s.warehouse_id=kitchen
          AND s.quantity=1680 AND v.quantity=1680 AND v.value_cdf=500000
    ) OR EXISTS (
        SELECT 1 FROM public.inventory_stock WHERE product_id=ingredient AND warehouse_id=resale
    ) THEN
        RAISE EXCEPTION 'Receipt did not isolate and value 1680 kitchen units';
    END IF;

    dish := public.save_restaurant_recipe(NULL,label,4500,'CDF',jsonb_build_array(
        jsonb_build_object('product_id',ingredient,'quantity',12,'stock_unit','bouteille')));
    SELECT id INTO STRICT recipe FROM public.restaurant_recipes WHERE dish_id=dish AND version=1;
    PERFORM public.create_restaurant_ticket(sold,recipe,kitchen,1);
    PERFORM public.create_restaurant_ticket(cancelled,recipe,kitchen,1);
    PERFORM public.create_restaurant_ticket(lost,recipe,kitchen,1);
    PERFORM public.save_restaurant_recipe(dish,label,9000,'CDF',jsonb_build_array(
        jsonb_build_object('product_id',ingredient,'quantity',24,'stock_unit','bouteille')));
    SELECT id INTO STRICT revised FROM public.restaurant_recipes WHERE dish_id=dish AND version=2;

    PERFORM public.transition_restaurant_ticket(cancelled,'cancel');
    PERFORM public.transition_restaurant_ticket(sold,'prepare');
    PERFORM public.transition_restaurant_ticket(sold,'prepare');
    PERFORM public.transition_restaurant_ticket(sold,'sell','cash',cash);
    PERFORM public.transition_restaurant_ticket(sold,'sell','cash',cash);
    PERFORM public.transition_restaurant_ticket(lost,'prepare');
    PERFORM public.transition_restaurant_ticket(lost,'lose',p_reason=>'Test de perte');
    PERFORM public.transition_restaurant_ticket(lost,'lose',p_reason=>'Test de perte');
    PERFORM public.create_restaurant_ticket(shortage,revised,kitchen,100);
    BEGIN
        PERFORM public.transition_restaurant_ticket(shortage,'prepare');
        RAISE EXCEPTION 'Preparation accepted insufficient stock';
    EXCEPTION WHEN SQLSTATE 'P4302' THEN NULL;
    END;

    IF (SELECT quantity FROM public.inventory_stock WHERE product_id=ingredient AND warehouse_id=kitchen)
        IS DISTINCT FROM 1656
        OR (SELECT count(*) FROM public.stock_movements WHERE product_id=ingredient
            AND reference_type='restaurant_preparation' AND quantity=12 AND reference_id IN (sold,lost))<>2
        OR EXISTS (SELECT 1 FROM public.stock_movements WHERE reference_id IN (cancelled,shortage)) THEN
        RAISE EXCEPTION 'Incorrect recipe snapshot, stock deduction, cancellation or retry';
    END IF;
    IF (SELECT current_balance FROM public.cash_registers WHERE id=cash) IS DISTINCT FROM 4500
        OR (SELECT count(*) FROM public.operational_treasury_postings
            WHERE account_id=cash AND source_type='restaurant_sale' AND source_id=sold)<>1 THEN
        RAISE EXCEPTION 'Sale was not posted exactly once at the snapshot price';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.expenses WHERE id=lost AND status='executed'
        AND category='Perte/Casse Restaurant' AND currency='CDF' AND amount=3571.43)
        OR NOT EXISTS (SELECT 1 FROM public.restaurant_tickets WHERE id=lost AND status='lost')
        OR NOT EXISTS (SELECT 1 FROM public.restaurant_tickets WHERE id=cancelled AND status='cancelled')
        OR NOT EXISTS (SELECT 1 FROM public.restaurant_tickets WHERE id=shortage AND status='ordered') THEN
        RAISE EXCEPTION 'Incorrect loss valuation or ticket status';
    END IF;

    -- Roll back the fixtures and all effects of the tested operations.
    RAISE SQLSTATE 'P9999';
EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
END;
$smoke$;
