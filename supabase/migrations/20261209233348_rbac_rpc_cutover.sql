BEGIN;

-- Compatibility predicates keep their original scope for existing callers.
-- Business RPCs use dedicated permissions and retain their ownership checks.
INSERT INTO public.permissions(code) VALUES
    ('compat.buyer'),
    ('compat.accountant'),
    ('compat.warehouse'),
    ('invoices.issue_order'),
    ('purchases.bill'),
    ('orders.fulfill');
INSERT INTO public.role_permissions(role_code, permission_code) VALUES
    ('acheteur', 'compat.buyer'),
    ('comptable', 'compat.accountant'),
    ('warehouse_staff', 'compat.warehouse'),
    ('admin', 'invoices.issue_order'),
    ('manager', 'invoices.issue_order'),
    ('comptable', 'invoices.issue_order'),
    ('admin', 'purchases.bill'),
    ('manager', 'purchases.bill'),
    ('comptable', 'purchases.bill'),
    ('acheteur', 'purchases.bill'),
    ('admin', 'orders.fulfill'),
    ('manager', 'orders.fulfill'),
    ('warehouse_staff', 'orders.fulfill');

CREATE OR REPLACE FUNCTION public.adjust_stock(p_product_id uuid, p_warehouse_id uuid, p_quantity_delta integer, p_reason text, p_reference_id uuid DEFAULT NULL::uuid, p_reference_type text DEFAULT 'manual_adjustment'::text)
 RETURNS inventory_stock
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    stock public.inventory_stock%ROWTYPE;
    ledger_quantity bigint;
