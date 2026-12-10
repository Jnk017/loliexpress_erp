BEGIN;
SET LOCAL lock_timeout='5s';

INSERT INTO public.permissions(code) VALUES
  ('purchases.cost.read'), ('customers.accounting'), ('customers.full'), ('orders.discount');
INSERT INTO public.role_permissions(role_code,permission_code) VALUES
  ('admin','purchases.cost.read'), ('manager','purchases.cost.read'),
  ('acheteur','purchases.cost.read'), ('comptable','purchases.cost.read'),
  ('admin','customers.accounting'), ('manager','customers.accounting'),
  ('comptable','customers.accounting'),
  ('admin','customers.full'), ('manager','customers.full'),
  ('admin','orders.discount'), ('manager','orders.discount');

-- Restrictive policies constrain all other permissive policies on these
-- cost-bearing tables, including older policies still used for writes.
CREATE POLICY purchase_items_cost_boundary ON public.purchase_items
AS RESTRICTIVE FOR SELECT TO authenticated
USING ((SELECT public.has_rbac_permission('purchases.cost.read')));
CREATE POLICY purchases_cost_boundary ON public.purchases
AS RESTRICTIVE FOR SELECT TO authenticated
USING ((SELECT public.has_rbac_permission('purchases.cost.read')));
ALTER POLICY purchase_items_procurement_read ON public.purchase_items
USING ((SELECT public.has_rbac_permission('purchases.cost.read')));
ALTER POLICY purchases_procurement_read ON public.purchases
USING ((SELECT public.has_rbac_permission('purchases.cost.read')));

ALTER POLICY admin_full_access_customers ON public.customers
USING ((SELECT public.has_rbac_permission('customers.full')))
WITH CHECK ((SELECT public.has_rbac_permission('customers.full')));

ALTER POLICY commercial_access_assigned_customers ON public.customers
USING ((SELECT public.has_rbac_permission('customers.assigned'))
       AND commercial_id=(SELECT auth.uid()));
ALTER POLICY commercial_update_assigned_customers ON public.customers
USING ((SELECT public.has_rbac_permission('customers.assigned'))
       AND commercial_id=(SELECT auth.uid()))
WITH CHECK ((SELECT public.has_rbac_permission('customers.assigned'))
            AND commercial_id=(SELECT auth.uid()));
ALTER POLICY commercial_insert_customers ON public.customers
WITH CHECK ((SELECT public.has_rbac_permission('customers.assigned'))
            AND commercial_id=(SELECT auth.uid()));
ALTER POLICY client_view_own_customer_record ON public.customers
USING ((SELECT public.has_rbac_permission('customer.portal')) AND user_id=(SELECT auth.uid()));
ALTER POLICY accountant_read_active_invoice_customers ON public.customers
USING ((SELECT public.has_rbac_permission('customers.accounting')) AND is_active);
CREATE POLICY cashier_read_active_customers ON public.customers FOR SELECT TO authenticated
USING ((SELECT public.has_rbac_permission('sales.pos')) AND is_active);

ALTER POLICY commercial_view_assigned_customer_orders ON public.sales_orders
USING ((SELECT public.has_rbac_permission('orders.assigned')) AND EXISTS (
  SELECT 1 FROM public.customers c WHERE c.id=sales_orders.customer_id
  AND c.commercial_id=(SELECT auth.uid())
));
CREATE POLICY cashier_read_own_pos_orders ON public.sales_orders FOR SELECT TO authenticated
USING ((SELECT public.has_rbac_permission('sales.pos')) AND sales_rep_id=(SELECT auth.uid()));

ALTER POLICY commercial_access_assigned_order_items ON public.order_items
USING ((SELECT public.has_rbac_permission('orders.assigned')) AND EXISTS (
  SELECT 1 FROM public.sales_orders so JOIN public.customers c ON c.id=so.customer_id
  WHERE so.id=order_items.order_id AND c.commercial_id=(SELECT auth.uid())
))
WITH CHECK ((SELECT public.has_rbac_permission('orders.assigned')) AND EXISTS (
  SELECT 1 FROM public.sales_orders so JOIN public.customers c ON c.id=so.customer_id
  WHERE so.id=order_items.order_id AND c.commercial_id=(SELECT auth.uid())
));
CREATE POLICY cashier_read_own_pos_order_items ON public.order_items FOR SELECT TO authenticated
USING ((SELECT public.has_rbac_permission('sales.pos')) AND EXISTS (
  SELECT 1 FROM public.sales_orders so
  WHERE so.id=order_items.order_id AND so.sales_rep_id=(SELECT auth.uid())
));

CREATE POLICY cashier_read_pos_catalog ON public.products FOR SELECT TO authenticated
USING ((SELECT public.has_rbac_permission('sales.pos')) AND is_active);

