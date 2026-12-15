BEGIN;

CREATE TABLE public.customer_packaged_prices (
  customer_id uuid NOT NULL REFERENCES public.customers(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  sale_unit text NOT NULL CHECK (sale_unit <> '' AND sale_unit = lower(btrim(sale_unit))),
  currency text NOT NULL CHECK (currency IN ('CDF', 'USD')),
  price numeric(12,2) NOT NULL CHECK (price BETWEEN 0 AND 9999999999.99),
  PRIMARY KEY (customer_id, product_id, sale_unit, currency)
);
ALTER TABLE public.customer_packaged_prices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.customer_packaged_prices FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.require_customer_price_manager(p_customer_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('orders.discount') OR NOT EXISTS (
    SELECT 1 FROM public.customers c
    WHERE c.id = p_customer_id AND public.can_access_customer_site(c.id,c.warehouse_id)
  ) THEN
    RAISE EXCEPTION 'Accès aux tarifs client refusé' USING ERRCODE = '42501';
  END IF;
END;
$$;

CREATE FUNCTION public.audit_customer_price_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  before_row jsonb;
  after_row jsonb;
BEGIN
  IF TG_OP <> 'INSERT' THEN before_row := to_jsonb(OLD); END IF;
  IF TG_OP <> 'DELETE' THEN after_row := to_jsonb(NEW); END IF;
  IF before_row IS DISTINCT FROM after_row THEN
    INSERT INTO public.audit_logs(table_name,record_id,action_type,user_id,old_values,new_values)
    VALUES (TG_TABLE_NAME, (coalesce(after_row,before_row)->>'customer_id')::uuid,
            lower(TG_OP)::public.audit_action_type,auth.uid(),before_row,after_row);
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER audit_packaged_customer_price
AFTER INSERT OR UPDATE OR DELETE ON public.customer_packaged_prices
FOR EACH ROW EXECUTE FUNCTION public.audit_customer_price_change();
CREATE TRIGGER audit_legacy_customer_price
AFTER INSERT OR UPDATE OR DELETE ON public.customer_product_prices
FOR EACH ROW EXECUTE FUNCTION public.audit_customer_price_change();

CREATE FUNCTION public.set_customer_packaged_price(
  p_customer_id uuid, p_product_id uuid, p_unit text, p_currency text, p_price numeric
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  unit_key text := lower(btrim(p_unit));
BEGIN
  PERFORM public.require_customer_price_manager(p_customer_id);
  IF unit_key IS NULL OR char_length(unit_key) NOT BETWEEN 1 AND 48
     OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD') THEN
    RAISE EXCEPTION 'Conditionnement ou devise invalide' USING ERRCODE = '22023';
  END IF;
  IF p_price IS NULL THEN
    DELETE FROM public.customer_packaged_prices
    WHERE customer_id = p_customer_id AND product_id = p_product_id
      AND sale_unit = unit_key AND currency = p_currency;
    RETURN;
  END IF;
  IF NOT (p_price BETWEEN 0 AND 9999999999.99) OR p_price <> round(p_price,2)
     OR NOT EXISTS (
       SELECT 1 FROM public.products p WHERE p.id = p_product_id AND p.is_active AND (
         lower(coalesce(p.unit_of_measure,'pièce')) = unit_key OR (
           p.inventory_packaging->>'base_unit' = p.unit_of_measure AND EXISTS (
             SELECT 1 FROM jsonb_each_text(p.inventory_packaging->'packages') u
             WHERE lower(u.key) = unit_key AND u.value::integer > 1
           )
         )
       )
     ) THEN
    RAISE EXCEPTION 'Tarif ou conditionnement invalide' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.customer_packaged_prices(customer_id,product_id,sale_unit,currency,price)
  VALUES (p_customer_id,p_product_id,unit_key,p_currency,p_price)
  ON CONFLICT (customer_id,product_id,sale_unit,currency)
  DO UPDATE SET price = excluded.price
  WHERE customer_packaged_prices.price IS DISTINCT FROM excluded.price;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_customer_product_price(
  p_customer_id uuid, p_product_id uuid, p_unit_price numeric, p_currency text
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM public.require_customer_price_manager(p_customer_id);
  IF p_unit_price IS NULL THEN
    DELETE FROM public.customer_product_prices WHERE customer_id=p_customer_id AND product_id=p_product_id;
    RETURN;
  END IF;
  IF NOT (p_unit_price BETWEEN 0 AND 99999999.99) OR p_unit_price <> round(p_unit_price,2)
     OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD') THEN
    RAISE EXCEPTION 'Tarif client invalide' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.customer_product_prices(customer_id,product_id,unit_price,currency,updated_by)
  VALUES (p_customer_id,p_product_id,p_unit_price,p_currency,auth.uid())
  ON CONFLICT (customer_id,product_id) DO UPDATE
  SET unit_price=excluded.unit_price,currency=excluded.currency,updated_by=auth.uid(),updated_at=now()
  WHERE (customer_product_prices.unit_price,customer_product_prices.currency)
    IS DISTINCT FROM (excluded.unit_price,excluded.currency);
END;
$$;

CREATE FUNCTION public.list_customer_packaged_prices(p_customer_id uuid)
RETURNS TABLE(product_id uuid, product_name text, sale_unit text, currency text,
              price numeric, catalog_price numeric, catalog_currency text, legacy boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM public.require_customer_price_manager(p_customer_id);
  RETURN QUERY
  SELECT tariff.product_id,p.name::text,tariff.sale_unit,tariff.currency,tariff.price,
         p.unit_price * CASE WHEN tariff.sale_unit = lower(coalesce(p.unit_of_measure,'pièce')) THEN 1
                             ELSE pack.factor END,p.currency::text,false
  FROM public.customer_packaged_prices tariff
  JOIN public.products p ON p.id=tariff.product_id
  LEFT JOIN LATERAL (
    SELECT u.value::integer AS factor FROM jsonb_each_text(p.inventory_packaging->'packages') u
    WHERE lower(u.key)=tariff.sale_unit AND p.inventory_packaging->>'base_unit'=p.unit_of_measure
    LIMIT 1
  ) pack ON true
  WHERE tariff.customer_id=p_customer_id
  UNION ALL
  SELECT tariff.product_id,p.name::text,coalesce(p.unit_of_measure,'pièce')::text,
         tariff.currency,tariff.unit_price,p.unit_price,p.currency::text,true
  FROM public.customer_product_prices tariff JOIN public.products p ON p.id=tariff.product_id
  WHERE tariff.customer_id=p_customer_id
  ORDER BY 2,3,4;
END;
$$;

-- This internal resolver is called only after its caller has checked customer access.
CREATE FUNCTION public.resolve_customer_sale_price(
  p_customer_id uuid, p_product_id uuid, p_unit text, p_factor integer,
  p_currency text, p_rate numeric
) RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  amount numeric;
  source_currency text;
BEGIN
  SELECT
    coalesce(pack.price, coalesce(legacy.unit_price,p.unit_price) * p_factor),
    coalesce(pack.currency,legacy.currency,p.currency)
  INTO amount,source_currency
  FROM public.products p
  LEFT JOIN LATERAL (
    SELECT t.price,t.currency FROM public.customer_packaged_prices t
    WHERE t.customer_id=p_customer_id AND t.product_id=p.id
      AND t.sale_unit=lower(btrim(p_unit))
    ORDER BY (t.currency=p_currency) DESC
    LIMIT 1
  ) pack ON true
  LEFT JOIN public.customer_product_prices legacy
    ON legacy.customer_id=p_customer_id AND legacy.product_id=p.id
  WHERE p.id=p_product_id AND p.is_active;
  IF amount IS NULL OR amount < 0 OR amount::text IN ('NaN','Infinity','-Infinity')
     OR source_currency IS NULL OR source_currency NOT IN ('CDF','USD') OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD') THEN
    RAISE EXCEPTION 'Tarif produit indisponible' USING ERRCODE='22023';
  END IF;
  IF source_currency = p_currency THEN RETURN amount; END IF;
  IF p_rate IS NULL OR p_rate <= 0 OR p_rate::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Taux USD/CDF indisponible' USING ERRCODE='22023';
  END IF;
  RETURN CASE WHEN p_currency='USD' THEN amount/p_rate ELSE amount*p_rate END;
END;
$$;

CREATE FUNCTION public.quote_order_sale_price(
  p_customer_id uuid, p_product_id uuid, p_unit text, p_currency text
) RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  product public.products;
  factor integer;
  rate numeric;
BEGIN
  IF NOT public.can_order_for_customer(p_customer_id) THEN
    RAISE EXCEPTION 'Accès au client refusé' USING ERRCODE='42501';
  END IF;
  SELECT * INTO product FROM public.products p WHERE p.id=p_product_id AND p.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Produit indisponible' USING ERRCODE='22023'; END IF;
  IF lower(btrim(p_unit)) = lower(coalesce(product.unit_of_measure,'pièce')) THEN
    factor := 1;
  ELSIF product.inventory_packaging->>'base_unit'=product.unit_of_measure THEN
    SELECT u.value::integer INTO factor FROM jsonb_each_text(product.inventory_packaging->'packages') u
    WHERE lower(u.key)=lower(btrim(p_unit));
  END IF;
  IF factor IS NULL OR factor < 1 THEN
    RAISE EXCEPTION 'Conditionnement invalide' USING ERRCODE='22023';
  END IF;
  SELECT e.rate INTO rate FROM public.exchange_rates e WHERE e.currency_pair='USD/CDF'
    AND e.effective_at <= now() AND e.rate > 0 AND e.rate::text NOT IN ('NaN','Infinity','-Infinity')
    ORDER BY e.effective_at DESC LIMIT 1;
  RETURN public.resolve_customer_sale_price(p_customer_id,p_product_id,p_unit,factor,p_currency,rate);
END;
$$;

CREATE OR REPLACE FUNCTION public.order_unit_price(p_customer_id uuid,p_product_id uuid,p_currency text)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT public.quote_order_sale_price(p_customer_id,p_product_id,
    (SELECT coalesce(p.unit_of_measure,'pièce') FROM public.products p WHERE p.id=p_product_id),p_currency)
$$;

ALTER TABLE public.order_items ADD COLUMN sale_unit_price numeric;

CREATE OR REPLACE FUNCTION public.set_order_item_line_total()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  NEW.line_total := coalesce(NEW.sale_quantity * NEW.sale_unit_price,NEW.quantity * NEW.unit_price,0)
    * (1 - coalesce(NEW.discount_percent,0)/100);
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.audit_customer_price_change(), public.require_customer_price_manager(uuid),
 public.resolve_customer_sale_price(uuid,uuid,text,integer,text,numeric),
 public.list_customer_packaged_prices(uuid),
 public.set_customer_packaged_price(uuid,uuid,text,text,numeric),
 public.quote_order_sale_price(uuid,uuid,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.list_customer_packaged_prices(uuid),
 public.set_customer_packaged_price(uuid,uuid,text,text,numeric),
 public.quote_order_sale_price(uuid,uuid,text,text) TO authenticated;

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
    package_price numeric;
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
      AND rate > 0 AND rate::text NOT IN ('NaN', 'Infinity', '-Infinity')
    ORDER BY effective_at DESC LIMIT 1;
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
        package_price := public.resolve_customer_sale_price(
            p_customer_id,product_id,sale_unit,factor,p_currency,usd_cdf_rate);
        unit_price := package_price / factor;
        IF item ? 'sale_unit_price' AND abs((item->>'sale_unit_price')::numeric - package_price) > 0.00000001 THEN
            RAISE EXCEPTION 'Quoted package price has changed' USING ERRCODE = '22023';
        END IF;
        IF item ? 'unit_price'
            AND (item->>'unit_price')::numeric IS DISTINCT FROM unit_price THEN
            RAISE EXCEPTION 'Quoted price has changed' USING ERRCODE = '22023';
        END IF;
        subtotal := subtotal + round(package_price * requested_quantity, 2);
        priced_items := priced_items || jsonb_build_array(jsonb_build_object(
            'product_id', product_id, 'quantity', quantity, 'unit_price', unit_price,
            'sale_unit_price', package_price, 'sale_quantity', requested_quantity, 'sale_unit', sale_unit,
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
        base_units_per_sale_unit, sale_unit_price)
    SELECT order_row.id, line.product_id, line.quantity, line.unit_price, 0,
        round(line.sale_quantity * line.sale_unit_price, 2), line.sale_quantity, line.sale_unit,
        line.sale_stock_unit, line.base_units_per_sale_unit, line.sale_unit_price
    FROM jsonb_to_recordset(priced_items) AS line(product_id uuid, quantity integer,
        unit_price numeric, sale_quantity integer, sale_unit text, sale_stock_unit text,
        base_units_per_sale_unit integer, sale_unit_price numeric);
    SELECT * INTO STRICT order_row FROM public.sales_orders WHERE id = order_row.id;
    RETURN order_row;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.quote_manual_invoice_lines(
  p_customer_id uuid, p_currency text, p_items jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  item jsonb;
  product record;
  quantity integer;
  unit text;
  factor integer;
  price numeric;
  rate numeric;
  lines jsonb := '[]';
BEGIN
  IF auth.uid() IS NULL OR NOT (public.has_rbac_permission('invoices.issue_order') OR public.has_rbac_permission('invoices.manage'))
    OR NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = p_customer_id
                   AND c.is_active AND public.can_access_customer_site(c.id,c.warehouse_id))
  THEN RAISE EXCEPTION 'Manual invoice denied' USING ERRCODE = '42501'; END IF;
  IF p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
    OR jsonb_typeof(p_items) IS DISTINCT FROM 'array'
  THEN RAISE EXCEPTION 'Invalid invoice currency or lines' USING ERRCODE = '22023'; END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 500
  THEN RAISE EXCEPTION 'Invalid invoice line count' USING ERRCODE = '22023'; END IF;
  SELECT e.rate INTO rate FROM public.exchange_rates e
  WHERE e.currency_pair = 'USD/CDF' AND e.effective_at <= now()
    AND e.rate > 0 AND e.rate::text NOT IN ('NaN','Infinity','-Infinity')
    ORDER BY e.effective_at DESC LIMIT 1;

  FOR item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    quantity := (item->>'quantity')::integer;
    unit := btrim(item->>'unit');
    IF quantity IS NULL OR quantity NOT BETWEEN 1 AND 100000
      OR unit IS NULL OR length(unit) NOT BETWEEN 1 AND 48
    THEN RAISE EXCEPTION 'Invalid invoice quantity or unit' USING ERRCODE = '22023'; END IF;
    SELECT p.id, p.name, coalesce(p.unit_of_measure,'pièce') AS base_unit, p.inventory_packaging
      INTO product
    FROM public.products p
    WHERE p.id=(item->>'product_id')::uuid AND p.is_active;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product unavailable' USING ERRCODE = '22023';
    END IF;
    IF unit = product.base_unit THEN
      factor := 1;
    ELSIF product.inventory_packaging->>'base_unit' = product.base_unit THEN
      factor := (product.inventory_packaging->'packages'->>unit)::integer;
    ELSE
      factor := NULL;
    END IF;
    IF factor IS NULL OR factor < 1 OR quantity::bigint * factor > 100000
    THEN RAISE EXCEPTION 'Invalid invoice packaging' USING ERRCODE = '22023'; END IF;
    price := public.resolve_customer_sale_price(p_customer_id,product.id,unit,factor,p_currency,rate);
    IF item ? 'unit_price' AND abs((item->>'unit_price')::numeric - price) > 0.00000001
    THEN RAISE EXCEPTION 'Invoice price changed' USING ERRCODE = '22023'; END IF;
    lines := lines || jsonb_build_array(jsonb_build_object(
      'product_id', product.id, 'product_name', product.name, 'quantity', quantity,
      'unit', unit, 'base_quantity', quantity * factor, 'unit_price', price,
      'line_total', round(price * quantity,2)
    ));
  END LOOP;
  RETURN lines;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_b2b_catalog_offers(p_product_ids uuid[])
RETURNS TABLE(product_id uuid, unit_price numeric, currency text,
              negotiated boolean, in_stock boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    v_customer_id uuid;
    site_id uuid;
BEGIN
    IF actor IS NULL OR NOT public.has_rbac_permission('customer.portal') THEN
        RAISE EXCEPTION 'Accès au catalogue client refusé' USING ERRCODE = '42501';
    END IF;
    IF p_product_ids IS NULL OR cardinality(p_product_ids) > 100 THEN
        RAISE EXCEPTION 'Lot de produits invalide' USING ERRCODE = '22023';
    END IF;

    SELECT c.id, w.id INTO STRICT v_customer_id, site_id
    FROM public.customers c
    JOIN public.user_profiles u ON u.id = c.user_id
    LEFT JOIN public.warehouse_locations w ON w.id = u.warehouse_id AND w.is_active
    WHERE c.user_id = actor AND c.is_active;

    RETURN QUERY
        SELECT p.id, coalesce(pack.price,cp.unit_price,p.unit_price)::numeric,
               coalesce(pack.currency,cp.currency,p.currency)::text, pack.price IS NOT NULL OR cp.product_id IS NOT NULL,
               CASE WHEN site_id IS NOT NULL THEN EXISTS (
                   SELECT 1 FROM public.inventory_stock s
                   WHERE s.product_id = p.id AND s.warehouse_id = site_id AND s.quantity > 0
               ) END
        FROM public.products p
        LEFT JOIN public.customer_product_prices cp
            ON cp.customer_id = v_customer_id AND cp.product_id = p.id
        LEFT JOIN LATERAL (
            SELECT t.price,t.currency FROM public.customer_packaged_prices t
            WHERE t.customer_id=v_customer_id AND t.product_id=p.id
              AND t.sale_unit=lower(coalesce(p.unit_of_measure,'pièce'))
            ORDER BY (t.currency=p.currency) DESC LIMIT 1
        ) pack ON true
        WHERE p.id = ANY(p_product_ids) AND p.is_active;
EXCEPTION
    WHEN no_data_found OR too_many_rows THEN
        RAISE EXCEPTION 'Un compte client actif est requis' USING ERRCODE = '42501';
END;
$$;

CREATE FUNCTION public.get_b2b_packaged_catalog_offers(p_product_ids uuid[])
RETURNS TABLE(product_id uuid, unit_price numeric, currency text, negotiated boolean,
              in_stock boolean, packaged_prices jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT o.product_id,o.unit_price,o.currency,o.negotiated,o.in_stock,
    coalesce((
      SELECT jsonb_agg(jsonb_build_object('unit',u.key,'price',t.price,'currency',t.currency)
                       ORDER BY u.value::integer DESC,t.currency)
      FROM public.customers c
      JOIN public.customer_packaged_prices t ON t.customer_id=c.id
      CROSS JOIN LATERAL jsonb_each_text(p.inventory_packaging->'packages') u
      WHERE c.user_id=auth.uid() AND c.is_active AND t.product_id=o.product_id
        AND t.sale_unit=lower(u.key) AND p.inventory_packaging->>'base_unit'=p.unit_of_measure
    ),'[]'::jsonb)
  FROM public.get_b2b_catalog_offers(p_product_ids) o
  JOIN public.products p ON p.id=o.product_id
$$;

REVOKE ALL ON FUNCTION public.get_b2b_packaged_catalog_offers(uuid[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_b2b_packaged_catalog_offers(uuid[]) TO authenticated;

COMMIT;
