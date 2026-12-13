BEGIN;

CREATE FUNCTION public.get_sales_rep_monthly_performance()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  actor uuid := auth.uid();
  month_start timestamp := date_trunc('month',now() AT TIME ZONE 'Africa/Kinshasa');
  month_end timestamp := month_start + interval '1 month';
BEGIN
  IF actor IS NULL OR NOT public.has_rbac_permission('orders.assigned') THEN
    RAISE EXCEPTION 'Sales representative report denied' USING ERRCODE='42501';
  END IF;

  RETURN (
    WITH assigned_customers AS (
      SELECT c.id,c.is_active FROM public.customers c
      WHERE c.commercial_id=actor AND public.can_access_customer_site(c.id,c.warehouse_id)
    ), own_orders AS (
      SELECT o.id,o.currency,o.total_amount,o.order_status
      FROM public.sales_orders o JOIN assigned_customers c ON c.id=o.customer_id
      WHERE o.sales_rep_id=actor AND public.can_access_warehouse(o.warehouse_id)
    ), handovers AS (
      SELECT h.order_id,max(h.handed_over_at AT TIME ZONE 'Africa/Kinshasa') AS completed_at
      FROM public.stock_handovers h JOIN own_orders o ON o.id=h.order_id
      WHERE o.order_status='delivered' AND public.can_access_warehouse(h.warehouse_id)
      GROUP BY h.order_id
    ), days AS (
      SELECT h.completed_at::date AS day,o.currency,sum(o.total_amount) AS amount
      FROM handovers h JOIN own_orders o ON o.id=h.order_id
      WHERE h.completed_at>=month_start AND h.completed_at<month_end
        AND o.currency IN ('CDF','USD')
      GROUP BY 1,2
    )
    SELECT jsonb_build_object(
      'active_customers',(SELECT count(*) FROM assigned_customers WHERE is_active),
      'first_order',EXISTS(SELECT 1 FROM own_orders WHERE order_status IS DISTINCT FROM 'cancelled'),
      'pending_orders',(SELECT count(*) FROM own_orders WHERE order_status='pending'),
      'daily',(SELECT coalesce(jsonb_agg(to_jsonb(d) ORDER BY d.day,d.currency),'[]'::jsonb) FROM days d),
      'totals',(SELECT coalesce(jsonb_object_agg(t.currency,t.amount),'{}'::jsonb)
                FROM (SELECT currency,sum(amount) AS amount FROM days GROUP BY currency) t)
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_sales_rep_monthly_performance() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_sales_rep_monthly_performance() TO authenticated;
COMMIT;
