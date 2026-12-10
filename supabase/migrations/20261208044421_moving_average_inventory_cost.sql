BEGIN;

CREATE TABLE public.inventory_valuations (
    stock_id uuid PRIMARY KEY REFERENCES public.inventory_stock(id) ON DELETE RESTRICT,
    quantity integer NOT NULL CHECK (quantity >= 0),
    value_cdf numeric(48,12) CHECK (value_cdf >= 0),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.inventory_movement_costs (
    movement_id uuid PRIMARY KEY REFERENCES public.stock_movements(id) ON DELETE RESTRICT,
    quantity_delta integer NOT NULL CHECK (quantity_delta <> 0),
    value_delta_cdf numeric(48,12)
);

CREATE TABLE public.inventory_opening_costs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    stock_id uuid NOT NULL REFERENCES public.inventory_stock(id) ON DELETE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    stock_unit text NOT NULL,
    invoice_reference text NOT NULL,
    invoice_amount_cdf numeric(24,2) NOT NULL CHECK (invoice_amount_cdf > 0),
    invoice_quantity integer NOT NULL CHECK (invoice_quantity > 0),
    opening_value_cdf numeric(48,12) NOT NULL CHECK (opening_value_cdf > 0),
    entered_by uuid NOT NULL REFERENCES public.user_profiles(id),
    entered_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.inventory_valuations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_movement_costs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_opening_costs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.inventory_valuations, public.inventory_movement_costs,
    public.inventory_opening_costs FROM PUBLIC, anon, authenticated;

CREATE INDEX IF NOT EXISTS stock_movement_valuation_reference_idx
ON public.stock_movements(product_id, reference_type, reference_id)
WHERE reference_id IS NOT NULL;

CREATE FUNCTION public.inventory_weighted_issue(
    previous_value numeric, previous_quantity integer, issued_quantity integer
) RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT SET search_path = ''
AS $$
    SELECT CASE WHEN issued_quantity = previous_quantity THEN previous_value
                ELSE round(previous_value * issued_quantity / nullif(previous_quantity, 0), 12)
           END
$$;
REVOKE ALL ON FUNCTION public.inventory_weighted_issue(numeric, integer, integer)
FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.record_inventory_movement_cost()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    stock public.inventory_stock%ROWTYPE;
    valuation public.inventory_valuations%ROWTYPE;
    delta integer;
    previous_quantity integer;
    previous_value numeric;
    movement_value numeric;
    next_value numeric;
BEGIN
    delta := CASE NEW.movement_type
        WHEN 'in' THEN NEW.quantity
        WHEN 'return' THEN NEW.quantity
        WHEN 'out' THEN -NEW.quantity
        WHEN 'adjustment' THEN NEW.quantity
        ELSE 0
    END;
    IF delta = 0 THEN RETURN NEW; END IF;

    SELECT * INTO STRICT stock FROM public.inventory_stock
    WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id
    FOR UPDATE;
    previous_quantity := stock.quantity - delta;
    SELECT * INTO valuation FROM public.inventory_valuations WHERE stock_id = stock.id;
    previous_value := CASE WHEN previous_quantity = 0 THEN 0
        WHEN valuation.quantity = previous_quantity THEN valuation.value_cdf END;

    IF delta < 0 AND previous_quantity >= -delta THEN
        movement_value := -public.inventory_weighted_issue(previous_value, previous_quantity, -delta);
    ELSIF delta > 0 AND NEW.reference_type = 'purchase_receipt' THEN
        SELECT round(i.unit_cost * r.quantity * CASE p.currency
            WHEN 'CDF' THEN 1
            WHEN 'USD' THEN nullif(p.exchange_rate, 0)
            ELSE NULL END, 12)
        INTO movement_value
        FROM public.purchase_receipts r
        JOIN public.purchase_items i ON i.id = r.purchase_item_id
        JOIN public.purchases p ON p.id = i.purchase_id
        WHERE r.id = NEW.reference_id AND i.product_id = NEW.product_id
          AND r.warehouse_id = NEW.warehouse_id
          AND coalesce(r.stock_quantity, r.quantity) = delta;
    ELSIF delta > 0 AND NEW.reference_type = 'warehouse_transfer' THEN
        SELECT -c.value_delta_cdf INTO movement_value
        FROM public.stock_movements m
        JOIN public.inventory_movement_costs c ON c.movement_id = m.id
        WHERE m.product_id = NEW.product_id AND m.reference_type = NEW.reference_type
          AND m.reference_id = NEW.reference_id AND c.quantity_delta = -delta
          AND m.warehouse_id <> NEW.warehouse_id;
    ELSIF delta > 0 AND NEW.reference_type = 'inspected_customer_return' THEN
        SELECT public.inventory_weighted_issue(-c.value_delta_cdf, -c.quantity_delta, delta)
        INTO movement_value
        FROM public.customer_return_inspections r
        JOIN public.order_items i ON i.id = r.order_item_id
        JOIN public.stock_handovers h ON h.order_id = i.order_id
        JOIN public.stock_movements m
          ON m.reference_id = h.delivery_id AND m.reference_type = 'customer_handover'
          AND m.product_id = NEW.product_id AND m.warehouse_id = h.warehouse_id
        JOIN public.inventory_movement_costs c ON c.movement_id = m.id
        WHERE r.id = NEW.reference_id AND c.quantity_delta <= -delta;
    END IF;

    INSERT INTO public.inventory_movement_costs(movement_id, quantity_delta, value_delta_cdf)
    VALUES (NEW.id, delta, movement_value);

    next_value := CASE WHEN stock.quantity = 0 THEN 0 ELSE previous_value + movement_value END;
    IF stock.quantity >= 0 THEN
        INSERT INTO public.inventory_valuations(stock_id, quantity, value_cdf)
        VALUES (stock.id, stock.quantity, next_value)
        ON CONFLICT (stock_id) DO UPDATE SET quantity = EXCLUDED.quantity,
            value_cdf = EXCLUDED.value_cdf, updated_at = now();
    END IF;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.record_inventory_movement_cost() FROM PUBLIC, anon, authenticated;
-- PostgreSQL runs triggers of the same kind in name order. The balance must be synchronized first.
CREATE TRIGGER zz_record_inventory_movement_cost
AFTER INSERT ON public.stock_movements
FOR EACH ROW EXECUTE FUNCTION public.record_inventory_movement_cost();

CREATE FUNCTION public.set_inventory_opening_cost(
    p_stock_id uuid, p_expected_stock integer, p_stock_unit text,
    p_invoice_reference text, p_invoice_amount_cdf numeric, p_invoice_quantity integer
) RETURNS numeric
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    stock public.inventory_stock%ROWTYPE;
    unit text;
    opening_value numeric;
    ledger_quantity bigint;
BEGIN
    IF NOT coalesce(public.is_admin(), false) OR auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Opening cost denied' USING ERRCODE = '42501';
    END IF;
    IF p_invoice_quantity IS NULL OR p_invoice_quantity < 1
       OR p_invoice_amount_cdf IS NULL OR p_invoice_amount_cdf::text IN ('NaN','Infinity','-Infinity')
       OR p_invoice_amount_cdf < 0.01 OR p_invoice_amount_cdf >= 1e22
       OR round(p_invoice_amount_cdf, 2) <> p_invoice_amount_cdf
       OR coalesce(char_length(btrim(p_invoice_reference)), 0) NOT BETWEEN 1 AND 200 THEN
        RAISE EXCEPTION 'Invalid invoice reference, amount or quantity' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO STRICT stock FROM public.inventory_stock WHERE id = p_stock_id FOR UPDATE;
    SELECT p.unit_of_measure INTO STRICT unit FROM public.products p WHERE p.id = stock.product_id;
    SELECT coalesce(sum(CASE movement_type
        WHEN 'in' THEN quantity::bigint WHEN 'return' THEN quantity::bigint
        WHEN 'out' THEN -quantity::bigint WHEN 'adjustment' THEN quantity::bigint ELSE 0 END),0)
        INTO ledger_quantity FROM public.stock_movements
    WHERE product_id = stock.product_id AND warehouse_id = stock.warehouse_id;
    IF stock.quantity < 1 OR stock.quantity IS DISTINCT FROM p_expected_stock
       OR stock.quantity IS DISTINCT FROM ledger_quantity OR unit IS DISTINCT FROM p_stock_unit THEN
        RAISE EXCEPTION 'Stock or unit changed or differs from the ledger' USING ERRCODE = 'P4202';
    END IF;
    IF EXISTS (SELECT 1 FROM public.inventory_valuations v
        WHERE v.stock_id = stock.id AND v.quantity = stock.quantity AND v.value_cdf IS NOT NULL) THEN
        RAISE EXCEPTION 'Stock already has a known value' USING ERRCODE = 'P4205';
    END IF;

    opening_value := round(p_invoice_amount_cdf * stock.quantity / p_invoice_quantity, 12);
    INSERT INTO public.inventory_opening_costs(stock_id, quantity, stock_unit, invoice_reference,
        invoice_amount_cdf, invoice_quantity, opening_value_cdf, entered_by)
    VALUES (stock.id, stock.quantity, unit, btrim(p_invoice_reference), p_invoice_amount_cdf,
        p_invoice_quantity, opening_value, auth.uid());
    INSERT INTO public.inventory_valuations(stock_id, quantity, value_cdf)
    VALUES (stock.id, stock.quantity, opening_value)
    ON CONFLICT (stock_id) DO UPDATE SET quantity = EXCLUDED.quantity,
        value_cdf = EXCLUDED.value_cdf, updated_at = now();
    RETURN opening_value;
END;
$$;

REVOKE ALL ON FUNCTION public.set_inventory_opening_cost(uuid,integer,text,text,numeric,integer)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_inventory_opening_cost(uuid,integer,text,text,numeric,integer)
TO authenticated;

CREATE FUNCTION public.list_inventory_opening_candidates(p_warehouse_id uuid DEFAULT NULL)
RETURNS TABLE (stock_id uuid, product_name text, warehouse_name text, quantity integer, stock_unit text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT coalesce(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Opening cost denied' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT s.id, p.name, w.name, s.quantity, p.unit_of_measure
    FROM public.inventory_stock s
    JOIN public.products p ON p.id = s.product_id
    JOIN public.warehouse_locations w ON w.id = s.warehouse_id
    LEFT JOIN public.inventory_valuations v ON v.stock_id = s.id AND v.quantity = s.quantity
    WHERE s.quantity > 0 AND v.value_cdf IS NULL
      AND (p_warehouse_id IS NULL OR s.warehouse_id = p_warehouse_id)
    ORDER BY p.name, w.name, s.id;
END;
$$;

REVOKE ALL ON FUNCTION public.list_inventory_opening_candidates(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_inventory_opening_candidates(uuid) TO authenticated;

CREATE FUNCTION public.admin_inventory_valuation()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT coalesce(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Inventory valuation denied' USING ERRCODE = '42501';
    END IF;
    SELECT jsonb_build_object(
        'stock_value_cdf', CASE WHEN count(*) FILTER (WHERE v.value_cdf IS NULL) = 0
            THEN coalesce(sum(v.value_cdf), 0) END,
        'stock_value_known_cdf', coalesce(sum(v.value_cdf), 0),
        'stock_unvalued_positions', count(*) FILTER (WHERE v.value_cdf IS NULL)
    ) INTO result
    FROM public.inventory_stock s
    LEFT JOIN public.inventory_valuations v ON v.stock_id = s.id AND v.quantity = s.quantity
    WHERE s.quantity <> 0;
    RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_inventory_valuation() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_inventory_valuation() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_admin_total_report(p_start timestamptz, p_end timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT coalesce(public.is_admin(), false) THEN
        RAISE EXCEPTION 'admin only' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object(
        'period', jsonb_build_object('start', p_start, 'end', p_end),
        'sales', public.get_admin_sales_report(p_start, p_end),
        'finance', public.get_admin_finance_report(p_start, p_end),
        'operations', public.get_admin_operations_report(p_start, p_end) || public.admin_inventory_valuation()
    );
END;
$$;

COMMIT;
