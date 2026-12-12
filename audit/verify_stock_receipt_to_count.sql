-- Gate only. All fixtures are rolled back.
BEGIN;
SELECT set_config('request.jwt.claim.sub', (
    SELECT id::text FROM public.user_profiles WHERE role = 'admin' AND is_active LIMIT 1
), true);
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE
    label text := 'QA-STOCK-' || gen_random_uuid();
    product uuid;
    supplier uuid;
    origin uuid;
    destination uuid;
    purchase public.purchases;
    line uuid;
    request_id uuid := gen_random_uuid();
    transfer_id uuid;
    count_id uuid;
BEGIN
    INSERT INTO public.suppliers (company_name, is_active)
    VALUES (label, true) RETURNING id INTO supplier;
    INSERT INTO public.products (name, sku, unit_price, currency, is_active, supplier_id)
    VALUES (label, label, 10, 'CDF', true, supplier) RETURNING id INTO product;
    INSERT INTO public.warehouse_locations (name, is_active)
    VALUES (label || ' origine', true) RETURNING id INTO origin;
    INSERT INTO public.warehouse_locations (name, is_active)
    VALUES (label || ' destination', true) RETURNING id INTO destination;
    SELECT * INTO purchase FROM public.create_purchase_with_items(
        supplier, jsonb_build_array(jsonb_build_object(
            'product_id', product, 'quantity', 10, 'unit_cost', 5
        )), 'CDF', null, null
    );
    SELECT purchase_item_id INTO STRICT line FROM public.list_warehouse_purchase_receipts()
    WHERE purchase_number = purchase.purchase_number AND remaining_quantity = 10;

    PERFORM public.receive_purchase_item(line, origin, 6, request_id);
    PERFORM public.receive_purchase_item(line, origin, 6, request_id);
    IF (SELECT quantity FROM public.inventory_stock WHERE product_id = product AND warehouse_id = origin) IS DISTINCT FROM 6
       OR (SELECT remaining_quantity FROM public.list_warehouse_purchase_receipts()
           WHERE purchase_item_id = line) IS DISTINCT FROM 4
    THEN RAISE EXCEPTION 'Réception et reliquat incohérents'; END IF;

    transfer_id := public.transfer_stock(product, origin, destination, 2, 'Transfert recette');
    IF (SELECT count(*) FROM public.stock_movements WHERE reference_id = transfer_id) <> 2
       OR (SELECT quantity FROM public.inventory_stock WHERE product_id = product AND warehouse_id = origin) IS DISTINCT FROM 4
       OR (SELECT quantity FROM public.inventory_stock WHERE product_id = product AND warehouse_id = destination) IS DISTINCT FROM 2
    THEN RAISE EXCEPTION 'Transfert incohérent'; END IF;

    count_id := public.record_physical_stock_count(product, destination, 2, 1, 'Comptage recette');
    IF (SELECT quantity FROM public.inventory_stock WHERE product_id = product AND warehouse_id = destination) IS DISTINCT FROM 1
       OR NOT EXISTS (
           SELECT 1 FROM public.stock_movements
           WHERE reference_id = count_id AND quantity = -1 AND reference_type = 'physical_count'
       )
    THEN RAISE EXCEPTION 'Comptage incohérent'; END IF;
END;
$qa$;
ROLLBACK;
SELECT 'PASS réception partielle, transfert, comptage et journal' AS result;
