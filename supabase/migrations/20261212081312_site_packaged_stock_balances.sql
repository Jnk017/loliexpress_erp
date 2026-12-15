CREATE FUNCTION public.get_site_stock_balances(
    p_product_id uuid DEFAULT NULL,
    p_purchase_item_id uuid DEFAULT NULL
) RETURNS TABLE(warehouse_id uuid, warehouse_name text, quantity integer,
                unit_of_measure text, inventory_packaging jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    v_product_id uuid := p_product_id;
BEGIN
    IF auth.uid() IS NULL OR NOT (
        public.has_rbac_permission('stock.read') OR public.has_rbac_permission('sales.pos')
        OR public.has_rbac_permission('orders.assigned') OR public.has_rbac_permission('purchases.receive')
        OR public.has_rbac_permission('purchases.manage') OR public.has_global_warehouse_access()
    ) THEN
        RAISE EXCEPTION 'Stock balance access denied' USING ERRCODE='42501';
    END IF;
    IF (p_product_id IS NULL) = (p_purchase_item_id IS NULL) THEN
        RAISE EXCEPTION 'One product or purchase line required' USING ERRCODE='22023';
    END IF;
    IF p_purchase_item_id IS NOT NULL THEN
        IF NOT (public.has_rbac_permission('purchases.receive')
                OR public.has_rbac_permission('purchases.manage')) THEN
            RAISE EXCEPTION 'Purchase receipt access denied' USING ERRCODE='42501';
        END IF;
        SELECT i.product_id INTO v_product_id FROM public.purchase_items i
        JOIN public.purchases p ON p.id=i.purchase_id
        WHERE i.id=p_purchase_item_id AND public.can_access_warehouse(p.warehouse_id);
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Purchase receipt access denied' USING ERRCODE='42501';
        END IF;
    END IF;
    RETURN QUERY SELECT w.id,w.name::text,coalesce(s.quantity,0),p.unit_of_measure::text,p.inventory_packaging
    FROM public.warehouse_locations w
    CROSS JOIN public.products p
    LEFT JOIN public.inventory_stock s ON s.warehouse_id=w.id AND s.product_id=p.id
    WHERE w.is_active AND public.can_access_warehouse(w.id) AND p.id=v_product_id AND p.is_active
    ORDER BY w.name,w.id;
END;
$$;
REVOKE ALL ON FUNCTION public.get_site_stock_balances(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_site_stock_balances(uuid,uuid) TO authenticated;
