CREATE FUNCTION public.list_purchase_receipt_warehouses(p_purchase_item_id uuid)
RETURNS TABLE(id uuid,name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT (public.has_rbac_permission('purchases.receive')
    OR public.has_rbac_permission('purchases.manage')) THEN
    RAISE EXCEPTION 'Receipt destination denied' USING ERRCODE='42501';
  END IF;
  RETURN QUERY
    SELECT w.id,w.name::text
    FROM public.purchase_items i
    JOIN public.purchases p ON p.id=i.purchase_id
    JOIN public.warehouse_locations w ON w.is_active AND w.stock_purpose=p.stock_purpose
      AND (p.warehouse_id IS NULL OR coalesce(w.kitchen_site_warehouse_id,w.id)=p.warehouse_id)
    WHERE i.id=p_purchase_item_id
      AND public.can_access_warehouse(p.warehouse_id)
      AND public.can_access_warehouse(w.id)
    ORDER BY w.name,w.id;
END;
$$;
REVOKE ALL ON FUNCTION public.list_purchase_receipt_warehouses(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_purchase_receipt_warehouses(uuid) TO authenticated;
