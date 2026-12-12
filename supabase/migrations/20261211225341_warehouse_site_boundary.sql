BEGIN;

CREATE FUNCTION public.assigned_warehouse()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
    SELECT u.warehouse_id FROM public.user_profiles u
    JOIN public.warehouse_locations w ON w.id=u.warehouse_id AND w.is_active
    WHERE u.id=auth.uid() AND u.is_active AND NOT coalesce(u.must_change_password,false)
$$;

CREATE FUNCTION public.has_global_warehouse_access()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.user_roles r
        JOIN public.user_profiles u ON u.id=r.user_id
        WHERE r.user_id=auth.uid() AND r.role_code IN ('admin','manager')
          AND u.is_active AND NOT coalesce(u.must_change_password,false)
    )
$$;

CREATE FUNCTION public.can_access_warehouse(p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
    SELECT public.has_global_warehouse_access()
        OR coalesce(p_site=public.assigned_warehouse(),false)
$$;

CREATE FUNCTION public.can_access_customer_site(p_customer_id uuid, p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
    SELECT public.can_access_warehouse(p_site) OR (
        public.has_rbac_permission('customer.portal') AND EXISTS (
            SELECT 1 FROM public.customers c
            WHERE c.id=p_customer_id AND c.user_id=auth.uid() AND c.is_active
        )
    )
$$;

REVOKE ALL ON FUNCTION public.assigned_warehouse(), public.has_global_warehouse_access(),
    public.can_access_warehouse(uuid), public.can_access_customer_site(uuid,uuid)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.assigned_warehouse(), public.has_global_warehouse_access(),
    public.can_access_warehouse(uuid), public.can_access_customer_site(uuid,uuid)
    TO authenticated;

CREATE POLICY sales_orders_site ON public.sales_orders AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_customer_site(customer_id,warehouse_id))
WITH CHECK (public.can_access_warehouse(warehouse_id));
CREATE POLICY customers_site ON public.customers AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_customer_site(id,warehouse_id))
WITH CHECK (public.can_access_warehouse(warehouse_id));

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['purchases','cash_registers','inventory_stock','stock_movements'] LOOP
        EXECUTE format('CREATE POLICY site_scope ON public.%I AS RESTRICTIVE FOR ALL TO authenticated
            USING (public.can_access_warehouse(warehouse_id))
            WITH CHECK (public.can_access_warehouse(warehouse_id))',t);
    END LOOP;
END;
$$;

CREATE POLICY purchase_items_site ON public.purchase_items AS RESTRICTIVE FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.purchases p WHERE p.id=purchase_id))
WITH CHECK (EXISTS (SELECT 1 FROM public.purchases p WHERE p.id=purchase_id));
CREATE POLICY order_items_site ON public.order_items AS RESTRICTIVE FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.sales_orders o WHERE o.id=order_id))
WITH CHECK (EXISTS (SELECT 1 FROM public.sales_orders o WHERE o.id=order_id));

-- Scope the child records exposed by PostgREST independently of the UI.
CREATE POLICY purchase_receipts_site ON public.purchase_receipts AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_warehouse(warehouse_id))
WITH CHECK (public.can_access_warehouse(warehouse_id));
CREATE POLICY stock_handovers_site ON public.stock_handovers AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_warehouse(warehouse_id))
WITH CHECK (public.can_access_warehouse(warehouse_id));
CREATE POLICY cash_movements_site ON public.cash_movements AS RESTRICTIVE FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.cash_registers c WHERE c.id=cash_register_id))
WITH CHECK (EXISTS (SELECT 1 FROM public.cash_registers c WHERE c.id=cash_register_id));

-- The caller identity survives SECURITY DEFINER, so the trigger also covers RPC writes.
CREATE FUNCTION public.enforce_warehouse_write()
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

REVOKE ALL ON FUNCTION public.enforce_warehouse_write() FROM PUBLIC, anon, authenticated;
DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['sales_orders','purchases','cash_registers','customers','inventory_stock','stock_movements'] LOOP
        EXECUTE format('CREATE TRIGGER warehouse_write_guard BEFORE INSERT OR UPDATE OR DELETE ON public.%I
            FOR EACH ROW EXECUTE FUNCTION public.enforce_warehouse_write()',t);
    END LOOP;
END;
$$;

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
    WHERE p.status IN ('pending','partial') AND public.can_access_warehouse(p.warehouse_id) AND i.quantity>coalesce(i.received_quantity,0)
    ORDER BY p.created_at,p.id,i.id;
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
    WHERE p.status IN ('pending', 'partial') AND public.can_access_warehouse(p.warehouse_id)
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
    WHERE p.status IN ('pending', 'partial') AND public.can_access_warehouse(p.warehouse_id)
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
    IF NOT public.can_access_warehouse(purchase_row.warehouse_id)
       OR NOT public.can_access_warehouse(p_warehouse_id)
       OR (purchase_row.warehouse_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM public.warehouse_locations w WHERE w.id=p_warehouse_id
            AND coalesce(w.kitchen_site_warehouse_id,w.id)=purchase_row.warehouse_id
       )) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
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

CREATE OR REPLACE FUNCTION public.can_order_for_customer(p_customer_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.customers c
    WHERE c.id=p_customer_id AND c.is_active
      AND public.can_access_customer_site(c.id,c.warehouse_id) AND (
      public.has_rbac_permission('sales.pos')
      OR (public.has_rbac_permission('orders.assigned') AND c.commercial_id=auth.uid())
      OR (public.has_rbac_permission('customer.portal') AND c.user_id=auth.uid())
    )
  )
$$;

CREATE OR REPLACE FUNCTION public.transfer_stock(p_product_id uuid, p_source_id uuid, p_destination_id uuid, p_quantity integer, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_reference uuid := gen_random_uuid();
BEGIN
    IF NOT public.can_access_warehouse(p_source_id) OR NOT public.can_access_warehouse(p_destination_id) THEN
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
    IF NOT public.can_access_warehouse(p_warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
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
    IF NOT public.can_access_warehouse(p_warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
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

CREATE OR REPLACE FUNCTION public.get_customer_return_lines(p_order_number text)
RETURNS TABLE(order_item_id uuid, product_name text, sku text, remaining_quantity integer, warehouse_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $lookup$
BEGIN
    IF NOT public.has_rbac_permission('returns.review') THEN
        RAISE EXCEPTION 'Return lookup denied' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT i.id,p.name,p.sku,
        (i.quantity - coalesce(sum(r.returned_quantity),0))::integer,w.name
    FROM public.sales_orders o
    JOIN public.stock_handovers h ON h.order_id = o.id
    JOIN public.order_items i ON i.order_id = o.id
    JOIN public.products p ON p.id = i.product_id
    JOIN public.warehouse_locations w ON w.id = h.warehouse_id
    LEFT JOIN public.customer_return_inspections r ON r.order_item_id = i.id
    WHERE o.order_number = upper(btrim(p_order_number))
      AND public.can_access_warehouse(o.warehouse_id)
      AND public.can_access_warehouse(h.warehouse_id)
    GROUP BY i.id,p.name,p.sku,w.name
    HAVING i.quantity > coalesce(sum(r.returned_quantity),0)
    ORDER BY p.name,i.id;
END;
$lookup$;

COMMIT;