BEGIN
    IF NOT public.has_rbac_permission('stock.manage') THEN
        RAISE EXCEPTION 'Stock adjustment denied' USING ERRCODE = '42501';
    END IF;
    IF p_quantity_delta IS NULL OR p_quantity_delta = 0 OR nullif(btrim(p_reason), '') IS NULL THEN
        RAISE EXCEPTION 'Nonzero quantity and reason required' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product_id AND is_active)
        OR NOT EXISTS (SELECT 1 FROM public.warehouse_locations WHERE id = p_warehouse_id AND is_active) THEN
        RAISE EXCEPTION 'Product or warehouse unavailable' USING ERRCODE = '23503';
    END IF;
    INSERT INTO public.inventory_stock(product_id, warehouse_id, quantity)
    VALUES (p_product_id, p_warehouse_id, 0)
    ON CONFLICT (product_id, warehouse_id) DO NOTHING;
    SELECT * INTO STRICT stock FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id = p_warehouse_id FOR UPDATE;
    SELECT coalesce(sum(CASE WHEN movement_type = 'out' THEN -quantity::bigint ELSE quantity END), 0)
    INTO ledger_quantity FROM public.stock_movements
    WHERE product_id = p_product_id AND warehouse_id = p_warehouse_id;
    IF ledger_quantity <> stock.quantity OR ledger_quantity + p_quantity_delta < 0 THEN
        RAISE EXCEPTION 'Stock adjustment would create an invalid balance' USING ERRCODE = '22003';
    END IF;
    INSERT INTO public.stock_movements(product_id, warehouse_id, movement_type, quantity,
        reference_id, reference_type, notes, created_by)
    VALUES (p_product_id, p_warehouse_id, 'adjustment', p_quantity_delta,
        p_reference_id, p_reference_type, btrim(p_reason), auth.uid());
    SELECT * INTO STRICT stock FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id = p_warehouse_id;
    INSERT INTO public.audit_logs(table_name, record_id, action_type, new_values, user_id)
    VALUES ('inventory_stock', stock.id, 'update',
        jsonb_build_object('delta', p_quantity_delta, 'quantity', stock.quantity, 'reason', p_reason), auth.uid());
    RETURN stock;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_unreceived_purchase(p_purchase_id uuid)
 RETURNS purchases
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    purchase_row public.purchases%ROWTYPE;
BEGIN
    IF NOT public.has_rbac_permission('purchases.manage') THEN
        RAISE EXCEPTION 'Purchase cancellation denied' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO purchase_row FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
    IF NOT FOUND OR purchase_row.status IS NULL OR purchase_row.status NOT IN ('pending','cancelled')
        OR EXISTS (SELECT 1 FROM public.purchase_items WHERE purchase_id = p_purchase_id AND received_quantity > 0)
        OR EXISTS (SELECT 1 FROM public.supplier_bills WHERE purchase_id = p_purchase_id) THEN
        RAISE EXCEPTION 'Only unreceived and unbilled purchases can be cancelled' USING ERRCODE = '22023';
    END IF;
    UPDATE public.purchases SET status = 'cancelled' WHERE id = p_purchase_id RETURNING * INTO purchase_row;
    RETURN purchase_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_kitchen_warehouse(p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result uuid;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage') THEN
        RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
    END IF;
    IF coalesce(char_length(btrim(p_name)),0) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Kitchen name required' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.warehouse_locations(name,is_active,stock_purpose)
    VALUES (btrim(p_name),true,'kitchen') RETURNING id INTO result;
    RETURN result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_purchase_with_items(p_supplier_id uuid, p_items jsonb, p_currency text, p_exchange_rate numeric, p_notes text DEFAULT NULL::text)
 RETURNS purchases
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    purchase_row public.purchases%ROWTYPE;
    item record;
    total numeric := 0;
    rate numeric := 1;
BEGIN
    IF NOT public.has_rbac_permission('purchases.manage') THEN
        RAISE EXCEPTION 'Purchase creation denied' USING ERRCODE = '42501';
    END IF;
    IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR p_currency IS NULL
       OR p_currency NOT IN ('CDF', 'USD') THEN
        RAISE EXCEPTION 'Invalid purchase data' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Invalid purchase item count' USING ERRCODE = '22023';
    END IF;
    IF p_currency = 'USD' THEN
        SELECT e.rate INTO rate FROM public.exchange_rates e
        WHERE e.currency_pair = 'USD/CDF' AND e.effective_at <= now() AND e.rate > 0
          AND e.rate::text NOT IN ('NaN', 'Infinity', '-Infinity')
        ORDER BY e.effective_at DESC, e.id DESC LIMIT 1;
        IF rate IS NULL OR (p_exchange_rate IS NOT NULL AND
            (p_exchange_rate::text IN ('NaN', 'Infinity', '-Infinity')
             OR abs(rate - p_exchange_rate) > greatest(0.0001, rate * 0.001))) THEN
            RAISE EXCEPTION 'Missing or stale USD/CDF rate' USING ERRCODE = '22023';
        END IF;
    END IF;
    FOR item IN SELECT * FROM jsonb_to_recordset(p_items)
        AS x(product_id uuid, quantity integer, unit_cost numeric)
    LOOP
        IF item.product_id IS NULL OR item.quantity IS NULL OR item.quantity < 1
            OR item.unit_cost IS NULL OR item.unit_cost < 0
            OR item.unit_cost::text IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Invalid purchase item' USING ERRCODE = '22023';
        END IF;
        total := total + round(round(item.unit_cost, 2) * item.quantity, 2);
    END LOOP;
    INSERT INTO public.purchases(supplier_id, total_amount, currency, exchange_rate, status,
        payment_status, created_by, notes)
    VALUES (p_supplier_id, total, p_currency, rate, 'pending', 'pending', auth.uid(), p_notes)
    RETURNING * INTO purchase_row;
    INSERT INTO public.purchase_items(purchase_id, product_id, quantity, unit_cost, total_cost,
        purchase_unit, base_units_per_purchase_unit)
    SELECT purchase_row.id, x.product_id, x.quantity, round(x.unit_cost, 2),
        round(round(x.unit_cost, 2) * x.quantity, 2), x.purchase_unit, x.base_units_per_purchase_unit
    FROM jsonb_to_recordset(p_items) AS x(product_id uuid, quantity integer, unit_cost numeric,
        purchase_unit text, base_units_per_purchase_unit integer);
    RETURN purchase_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_restaurant_ticket(p_request_id uuid, p_recipe_id uuid, p_warehouse_id uuid, p_quantity integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE existing public.restaurant_tickets%ROWTYPE;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage') THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    IF p_request_id IS NULL OR p_quantity IS NULL OR p_quantity<1 THEN
        RAISE EXCEPTION 'Invalid dish quantity' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text, 41));
    SELECT * INTO existing FROM public.restaurant_tickets WHERE id=p_request_id;
    IF FOUND THEN
        IF ROW(existing.recipe_id,existing.warehouse_id,existing.quantity,existing.created_by)
            IS DISTINCT FROM ROW(p_recipe_id,p_warehouse_id,p_quantity,auth.uid()) THEN
            RAISE EXCEPTION 'Ticket request already used' USING ERRCODE='22023';
        END IF;
        RETURN p_request_id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.warehouse_locations w
        WHERE w.id=p_warehouse_id AND w.is_active AND w.stock_purpose='kitchen')
       OR NOT EXISTS (SELECT 1 FROM public.restaurant_recipes r WHERE r.id=p_recipe_id
           AND r.price*p_quantity<1e16) THEN
        RAISE EXCEPTION 'Active kitchen and recipe required' USING ERRCODE='22023';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.restaurant_recipe_lines l
        WHERE l.recipe_id = p_recipe_id
          AND (l.quantity * p_quantity <> trunc(l.quantity * p_quantity)
               OR l.quantity * p_quantity > 2147483647)
    ) THEN
        RAISE EXCEPTION 'Quantity cannot be represented in the stock unit' USING ERRCODE='P4305';
    END IF;
    INSERT INTO public.restaurant_tickets(id,recipe_id,warehouse_id,quantity,created_by)
    VALUES (p_request_id,p_recipe_id,p_warehouse_id,p_quantity,auth.uid());
    RETURN p_request_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_restaurant_pilot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage') THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'kitchens',coalesce((SELECT jsonb_agg(jsonb_build_object('id',w.id,'name',w.name) ORDER BY w.name)
            FROM public.warehouse_locations w WHERE w.is_active AND w.stock_purpose='kitchen'),'[]'::jsonb),
        'ingredients',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,
            'stock_unit',p.unit_of_measure) ORDER BY p.name,p.id) FROM public.products p WHERE p.is_active
            AND coalesce(p.inventory_packaging->>'base_unit',p.unit_of_measure)=p.unit_of_measure),'[]'::jsonb),
        'recipes',coalesce((SELECT jsonb_agg(jsonb_build_object('dish_id',d.id,'name',d.name,
            'id',r.id,'version',r.version,'price',r.price,'currency',r.currency,
            'lines',(SELECT jsonb_agg(jsonb_build_object('product_id',l.product_id,'quantity',l.quantity,
                'stock_unit',l.stock_unit,'name',p.name) ORDER BY p.name,p.id)
                FROM public.restaurant_recipe_lines l JOIN public.products p ON p.id=l.product_id
                WHERE l.recipe_id=r.id)
            ) ORDER BY d.name,d.id) FROM public.restaurant_dishes d
            CROSS JOIN LATERAL (SELECT * FROM public.restaurant_recipes rr
                WHERE rr.dish_id=d.id ORDER BY rr.version DESC LIMIT 1) r),'[]'::jsonb),
        'tickets',coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id) FROM (
            SELECT t.id,t.quantity,t.status,t.created_at,t.prepared_cost_cdf,t.loss_reason,
                r.price,r.currency,r.version,r.dish_name AS dish,w.name AS kitchen
            FROM public.restaurant_tickets t JOIN public.restaurant_recipes r ON r.id=t.recipe_id
            JOIN public.warehouse_locations w ON w.id=t.warehouse_id
            ORDER BY t.created_at DESC,t.id LIMIT 50
        ) x),'[]'::jsonb)
    ) INTO result;
    RETURN result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_workspace_setup_progress()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    actor uuid := auth.uid();
    progress jsonb := '{}'::jsonb;
