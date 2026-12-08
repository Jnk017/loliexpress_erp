BEGIN;

-- Downstream delivery, valuation, returns and invoices continue using base units.
ALTER TABLE public.order_items
    ADD COLUMN sale_quantity integer,
    ADD COLUMN sale_unit text,
    ADD COLUMN sale_stock_unit text,
    ADD COLUMN base_units_per_sale_unit integer,
    ADD CONSTRAINT order_items_sale_packaging_check CHECK (
        (sale_quantity IS NULL AND sale_unit IS NULL AND sale_stock_unit IS NULL
            AND base_units_per_sale_unit IS NULL)
        OR (sale_quantity IS NOT NULL AND sale_quantity > 0
            AND sale_unit IS NOT NULL AND sale_stock_unit IS NOT NULL
            AND base_units_per_sale_unit IS NOT NULL AND base_units_per_sale_unit > 0
            AND quantity = sale_quantity::bigint * base_units_per_sale_unit)
    );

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
    actor_role text := public.current_user_role();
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
    IF actor_role IS NULL OR actor_role NOT IN ('admin', 'sales_rep', 'b2b_customer') THEN
        RAISE EXCEPTION 'Order creation denied' USING ERRCODE = '42501';
    END IF;
    IF discount < 0 OR discount::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Invalid discount' USING ERRCODE = '22023';
    END IF;
    IF actor_role <> 'admin' AND coalesce(p_discount, 0) <> 0 THEN
        RAISE EXCEPTION 'Only administrators can grant discounts' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.customers c
        WHERE c.id = p_customer_id AND c.is_active
          AND (actor_role = 'admin'
            OR (actor_role = 'sales_rep' AND c.commercial_id = actor)
            OR (actor_role = 'b2b_customer' AND c.user_id = actor))
    ) THEN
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
        CASE WHEN actor_role = 'b2b_customer' THEN NULL ELSE actor END,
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
