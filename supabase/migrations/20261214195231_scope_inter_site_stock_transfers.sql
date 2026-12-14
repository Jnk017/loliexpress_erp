BEGIN;

-- The destination guard applies only while the approved transfer is writing
-- this product in this transaction. API roles cannot create an authorization.
CREATE TABLE public.stock_transfer_write_context (
    transaction_id xid8 PRIMARY KEY,
    actor_id uuid NOT NULL,
    product_id uuid NOT NULL,
    warehouse_id uuid NOT NULL
);
ALTER TABLE public.stock_transfer_write_context ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.stock_transfer_write_context FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.enforce_warehouse_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    site uuid;
BEGIN
    IF actor IS NULL THEN
        IF coalesce(auth.role(),'') IN ('anon','authenticated') THEN
            RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
        END IF;
        IF TG_OP='DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME IN ('inventory_stock','stock_movements') AND TG_OP <> 'DELETE' THEN
        IF EXISTS (
            SELECT FROM public.stock_transfer_write_context c
            WHERE c.transaction_id=pg_current_xact_id() AND c.actor_id=actor
              AND c.product_id=NEW.product_id AND c.warehouse_id=NEW.warehouse_id
        ) THEN
            IF TG_TABLE_NAME='inventory_stock' THEN
                IF TG_OP='INSERT' OR (OLD.product_id=NEW.product_id AND OLD.warehouse_id=NEW.warehouse_id) THEN
                    RETURN NEW;
                END IF;
            ELSIF TG_OP='INSERT' AND NEW.reference_type='warehouse_transfer' AND NEW.quantity>0 THEN
                RETURN NEW;
            END IF;
        END IF;
    END IF;

    IF TG_OP <> 'INSERT' AND NOT public.can_access_warehouse(OLD.warehouse_id) THEN
        -- B2B contact writes preserve the currently linked company's site.
        IF TG_TABLE_NAME <> 'customers' OR TG_OP <> 'UPDATE' THEN
            RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
        END IF;
        IF NOT public.can_access_customer_site(OLD.id,OLD.warehouse_id)
            OR NEW.warehouse_id IS DISTINCT FROM OLD.warehouse_id THEN
            RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP='DELETE' THEN RETURN OLD; END IF;
    IF TG_OP='UPDATE' AND TG_TABLE_NAME IN ('sales_orders','purchases')
       AND OLD.warehouse_id IS NOT NULL AND NEW.warehouse_id IS DISTINCT FROM OLD.warehouse_id THEN
        RAISE EXCEPTION 'Historical warehouse cannot be changed' USING ERRCODE='22023';
    END IF;
    IF TG_OP='INSERT' AND TG_TABLE_NAME='sales_orders' THEN
        SELECT c.warehouse_id INTO site FROM public.customers c WHERE c.id=NEW.customer_id;
        IF NEW.warehouse_id IS NOT NULL AND site IS NOT NULL AND NEW.warehouse_id<>site THEN
            RAISE EXCEPTION 'Order and customer warehouse differ' USING ERRCODE='22023';
        END IF;
        NEW.warehouse_id := coalesce(NEW.warehouse_id,site);
    END IF;
    IF TG_OP='INSERT' AND TG_TABLE_NAME IN ('sales_orders','purchases','cash_registers','customers') THEN
        NEW.warehouse_id := coalesce(NEW.warehouse_id,public.assigned_warehouse());
        IF NEW.warehouse_id IS NULL THEN
            RAISE EXCEPTION 'Warehouse required' USING ERRCODE='22023';
        END IF;
    END IF;
    IF NOT public.can_access_warehouse(NEW.warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
    RETURN NEW;
END;
$$;


-- Only the checked adjustment and transfer RPCs can call the ledger writer.
CREATE FUNCTION public.apply_inventory_delta(p_product_id uuid, p_warehouse_id uuid, p_quantity_delta integer, p_reason text, p_reference_id uuid DEFAULT NULL::uuid, p_reference_type text DEFAULT 'manual_adjustment'::text)
 RETURNS inventory_stock
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    stock public.inventory_stock%ROWTYPE;
    ledger_quantity bigint;
BEGIN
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
REVOKE ALL ON FUNCTION public.apply_inventory_delta(uuid,uuid,integer,text,uuid,text)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.adjust_stock(p_product_id uuid, p_warehouse_id uuid, p_quantity_delta integer, p_reason text, p_reference_id uuid DEFAULT NULL::uuid, p_reference_type text DEFAULT 'manual_adjustment'::text)
 RETURNS inventory_stock
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.can_access_warehouse(p_warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
    IF NOT public.has_rbac_permission('stock.manage') THEN
        RAISE EXCEPTION 'Stock adjustment denied' USING ERRCODE = '42501';
    END IF;
    RETURN public.apply_inventory_delta(p_product_id, p_warehouse_id,
        p_quantity_delta, p_reason, p_reference_id, p_reference_type);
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
    IF NOT public.can_access_warehouse(p_source_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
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
  INSERT INTO public.stock_transfer_write_context
    VALUES (pg_current_xact_id(), auth.uid(), p_product_id, p_destination_id);
  INSERT INTO public.inventory_stock(product_id, warehouse_id, quantity)
    SELECT p_product_id, id, 0 FROM public.warehouse_locations
    WHERE id IN (p_source_id, p_destination_id) ORDER BY id
    ON CONFLICT (product_id, warehouse_id) DO NOTHING;
  PERFORM 1 FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id IN (p_source_id, p_destination_id)
    ORDER BY warehouse_id FOR UPDATE;

  PERFORM public.apply_inventory_delta(p_product_id, p_source_id, -p_quantity, p_reason,
    v_reference, 'warehouse_transfer');
  PERFORM public.apply_inventory_delta(p_product_id, p_destination_id, p_quantity, p_reason,
    v_reference, 'warehouse_transfer');
  DELETE FROM public.stock_transfer_write_context WHERE transaction_id=pg_current_xact_id();
  RETURN v_reference;
END;
$function$;

-- Destination discovery exposes a site identifier and label only.
CREATE FUNCTION public.list_stock_transfer_destinations()
RETURNS TABLE(id uuid, name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF NOT public.has_rbac_permission('stock.manage') THEN
        RAISE EXCEPTION 'Stock transfer denied' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT w.id, w.name FROM public.warehouse_locations w
      WHERE w.is_active ORDER BY w.name, w.id;
END;
$$;
REVOKE ALL ON FUNCTION public.list_stock_transfer_destinations() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_stock_transfer_destinations() TO authenticated;

COMMIT;