BEGIN
    IF public.has_rbac_permission('orders.assigned') THEN
        progress := progress || jsonb_build_object(
            'assigned_customer', EXISTS (SELECT 1 FROM public.customers WHERE commercial_id = actor AND is_active),
            'first_order', EXISTS (SELECT 1 FROM public.sales_orders WHERE sales_rep_id = actor));
    END IF;
    IF public.has_rbac_permission('invoices.issue_order') THEN
        progress := progress || jsonb_build_object(
            'company_profile', EXISTS (SELECT 1 FROM public.company_settings
                WHERE singleton AND company_name IS NOT NULL AND company_address IS NOT NULL),
            'first_invoice', EXISTS (SELECT 1 FROM public.invoices),
            'first_payment', EXISTS (SELECT 1 FROM public.payments));
    END IF;
    IF public.has_rbac_permission('purchases.manage') THEN
        progress := progress || jsonb_build_object(
            'first_supplier', EXISTS (SELECT 1 FROM public.suppliers WHERE is_active),
            'first_purchase', EXISTS (SELECT 1 FROM public.purchases WHERE created_by = actor));
    END IF;
    IF public.has_rbac_permission('catalog.manage') THEN
        progress := progress || jsonb_build_object(
            'first_product', EXISTS (SELECT 1 FROM public.products WHERE is_active));
    END IF;
    IF progress = '{}'::jsonb THEN
        RAISE EXCEPTION 'Workspace setup unavailable' USING ERRCODE = '42501';
    END IF;
    RETURN progress;
END;
$function$;

CREATE OR REPLACE FUNCTION public.is_acheteur()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('compat.buyer')
$function$;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('security.admin')
$function$;

CREATE OR REPLACE FUNCTION public.is_admin_from_auth()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('security.admin')
$function$;

CREATE OR REPLACE FUNCTION public.is_b2b_customer()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('customer.portal')
$function$;

CREATE OR REPLACE FUNCTION public.is_comptable()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('compat.accountant')
$function$;

CREATE OR REPLACE FUNCTION public.is_delivery_agent()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('deliveries.assigned')
$function$;

CREATE OR REPLACE FUNCTION public.is_sales_rep()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('orders.assigned')
$function$;

CREATE OR REPLACE FUNCTION public.is_system_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('security.admin')
$function$;

CREATE OR REPLACE FUNCTION public.is_warehouse_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT public.has_rbac_permission('compat.warehouse')
$function$;

CREATE OR REPLACE FUNCTION public.issue_order_invoice(p_order_id uuid, p_due_date timestamp with time zone, p_home_delivery boolean DEFAULT false, p_delivery_fee numeric DEFAULT 0)
 RETURNS invoices
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    order_row public.sales_orders%ROWTYPE;
    invoice_row public.invoices%ROWTYPE;
    fee numeric(12,2);
