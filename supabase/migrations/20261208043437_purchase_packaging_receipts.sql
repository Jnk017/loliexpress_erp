BEGIN;

ALTER TABLE public.products DROP CONSTRAINT products_unit_of_measure_check;
ALTER TABLE public.products ADD CONSTRAINT products_unit_of_measure_check
CHECK (unit_of_measure IN ('pièce', 'kg', 'litre', 'mètre', 'carton', 'paquet', 'bouteille', 'g', 'ml'));

ALTER TABLE public.purchase_items
    ADD COLUMN purchase_unit text,
    ADD COLUMN stock_unit text,
    ADD COLUMN base_units_per_purchase_unit integer,
    ADD CONSTRAINT purchase_items_packaging_snapshot_check CHECK (
        (purchase_unit IS NULL AND stock_unit IS NULL AND base_units_per_purchase_unit IS NULL)
        OR (
            purchase_unit IS NOT NULL
            AND stock_unit IS NOT NULL
            AND base_units_per_purchase_unit IS NOT NULL
            AND base_units_per_purchase_unit > 0
            AND quantity::bigint * base_units_per_purchase_unit <= 2147483647
        )
    );

ALTER TABLE public.purchase_receipts
    ADD COLUMN stock_quantity integer CHECK (stock_quantity > 0);

CREATE FUNCTION public.align_product_inventory_unit()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    configured_unit text := NEW.inventory_packaging->>'base_unit';
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.unit_of_measure := coalesce(configured_unit, NEW.unit_of_measure);
        RETURN NEW;
    END IF;

    IF coalesce(configured_unit, NEW.unit_of_measure) IS NOT DISTINCT FROM OLD.unit_of_measure
       AND NEW.unit_of_measure IS NOT DISTINCT FROM OLD.unit_of_measure THEN
        RETURN NEW;
    END IF;

    IF EXISTS (SELECT 1 FROM public.stock_movements WHERE product_id = OLD.id)
       OR EXISTS (SELECT 1 FROM public.inventory_stock WHERE product_id = OLD.id AND quantity <> 0)
       OR EXISTS (SELECT 1 FROM public.purchase_items WHERE product_id = OLD.id)
       OR EXISTS (SELECT 1 FROM public.order_items WHERE product_id = OLD.id) THEN
        IF NEW.unit_of_measure IS DISTINCT FROM OLD.unit_of_measure THEN
            RAISE EXCEPTION 'The existing stock unit requires reconciliation' USING ERRCODE = 'P4202';
        END IF;
        RETURN NEW;
    END IF;

    NEW.unit_of_measure := coalesce(configured_unit, NEW.unit_of_measure);
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.align_product_inventory_unit() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER align_product_inventory_unit
BEFORE INSERT OR UPDATE OF inventory_packaging, unit_of_measure ON public.products
FOR EACH ROW EXECUTE FUNCTION public.align_product_inventory_unit();

CREATE FUNCTION public.purchase_base_quantity(quantity integer, factor integer)
RETURNS integer
LANGUAGE plpgsql IMMUTABLE STRICT
SET search_path = ''
AS $$
DECLARE converted bigint := quantity::bigint * factor;
BEGIN
    IF quantity < 1 OR factor < 1 OR converted > 2147483647 THEN
        RAISE EXCEPTION 'Converted stock quantity is invalid' USING ERRCODE = 'P4204';
    END IF;
    RETURN converted::integer;
END;
$$;

REVOKE ALL ON FUNCTION public.purchase_base_quantity(integer, integer)
FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.snapshot_purchase_item_packaging()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    product public.products%ROWTYPE;
    configured_unit text;
    factor integer;
BEGIN
    SELECT p.* INTO product FROM public.products p WHERE p.id = NEW.product_id FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found' USING ERRCODE = 'P4201';
    END IF;
    configured_unit := product.inventory_packaging->>'base_unit';

    IF configured_unit IS NOT NULL AND configured_unit <> product.unit_of_measure THEN
        RAISE EXCEPTION 'The existing stock unit requires reconciliation' USING ERRCODE = 'P4202';
    END IF;

    NEW.stock_unit := product.unit_of_measure;
    NEW.purchase_unit := coalesce(NEW.purchase_unit, NEW.stock_unit);
    factor := CASE WHEN NEW.purchase_unit = NEW.stock_unit THEN 1
        ELSE (product.inventory_packaging->'packages'->>NEW.purchase_unit)::integer END;
    IF factor IS NULL OR (NEW.base_units_per_purchase_unit IS NOT NULL
        AND NEW.base_units_per_purchase_unit <> factor) THEN
        RAISE EXCEPTION 'The selected packaging is no longer available' USING ERRCODE = 'P4203';
    END IF;
    PERFORM public.purchase_base_quantity(NEW.quantity, factor);
    NEW.base_units_per_purchase_unit := factor;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.snapshot_purchase_item_packaging() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER snapshot_purchase_item_packaging
BEFORE INSERT ON public.purchase_items
FOR EACH ROW EXECUTE FUNCTION public.snapshot_purchase_item_packaging();

CREATE OR REPLACE FUNCTION public.create_purchase_with_items(
    p_supplier_id uuid, p_items jsonb, p_currency text, p_exchange_rate numeric, p_notes text DEFAULT NULL
)
RETURNS public.purchases
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $purchase$
DECLARE
    purchase_row public.purchases%ROWTYPE;
    item record;
    total numeric := 0;
    rate numeric := 1;
BEGIN
    IF coalesce(public.current_user_role(), '') NOT IN ('admin', 'acheteur') THEN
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
$purchase$;

CREATE OR REPLACE FUNCTION public.receive_purchase_item(
    p_purchase_item_id uuid, p_warehouse_id uuid, p_quantity integer, p_request_id uuid
)
RETURNS public.purchase_receipts LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $receipt$
DECLARE
    item_row public.purchase_items%ROWTYPE;
    purchase_row public.purchases%ROWTYPE;
    receipt_row public.purchase_receipts%ROWTYPE;
    base_quantity integer;
    available integer;
    ledger_quantity bigint;
BEGIN
    IF coalesce(public.current_user_role(),'') NOT IN ('admin','acheteur','warehouse_staff') THEN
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
$receipt$;

CREATE FUNCTION public.list_procurement_packaged_catalogue()
RETURNS TABLE (id uuid, name text, supplier_id uuid, stock_unit text, inventory_packaging jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF coalesce(public.current_user_role(), '') NOT IN ('admin', 'acheteur') THEN
        RAISE EXCEPTION 'Procurement product choices denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.name::text, p.supplier_id, p.unit_of_measure, p.inventory_packaging
    FROM public.products AS p
    JOIN public.suppliers AS s ON s.id = p.supplier_id
    WHERE p.is_active AND s.is_active
    ORDER BY p.name, p.id;
END;
$$;

REVOKE ALL ON FUNCTION public.list_procurement_packaged_catalogue() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_procurement_packaged_catalogue() TO authenticated;

CREATE FUNCTION public.list_warehouse_packaged_receipts()
RETURNS TABLE (
  purchase_number text,
  purchase_item_id uuid,
  product_name text,
  remaining_quantity integer,
  purchase_unit text,
  stock_unit text,
  base_units_per_purchase_unit integer
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF coalesce(public.current_user_role(), '') NOT IN ('admin', 'warehouse_staff') THEN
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
REVOKE ALL ON FUNCTION public.list_warehouse_packaged_receipts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_warehouse_packaged_receipts() TO authenticated;

COMMIT;
