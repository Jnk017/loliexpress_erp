CREATE FUNCTION public.confirm_b2b_order(p_order_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  current_status public.order_status;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('customer.portal') THEN
    RAISE EXCEPTION 'Order confirmation denied' USING ERRCODE = '42501';
  END IF;
  SELECT o.order_status INTO current_status
  FROM public.sales_orders o
  JOIN public.customers c ON c.id = o.customer_id
  WHERE o.id = p_order_id AND c.user_id = auth.uid() AND c.is_active
    AND public.can_access_warehouse(c.warehouse_id)
    AND public.can_access_warehouse(o.warehouse_id)
  FOR UPDATE OF o;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order confirmation denied' USING ERRCODE = '42501';
  END IF;
  IF current_status = 'confirmed' THEN
    RETURN;
  END IF;
  IF current_status IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'Order is no longer pending' USING ERRCODE = '22023';
  END IF;
  UPDATE public.sales_orders SET order_status = 'confirmed' WHERE id = p_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_b2b_order(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_b2b_order(uuid) TO authenticated;