BEGIN
    IF NOT public.has_rbac_permission('invoices.issue_order') THEN
        RAISE EXCEPTION 'Invoice issuance denied' USING ERRCODE = '42501';
    END IF;
    IF p_due_date IS NULL OR p_home_delivery IS NULL OR p_delivery_fee IS NULL
        OR p_delivery_fee < 0 OR p_delivery_fee::text IN ('NaN','Infinity','-Infinity')
        OR (NOT p_home_delivery AND p_delivery_fee <> 0) THEN
        RAISE EXCEPTION 'Invalid invoice due date or delivery fee' USING ERRCODE = '22023';
    END IF;
    fee := round(p_delivery_fee,2);
    SELECT * INTO order_row FROM public.sales_orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND OR order_row.customer_id IS NULL OR order_row.order_status IS NULL
        OR order_row.order_status IN ('pending','cancelled') THEN
        RAISE EXCEPTION 'A confirmed order is required' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO invoice_row FROM public.invoices WHERE order_id = p_order_id;
    IF FOUND THEN
        IF invoice_row.home_delivery IS DISTINCT FROM p_home_delivery
            OR invoice_row.delivery_fee IS DISTINCT FROM fee
            OR invoice_row.due_date IS DISTINCT FROM p_due_date THEN
            RAISE EXCEPTION 'The order has already been invoiced with other terms' USING ERRCODE = '22023';
        END IF;
        RETURN invoice_row;
    END IF;
    IF order_row.currency IS NULL OR order_row.currency NOT IN ('CDF','USD')
        OR order_row.subtotal < coalesce(order_row.discount_amount,0) THEN
        RAISE EXCEPTION 'Invalid order amount or currency' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.invoices(order_id, customer_id, invoice_date, due_date,
        subtotal, tax_amount, discount_amount, home_delivery, delivery_fee,
        total_amount, amount_paid, payment_status, notes, currency, exchange_rate)
    VALUES (order_row.id, order_row.customer_id, now(), p_due_date,
        order_row.subtotal, 0, coalesce(order_row.discount_amount,0), p_home_delivery, fee,
        order_row.subtotal - coalesce(order_row.discount_amount,0) + fee,
        0, 'pending', order_row.notes, order_row.currency, order_row.exchange_rate)
    RETURNING * INTO invoice_row;
    RETURN invoice_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_destination_purchase_receipts()
 RETURNS TABLE(purchase_number text, purchase_item_id uuid, product_name text, remaining_quantity integer, purchase_unit text, stock_unit text, base_units_per_purchase_unit integer, stock_purpose text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.has_rbac_permission('purchases.receive') THEN
        RAISE EXCEPTION 'Warehouse receipt queue denied' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT p.purchase_number,i.id,product.name,i.quantity-coalesce(i.received_quantity,0),
        i.purchase_unit,i.stock_unit,i.base_units_per_purchase_unit,p.stock_purpose
    FROM public.purchases p JOIN public.purchase_items i ON i.purchase_id=p.id
    JOIN public.products product ON product.id=i.product_id
    WHERE p.status IN ('pending','partial') AND i.quantity>coalesce(i.received_quantity,0)
    ORDER BY p.created_at,p.id,i.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_procurement_catalogue()
 RETURNS TABLE(id uuid, name text, supplier_id uuid)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.has_rbac_permission('purchases.manage') THEN
        RAISE EXCEPTION 'Procurement product choices denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.name::text, p.supplier_id
    FROM public.products AS p
    JOIN public.suppliers AS s ON s.id = p.supplier_id
    WHERE p.is_active AND s.is_active
    ORDER BY p.name, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_procurement_packaged_catalogue()
 RETURNS TABLE(id uuid, name text, supplier_id uuid, stock_unit text, inventory_packaging jsonb)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.has_rbac_permission('purchases.manage') THEN
        RAISE EXCEPTION 'Procurement product choices denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.name::text, p.supplier_id, p.unit_of_measure, p.inventory_packaging
    FROM public.products AS p
    JOIN public.suppliers AS s ON s.id = p.supplier_id
    WHERE p.is_active AND s.is_active
    ORDER BY p.name, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_procurement_product_choices()
 RETURNS TABLE(id uuid, name text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.has_rbac_permission('purchases.manage') THEN
    RAISE EXCEPTION 'Procurement product choices denied' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT p.id, p.name::text FROM public.products p
    WHERE p.is_active
    ORDER BY p.name, p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_warehouse_packaged_receipts()
 RETURNS TABLE(purchase_number text, purchase_item_id uuid, product_name text, remaining_quantity integer, purchase_unit text, stock_unit text, base_units_per_purchase_unit integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.has_rbac_permission('purchases.receive') THEN
    RAISE EXCEPTION 'Warehouse receipt queue denied' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT p.purchase_number::text, i.id, product.name::text,
         i.quantity - coalesce(i.received_quantity, 0),
         i.purchase_unit, i.stock_unit, i.base_units_per_purchase_unit
    FROM public.purchases p
    JOIN public.purchase_items i ON i.purchase_id = p.id
    JOIN public.products product ON product.id = i.product_id
    WHERE p.status IN ('pending', 'partial')
      AND i.quantity > coalesce(i.received_quantity, 0)
    ORDER BY p.created_at, p.id, i.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_warehouse_purchase_receipts()
 RETURNS TABLE(purchase_number text, purchase_item_id uuid, product_name text, remaining_quantity integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.has_rbac_permission('purchases.receive') THEN
    RAISE EXCEPTION 'Warehouse receipt queue denied' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT p.purchase_number::text, i.id, product.name::text,
         i.quantity - coalesce(i.received_quantity, 0)
    FROM public.purchases p
    JOIN public.purchase_items i ON i.purchase_id = p.id
    JOIN public.products product ON product.id = i.product_id
    WHERE p.status IN ('pending', 'partial')
      AND i.quantity > coalesce(i.received_quantity, 0)
    ORDER BY p.created_at, p.id, i.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.receive_purchase_item(p_purchase_item_id uuid, p_warehouse_id uuid, p_quantity integer, p_request_id uuid)
 RETURNS purchase_receipts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    item_row public.purchase_items%ROWTYPE;
    purchase_row public.purchases%ROWTYPE;
    receipt_row public.purchase_receipts%ROWTYPE;
    base_quantity integer;
    available integer;
    ledger_quantity bigint;
BEGIN
    IF NOT (public.has_rbac_permission('purchases.receive') OR public.has_rbac_permission('purchases.manage')) THEN
        RAISE EXCEPTION 'Receipt denied' USING ERRCODE = '42501';
    END IF;
    IF p_quantity IS NULL OR p_quantity < 1 OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Invalid receipt quantity or request' USING ERRCODE = '22023';
    END IF;
    SELECT p.* INTO purchase_row FROM public.purchases p
    JOIN public.purchase_items i ON i.purchase_id = p.id
    WHERE i.id = p_purchase_item_id FOR UPDATE OF p;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Purchase line not found' USING ERRCODE = 'P0002';
    END IF;
    SELECT * INTO receipt_row FROM public.purchase_receipts WHERE id = p_request_id;
    IF FOUND THEN
        IF receipt_row.purchase_item_id IS DISTINCT FROM p_purchase_item_id
            OR receipt_row.warehouse_id IS DISTINCT FROM p_warehouse_id
            OR receipt_row.quantity IS DISTINCT FROM p_quantity
            OR receipt_row.received_by IS DISTINCT FROM auth.uid() THEN
            RAISE EXCEPTION 'Receipt request already used with other details' USING ERRCODE = '22023';
        END IF;
        RETURN receipt_row;
    END IF;
    SELECT * INTO STRICT item_row FROM public.purchase_items WHERE id = p_purchase_item_id FOR UPDATE;
    IF purchase_row.status NOT IN ('pending','partial') OR purchase_row.status IS NULL
       OR p_quantity > item_row.quantity - coalesce(item_row.received_quantity,0)
       OR NOT EXISTS (SELECT 1 FROM public.warehouse_locations WHERE id = p_warehouse_id AND is_active) THEN
        RAISE EXCEPTION 'Receipt exceeds ordered quantity or warehouse is unavailable' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.inventory_stock(product_id,warehouse_id,quantity)
    VALUES (item_row.product_id,p_warehouse_id,0)
    ON CONFLICT (product_id,warehouse_id) DO NOTHING;
    SELECT quantity INTO available FROM public.inventory_stock
    WHERE product_id = item_row.product_id AND warehouse_id = p_warehouse_id FOR UPDATE;
    SELECT coalesce(sum(CASE movement_type
        WHEN 'out' THEN -quantity::bigint
        WHEN 'in' THEN quantity::bigint
        WHEN 'return' THEN quantity::bigint
        WHEN 'adjustment' THEN quantity::bigint
        ELSE 0 END), 0) INTO ledger_quantity
    FROM public.stock_movements
    WHERE product_id = item_row.product_id AND warehouse_id = p_warehouse_id;
    IF available IS DISTINCT FROM ledger_quantity THEN
        RAISE EXCEPTION 'Reconcile the warehouse stock before receiving' USING ERRCODE = 'P4202';
    END IF;
    base_quantity := public.purchase_base_quantity(p_quantity, coalesce(item_row.base_units_per_purchase_unit, 1));
    IF available::bigint + base_quantity > 2147483647 THEN
        RAISE EXCEPTION 'Converted stock quantity is too large' USING ERRCODE = 'P4204';
    END IF;
    INSERT INTO public.purchase_receipts(id,purchase_item_id,warehouse_id,quantity,received_by,stock_quantity)
    VALUES (p_request_id,p_purchase_item_id,p_warehouse_id,p_quantity,auth.uid(),base_quantity)
    RETURNING * INTO receipt_row;
    INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,
        reference_id,reference_type,created_by)
    VALUES (item_row.product_id,p_warehouse_id,'in',base_quantity,p_request_id,'purchase_receipt',auth.uid());
    UPDATE public.purchase_items SET received_quantity = coalesce(received_quantity,0)+p_quantity
    WHERE id = p_purchase_item_id;
    UPDATE public.purchases SET status = CASE WHEN EXISTS (
        SELECT 1 FROM public.purchase_items i
        WHERE i.purchase_id = purchase_row.id AND coalesce(i.received_quantity,0) < i.quantity
    ) THEN 'partial' ELSE 'received' END, received_by = auth.uid()
    WHERE id = purchase_row.id;
    INSERT INTO public.audit_logs(table_name,record_id,action_type,new_values,user_id)
    VALUES ('purchase_receipts',receipt_row.id,'insert',to_jsonb(receipt_row),auth.uid());
    RETURN receipt_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_my_feature_usage(p_user_id uuid, p_feature_name text, p_module_name text, p_action_type text, p_time_seconds integer DEFAULT NULL::integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_user_id IS DISTINCT FROM auth.uid()
       OR cardinality(public.get_my_permissions()) = 0 THEN
        RAISE EXCEPTION 'Active owner access required' USING ERRCODE = '42501';
    END IF;
    IF coalesce(length(btrim(p_feature_name)), 0) NOT BETWEEN 1 AND 120
       OR coalesce(length(btrim(p_module_name)), 0) NOT BETWEEN 1 AND 120
       OR coalesce(length(btrim(p_action_type)), 0) NOT BETWEEN 1 AND 120
       OR p_time_seconds < 0 THEN
        RAISE EXCEPTION 'Invalid usage event' USING ERRCODE = '22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(
        jsonb_build_array(p_user_id, p_feature_name, p_module_name, p_action_type)::text, 73));
    PERFORM public.update_feature_usage_stats(p_user_id, p_feature_name, p_module_name, p_action_type, p_time_seconds);
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_physical_stock_count(p_product_id uuid, p_warehouse_id uuid, p_expected_quantity integer, p_counted_quantity integer, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_stock public.inventory_stock%ROWTYPE;
  v_reference uuid := gen_random_uuid();
BEGIN
  IF NOT public.has_rbac_permission('stock.manage') THEN
    RAISE EXCEPTION 'Physical stock count denied' USING ERRCODE = '42501';
  END IF;
  IF p_expected_quantity IS NULL OR p_counted_quantity IS NULL OR p_counted_quantity < 0
    OR nullif(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Nonnegative count and reason required' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT FROM public.products WHERE id = p_product_id AND is_active)
    OR NOT EXISTS (SELECT FROM public.warehouse_locations WHERE id = p_warehouse_id AND is_active) THEN
    RAISE EXCEPTION 'Product or warehouse unavailable' USING ERRCODE = '23503';
  END IF;
  SELECT * INTO v_stock FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id = p_warehouse_id FOR UPDATE;
  IF NOT FOUND OR v_stock.quantity IS DISTINCT FROM p_expected_quantity THEN
    RAISE EXCEPTION 'Stock changed; reload before recording the count' USING ERRCODE = '40001';
  END IF;
  IF p_counted_quantity <> p_expected_quantity THEN
    PERFORM public.adjust_stock(p_product_id, p_warehouse_id,
      p_counted_quantity - p_expected_quantity, p_reason, v_reference, 'physical_count');
  END IF;
  INSERT INTO public.audit_logs(table_name, record_id, action_type, new_values, user_id)
    VALUES ('inventory_stock', v_stock.id, 'update', jsonb_build_object(
      'physical_count_id', v_reference, 'expected_quantity', p_expected_quantity,
      'counted_quantity', p_counted_quantity, 'reason', btrim(p_reason)), auth.uid());
  RETURN v_reference;
END;
$function$;

CREATE OR REPLACE FUNCTION public.register_supplier_bill(p_purchase_id uuid, p_bill_number text, p_due_date date, p_amount numeric)
 RETURNS supplier_bills
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    purchase_row public.purchases%ROWTYPE;
    bill_row public.supplier_bills%ROWTYPE;
    billed numeric;
BEGIN
    IF NOT public.has_rbac_permission('purchases.bill') THEN
        RAISE EXCEPTION 'Supplier bill denied' USING ERRCODE = '42501';
    END IF;
    IF p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount <= 0
        OR round(p_amount,2) <> p_amount OR p_due_date IS NULL
        OR coalesce(length(btrim(p_bill_number)),0) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Invalid supplier bill' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO purchase_row FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
    IF NOT FOUND OR purchase_row.status = 'cancelled' OR purchase_row.supplier_id IS NULL THEN
        RAISE EXCEPTION 'Valid purchase required' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO bill_row FROM public.supplier_bills
    WHERE supplier_id = purchase_row.supplier_id AND bill_number = btrim(p_bill_number);
    IF FOUND THEN
        IF bill_row.purchase_id IS DISTINCT FROM p_purchase_id OR bill_row.amount IS DISTINCT FROM p_amount
            OR bill_row.due_date IS DISTINCT FROM p_due_date THEN
            RAISE EXCEPTION 'Supplier bill number already used with different details' USING ERRCODE = '22023';
        END IF;
        RETURN bill_row;
    END IF;
    SELECT coalesce(sum(amount),0) INTO billed FROM public.supplier_bills WHERE purchase_id = p_purchase_id;
    IF billed + p_amount > purchase_row.total_amount THEN
        RAISE EXCEPTION 'Supplier bills exceed purchase amount' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.supplier_bills(purchase_id,supplier_id,bill_number,due_date,currency,amount,entered_by)
    VALUES (p_purchase_id,purchase_row.supplier_id,btrim(p_bill_number),p_due_date,purchase_row.currency,p_amount,auth.uid())
    RETURNING * INTO bill_row;
    RETURN bill_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.register_supplier_bill_with_tax_details(p_purchase_id uuid, p_bill_number text, p_due_date date, p_amount numeric, p_invoice_date date, p_merchandise_net numeric, p_delivery_net numeric)
 RETURNS supplier_bills
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    po public.purchases%ROWTYPE;
    bill public.supplier_bills%ROWTYPE;
    billed_net numeric;
BEGIN
    IF NOT public.has_rbac_permission('purchases.bill') THEN
        RAISE EXCEPTION 'Supplier bill denied' USING ERRCODE = '42501';
    END IF;
    IF p_amount IS NULL OR p_merchandise_net IS NULL OR p_delivery_net IS NULL
       OR p_amount::text IN ('NaN','Infinity','-Infinity')
       OR p_merchandise_net::text IN ('NaN','Infinity','-Infinity')
       OR p_delivery_net::text IN ('NaN','Infinity','-Infinity')
       OR p_amount <= 0 OR p_merchandise_net < 0 OR p_delivery_net < 0
       OR p_merchandise_net + p_delivery_net > p_amount
       OR p_amount <> round(p_amount,2) OR p_merchandise_net <> round(p_merchandise_net,2)
       OR p_delivery_net <> round(p_delivery_net,2)
       OR p_invoice_date IS NULL OR p_invoice_date > (now() AT TIME ZONE 'Africa/Kinshasa')::date
       OR p_due_date IS NULL OR p_due_date < p_invoice_date
       OR coalesce(char_length(btrim(p_bill_number)),0) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Invalid supplier bill breakdown' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO po FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
    IF NOT FOUND OR po.status = 'cancelled' OR po.supplier_id IS NULL THEN
        RAISE EXCEPTION 'Valid purchase required' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO bill FROM public.supplier_bills
    WHERE supplier_id = po.supplier_id AND bill_number = btrim(p_bill_number) FOR UPDATE;
    IF FOUND THEN
        IF bill.purchase_id IS DISTINCT FROM p_purchase_id OR bill.amount IS DISTINCT FROM p_amount
            OR bill.due_date IS DISTINCT FROM p_due_date THEN
            RAISE EXCEPTION 'Supplier bill number already used with different details' USING ERRCODE = '22023';
        END IF;
        IF bill.invoice_date IS NOT NULL THEN
            IF bill.invoice_date IS DISTINCT FROM p_invoice_date
                OR bill.merchandise_net IS DISTINCT FROM p_merchandise_net
                OR bill.delivery_net IS DISTINCT FROM p_delivery_net THEN
                RAISE EXCEPTION 'Supplier bill breakdown is already recorded' USING ERRCODE = '22023';
            END IF;
            RETURN bill;
        END IF;
    END IF;
    SELECT coalesce(sum(coalesce(merchandise_net, amount)), 0) INTO billed_net
    FROM public.supplier_bills
    WHERE purchase_id = po.id AND id IS DISTINCT FROM bill.id;
    IF billed_net + p_merchandise_net > po.total_amount THEN
        RAISE EXCEPTION 'Invoiced merchandise exceeds the purchase amount' USING ERRCODE = '22023';
    END IF;
    IF bill.id IS NOT NULL THEN
        UPDATE public.supplier_bills
        SET invoice_date = p_invoice_date, merchandise_net = p_merchandise_net, delivery_net = p_delivery_net
        WHERE id = bill.id RETURNING * INTO bill;
    ELSE
        INSERT INTO public.supplier_bills(purchase_id,supplier_id,bill_number,due_date,currency,
            amount,entered_by,invoice_date,merchandise_net,delivery_net)
        VALUES (po.id,po.supplier_id,btrim(p_bill_number),p_due_date,po.currency,
            p_amount,auth.uid(),p_invoice_date,p_merchandise_net,p_delivery_net)
        RETURNING * INTO bill;
    END IF;
    RETURN bill;
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_invoice_draft(p_draft_id uuid, p_customer_id uuid, p_currency text, p_payload jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    draft_id uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.customers c WHERE c.id = p_customer_id AND c.is_active
          AND (public.has_rbac_permission('invoices.issue_order') OR (public.has_rbac_permission('orders.assigned') AND c.commercial_id = auth.uid()))
    ) THEN
        RAISE EXCEPTION 'Invoice draft denied' USING ERRCODE = '42501';
    END IF;
    IF p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
        OR jsonb_typeof(p_payload) IS DISTINCT FROM 'object'
        OR jsonb_typeof(p_payload->'items') IS DISTINCT FROM 'array'
        OR octet_length(p_payload::text) > 262144 THEN
        RAISE EXCEPTION 'Invalid invoice draft' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_payload->'items') NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Invalid draft item count' USING ERRCODE = '22023';
    END IF;
    IF (p_payload ? 'home_delivery' AND jsonb_typeof(p_payload->'home_delivery') <> 'boolean')
        OR (p_payload ? 'delivery_fee' AND jsonb_typeof(p_payload->'delivery_fee') <> 'number') THEN
        RAISE EXCEPTION 'Invalid draft delivery fields' USING ERRCODE = '22023';
    END IF;
    IF coalesce((p_payload->>'delivery_fee')::numeric,0) NOT BETWEEN 0 AND 9999999999.99
        OR (NOT coalesce((p_payload->>'home_delivery')::boolean,false)
            AND coalesce((p_payload->>'delivery_fee')::numeric,0) <> 0) THEN
        RAISE EXCEPTION 'Invalid draft delivery fee' USING ERRCODE = '22023';
    END IF;
    IF p_draft_id IS NULL THEN
        INSERT INTO public.invoice_drafts(customer_id, created_by, currency, payload)
        VALUES (p_customer_id, auth.uid(), p_currency, p_payload) RETURNING id INTO draft_id;
    ELSE
        UPDATE public.invoice_drafts d
        SET customer_id = p_customer_id, currency = p_currency, payload = p_payload, updated_at = now()
        WHERE d.id = p_draft_id AND (public.has_rbac_permission('invoices.issue_order') OR
            (public.has_rbac_permission('orders.assigned') AND d.created_by = auth.uid() AND EXISTS (
                SELECT 1 FROM public.customers c WHERE c.id = d.customer_id AND c.commercial_id = auth.uid()
            )))
        RETURNING id INTO draft_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invoice draft unavailable' USING ERRCODE = '42501';
        END IF;
    END IF;
    RETURN draft_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_restaurant_recipe(p_dish_id uuid, p_name text, p_price numeric, p_currency text, p_ingredients jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE dish uuid := p_dish_id; recipe uuid; next_version integer; inserted integer;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage') THEN
        RAISE EXCEPTION 'Recipe management denied' USING ERRCODE='42501';
    END IF;
    IF coalesce(char_length(btrim(p_name)),0) NOT BETWEEN 1 AND 120
       OR p_price IS NULL OR p_price::text IN ('NaN','Infinity','-Infinity')
       OR p_price<=0 OR p_price>=1e10 OR p_price<>round(p_price,2)
       OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
       OR jsonb_typeof(p_ingredients) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Invalid recipe' USING ERRCODE='22023';
    END IF;
    IF jsonb_array_length(p_ingredients) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'At least one ingredient required' USING ERRCODE='22023';
    END IF;
    IF dish IS NULL THEN
        INSERT INTO public.restaurant_dishes(name) VALUES (btrim(p_name)) RETURNING id INTO dish;
    ELSE
        UPDATE public.restaurant_dishes SET name=btrim(p_name) WHERE id=dish;
        IF NOT FOUND THEN RAISE EXCEPTION 'Dish not found' USING ERRCODE='P0002'; END IF;
    END IF;
    SELECT coalesce(max(version),0)+1 INTO next_version FROM public.restaurant_recipes WHERE dish_id=dish;
    INSERT INTO public.restaurant_recipes(dish_id,version,dish_name,price,currency,created_by)
    VALUES (dish,next_version,btrim(p_name),p_price,p_currency,auth.uid()) RETURNING id INTO recipe;
    INSERT INTO public.restaurant_recipe_lines(recipe_id,product_id,quantity,stock_unit)
    SELECT recipe,p.id,i.quantity,p.unit_of_measure
    FROM jsonb_to_recordset(p_ingredients) i(product_id uuid,quantity numeric,stock_unit text)
    JOIN public.products p ON p.id=i.product_id AND p.is_active AND p.unit_of_measure=i.stock_unit
    WHERE i.quantity > 0 AND i.quantity <= 2147483647
      AND i.quantity = round(i.quantity,6) AND coalesce(p.inventory_packaging->>'base_unit',p.unit_of_measure)=p.unit_of_measure;
    GET DIAGNOSTICS inserted=ROW_COUNT;
    IF inserted<>jsonb_array_length(p_ingredients) THEN
        RAISE EXCEPTION 'Invalid ingredient or stock unit' USING ERRCODE='22023';
    END IF;
    RETURN dish;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_customer_product_price(p_customer_id uuid, p_product_id uuid, p_unit_price numeric, p_currency text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.has_rbac_permission('orders.discount') THEN
        RAISE EXCEPTION 'Only administrators can set customer prices' USING ERRCODE = '42501';
    END IF;
    IF p_unit_price IS NULL THEN
        DELETE FROM public.customer_product_prices
        WHERE customer_id = p_customer_id AND product_id = p_product_id;
    ELSE
        IF p_unit_price < 0 OR p_unit_price::text IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Invalid customer price' USING ERRCODE = '22023';
        END IF;
        INSERT INTO public.customer_product_prices
            (customer_id, product_id, unit_price, currency, updated_by)
        VALUES (p_customer_id, p_product_id, p_unit_price, p_currency, auth.uid())
        ON CONFLICT (customer_id, product_id) DO UPDATE SET
            unit_price = EXCLUDED.unit_price, currency = EXCLUDED.currency,
            updated_by = EXCLUDED.updated_by, updated_at = now();
    END IF;
    INSERT INTO public.audit_logs(table_name, record_id, action_type, new_values, user_id)
    VALUES ('customer_product_prices', p_customer_id, 'update',
        jsonb_build_object('product_id', p_product_id, 'unit_price', p_unit_price,
            'currency', p_currency), auth.uid());
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_stock(p_product_id uuid, p_source_id uuid, p_destination_id uuid, p_quantity integer, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_reference uuid := gen_random_uuid();
BEGIN
  IF NOT public.has_rbac_permission('stock.manage') THEN
    RAISE EXCEPTION 'Stock transfer denied' USING ERRCODE = '42501';
  END IF;
  IF p_source_id IS NULL OR p_destination_id IS NULL OR p_source_id = p_destination_id
    OR p_quantity IS NULL OR p_quantity <= 0 OR nullif(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Distinct warehouses, positive quantity and reason required'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT FROM public.products WHERE id = p_product_id AND is_active)
    OR (SELECT count(*) FROM public.warehouse_locations
        WHERE id IN (p_source_id, p_destination_id) AND is_active) <> 2 THEN
    RAISE EXCEPTION 'Product or warehouse unavailable' USING ERRCODE = '23503';
  END IF;
  INSERT INTO public.inventory_stock(product_id, warehouse_id, quantity)
    SELECT p_product_id, id, 0 FROM public.warehouse_locations
    WHERE id IN (p_source_id, p_destination_id) ORDER BY id
    ON CONFLICT (product_id, warehouse_id) DO NOTHING;
  PERFORM 1 FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id IN (p_source_id, p_destination_id)
    ORDER BY warehouse_id FOR UPDATE;

  PERFORM public.adjust_stock(p_product_id, p_source_id, -p_quantity, p_reason,
    v_reference, 'warehouse_transfer');
  PERFORM public.adjust_stock(p_product_id, p_destination_id, p_quantity, p_reason,
    v_reference, 'warehouse_transfer');
  RETURN v_reference;
END;
$function$;

CREATE OR REPLACE FUNCTION public.transition_order_status(p_order_id uuid, p_new_status order_status, p_reason text DEFAULT NULL::text)
 RETURNS sales_orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    order_row public.sales_orders%ROWTYPE;
BEGIN
    SELECT * INTO order_row FROM public.sales_orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND OR p_new_status IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.customers c
        WHERE c.id = order_row.customer_id AND
          (public.has_rbac_permission('orders.fulfill')
           OR (public.has_rbac_permission('orders.assigned') AND c.commercial_id = auth.uid())
           OR (public.has_rbac_permission('customer.portal') AND c.user_id = auth.uid()
               AND order_row.order_status = 'pending' AND p_new_status = 'cancelled'))
    ) THEN
        RAISE EXCEPTION 'Order transition denied' USING ERRCODE = '42501';
    END IF;
    UPDATE public.sales_orders SET order_status = p_new_status,
        notes = concat_ws(E'\n', nullif(notes, ''), nullif(btrim(p_reason), ''))
    WHERE id = p_order_id RETURNING * INTO order_row;
    RETURN order_row;
END;
$function$;

COMMIT;