CREATE FUNCTION public.can_order_for_customer(p_customer_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.customers c
    WHERE c.id=p_customer_id AND c.is_active AND (
      public.has_rbac_permission('sales.pos')
      OR (public.has_rbac_permission('orders.assigned') AND c.commercial_id=auth.uid())
      OR (public.has_rbac_permission('customer.portal') AND c.user_id=auth.uid())
    )
  )
$$;
REVOKE ALL ON FUNCTION public.can_order_for_customer(uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.order_unit_price(
    p_customer_id uuid, p_product_id uuid, p_currency text
)
RETURNS numeric
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    price numeric;
    price_currency text;
    usd_cdf_rate numeric;
BEGIN
    IF NOT public.can_order_for_customer(p_customer_id) THEN
        RAISE EXCEPTION 'Customer unavailable for this actor' USING ERRCODE = '42501';
    END IF;
    SELECT coalesce(cp.unit_price, p.unit_price), coalesce(cp.currency, p.currency)
    INTO price, price_currency
    FROM public.products p
    LEFT JOIN public.customer_product_prices cp
      ON cp.product_id = p.id AND cp.customer_id = p_customer_id
    WHERE p.id = p_product_id AND p.is_active;
    IF NOT FOUND OR price IS NULL OR price < 0 OR price::text = 'NaN'
        OR price_currency IS NULL OR price_currency NOT IN ('CDF', 'USD')
        OR p_currency IS NULL OR p_currency NOT IN ('CDF', 'USD') THEN
        RAISE EXCEPTION 'Product price unavailable' USING ERRCODE = '22023';
    END IF;
    IF price_currency = p_currency THEN
        RETURN price;
    END IF;
    SELECT rate INTO usd_cdf_rate FROM public.exchange_rates
    WHERE currency_pair = 'USD/CDF' AND effective_at <= now()
      AND rate > 0 AND rate::text NOT IN ('NaN', 'Infinity', '-Infinity');
    IF usd_cdf_rate IS NULL THEN
        RAISE EXCEPTION 'No configured USD/CDF rate' USING ERRCODE = '22023';
    END IF;
    RETURN round(CASE WHEN p_currency = 'USD'
        THEN price / usd_cdf_rate ELSE price * usd_cdf_rate END, 2);
END;
$fn$;

CREATE OR REPLACE FUNCTION public.create_order_with_items(
    p_customer_id uuid, p_items jsonb, p_notes text DEFAULT NULL,
    p_currency text DEFAULT 'CDF', p_exchange_rate numeric DEFAULT NULL,
    p_payment_type text DEFAULT 'cash', p_discount numeric DEFAULT 0
)
RETURNS public.sales_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    actor uuid := auth.uid();
    order_row public.sales_orders%ROWTYPE;
    item jsonb;
    priced_items jsonb := '[]'::jsonb;
    product_id uuid;
    quantity integer;
    requested_quantity integer;
    requested_unit text;
    stock_unit text;
    sale_unit text;
    factor integer;
    packaging jsonb;
    unit_price numeric;
    subtotal numeric := 0;
    discount numeric := round(coalesce(p_discount, 0), 2);
    usd_cdf_rate numeric;
BEGIN
    IF discount < 0 OR discount::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Invalid discount' USING ERRCODE = '22023';
    END IF;
    IF NOT public.has_rbac_permission('orders.discount') AND coalesce(p_discount, 0) <> 0 THEN
        RAISE EXCEPTION 'Discount permission required' USING ERRCODE = '42501';
    END IF;
    IF NOT public.can_order_for_customer(p_customer_id) THEN
        RAISE EXCEPTION 'Customer unavailable for this actor' USING ERRCODE = '42501';
    END IF;
    IF p_currency IS NULL OR p_currency NOT IN ('CDF', 'USD')
        OR p_payment_type IS NULL OR p_payment_type NOT IN ('cash', 'credit') THEN
        RAISE EXCEPTION 'Invalid currency or payment type' USING ERRCODE = '22023';
    END IF;
    IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Expected an array of order items' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Expected 1 to 500 order items' USING ERRCODE = '22023';
    END IF;
    SELECT rate INTO usd_cdf_rate FROM public.exchange_rates
    WHERE currency_pair = 'USD/CDF' AND effective_at <= now()
      AND rate > 0 AND rate::text NOT IN ('NaN', 'Infinity', '-Infinity');
    IF p_currency = 'USD' AND
        (usd_cdf_rate IS NULL OR (p_exchange_rate IS NOT NULL AND
           (p_exchange_rate::text IN ('NaN', 'Infinity', '-Infinity')
           OR abs(p_exchange_rate - usd_cdf_rate) > greatest(0.0001, usd_cdf_rate * 0.001)))) THEN
        RAISE EXCEPTION 'Missing or stale USD/CDF rate' USING ERRCODE = '22023';
    END IF;
    FOR item IN SELECT value FROM jsonb_array_elements(p_items)
    LOOP
        product_id := (item->>'product_id')::uuid;
        requested_quantity := (item->>'quantity')::integer;
        IF requested_quantity IS NULL OR requested_quantity NOT BETWEEN 1 AND 100000 THEN
            RAISE EXCEPTION 'Invalid item quantity' USING ERRCODE = '22023';
        END IF;
        SELECT coalesce(p.unit_of_measure, 'pièce'), p.inventory_packaging
        INTO stock_unit, packaging
        FROM public.products p WHERE p.id = product_id AND p.is_active
        FOR SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Product unavailable' USING ERRCODE = '22023';
        END IF;
        IF item ? 'unit' AND (jsonb_typeof(item->'unit') IS DISTINCT FROM 'string'
            OR char_length(btrim(item->>'unit')) NOT BETWEEN 1 AND 48) THEN
            RAISE EXCEPTION 'Invalid sale unit' USING ERRCODE = '22023';
        END IF;
        requested_unit := coalesce(btrim(item->>'unit'), stock_unit);
        sale_unit := stock_unit;
        factor := 1;
        IF lower(requested_unit) <> lower(stock_unit) THEN
            IF packaging->>'base_unit' IS DISTINCT FROM stock_unit THEN
                RAISE EXCEPTION 'Product stock unit must be reconciled' USING ERRCODE = '22023';
            END IF;
            SELECT label, units::integer INTO sale_unit, factor
            FROM jsonb_each_text(packaging->'packages') AS packages(label, units)
            WHERE lower(label) = lower(requested_unit);
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Unknown sale unit' USING ERRCODE = '22023';
            END IF;
        END IF;
        IF item ? 'base_units_per_sale_unit'
            AND (item->>'base_units_per_sale_unit')::integer IS DISTINCT FROM factor THEN
            RAISE EXCEPTION 'Sale packaging has changed' USING ERRCODE = '22023';
        END IF;
        quantity := public.purchase_base_quantity(requested_quantity, factor);
        IF quantity > 100000 THEN
            RAISE EXCEPTION 'Converted quantity exceeds order limit' USING ERRCODE = '22023';
        END IF;
        unit_price := public.order_unit_price(p_customer_id, product_id, p_currency);
        IF item ? 'unit_price'
            AND (item->>'unit_price')::numeric IS DISTINCT FROM unit_price THEN
            RAISE EXCEPTION 'Quoted price has changed' USING ERRCODE = '22023';
        END IF;
        subtotal := subtotal + round(unit_price * quantity, 2);
        priced_items := priced_items || jsonb_build_array(jsonb_build_object(
            'product_id', product_id, 'quantity', quantity, 'unit_price', unit_price,
            'sale_quantity', requested_quantity, 'sale_unit', sale_unit,
            'sale_stock_unit', stock_unit, 'base_units_per_sale_unit', factor));
    END LOOP;
    IF discount > subtotal THEN
        RAISE EXCEPTION 'Discount exceeds subtotal' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.sales_orders (
        order_number, customer_id, sales_rep_id, subtotal, tax_amount, discount_amount,
        total_amount, order_status, payment_status, notes, currency, exchange_rate, payment_type
    ) VALUES (
        public.generate_order_number(), p_customer_id,
        CASE WHEN public.has_rbac_permission('sales.pos')
            OR public.has_rbac_permission('orders.assigned') THEN actor END,
        subtotal, 0, discount, subtotal - discount, 'pending', 'pending', p_notes,
        p_currency, CASE WHEN p_currency = 'USD' THEN usd_cdf_rate ELSE 1 END, p_payment_type
    ) RETURNING * INTO order_row;
    INSERT INTO public.order_items(order_id, product_id, quantity, unit_price,
        discount_percent, line_total, sale_quantity, sale_unit, sale_stock_unit,
        base_units_per_sale_unit)
    SELECT order_row.id, line.product_id, line.quantity, line.unit_price, 0,
        round(line.quantity * line.unit_price, 2), line.sale_quantity, line.sale_unit,
        line.sale_stock_unit, line.base_units_per_sale_unit
    FROM jsonb_to_recordset(priced_items) AS line(product_id uuid, quantity integer,
        unit_price numeric, sale_quantity integer, sale_unit text, sale_stock_unit text,
        base_units_per_sale_unit integer);
    SELECT * INTO STRICT order_row FROM public.sales_orders WHERE id = order_row.id;
    RETURN order_row;
END;
$fn$;

COMMIT;
