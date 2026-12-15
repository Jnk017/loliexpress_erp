BEGIN;

CREATE OR REPLACE FUNCTION public.list_scoped_delivery_missions(
  p_status text DEFAULT NULL, p_route_id uuid DEFAULT NULL, p_limit integer DEFAULT 100
) RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT base || jsonb_build_object(
    'customer_address', nullif(concat_ws(', ',
      nullif(btrim(c.address), ''), nullif(btrim(c.quartier), ''),
      nullif(btrim(c.commune), ''), nullif(btrim(c.city), ''),
      nullif(btrim(c.postal_code), '')), ''),
    'origin_name', w.name,
    'sales_orders', (base->'sales_orders') || jsonb_build_object(
      'cod_amount', public.delivery_cash_due(i),
      'payment_document', CASE
        WHEN i.id IS NULL THEN 'missing'
        WHEN i.payment_condition = 'Cash à la livraison' THEN 'cash_on_delivery'
        ELSE 'other'
      END))
  FROM public.list_delivery_missions_base(p_status, p_route_id, p_limit) base
  JOIN public.deliveries d ON d.id = (base->>'id')::uuid
  JOIN public.sales_orders o ON o.id = d.order_id
  JOIN public.customers c ON c.id = o.customer_id
  LEFT JOIN public.warehouse_locations w ON w.id = coalesce(d.warehouse_id, o.warehouse_id)
  LEFT JOIN public.invoices i ON i.order_id = d.order_id
  ORDER BY d.created_at DESC, d.id
$$;

CREATE FUNCTION public.get_my_delivery_profile()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('warehouse_name', w.name)
  FROM public.user_profiles u
  LEFT JOIN public.warehouse_locations w ON w.id = u.warehouse_id
  WHERE u.id = auth.uid() AND public.has_rbac_permission('deliveries.assigned')
$$;

CREATE FUNCTION public.get_my_delivery_summary()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT CASE WHEN public.has_rbac_permission('deliveries.assigned') THEN jsonb_build_object(
    'missions', count(DISTINCT d.id),
    'parcels', coalesce(sum(item_count.parcels), 0)
  ) END
  FROM public.deliveries d
  JOIN public.delivery_routes r ON r.id = d.route_id
  LEFT JOIN LATERAL (
    SELECT sum(coalesce(oi.sale_quantity, oi.quantity)) AS parcels
    FROM public.order_items oi WHERE oi.order_id = d.order_id
  ) item_count ON true
  WHERE r.driver_id = auth.uid() AND d.status IN ('pending', 'in_transit')
$$;

REVOKE ALL ON FUNCTION public.get_my_delivery_profile(), public.get_my_delivery_summary()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_delivery_profile(), public.get_my_delivery_summary()
  TO authenticated;

COMMIT;
