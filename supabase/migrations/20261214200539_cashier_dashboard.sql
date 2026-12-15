BEGIN;
CREATE FUNCTION public.get_cashier_dashboard()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  site uuid := public.assigned_warehouse();
  day date := (now() AT TIME ZONE 'Africa/Kinshasa')::date;
  start_at timestamptz := day::timestamp AT TIME ZONE 'Africa/Kinshasa';
  prior_at timestamptz := (day-1)::timestamp AT TIME ZONE 'Africa/Kinshasa';
  end_at timestamptz := (day+1)::timestamp AT TIME ZONE 'Africa/Kinshasa';
BEGIN
  IF NOT public.has_rbac_permission('sales.pos') OR site IS NULL THEN
    RAISE EXCEPTION 'Cashier site required' USING ERRCODE='42501';
  END IF;
  RETURN jsonb_build_object(
    'currencies', (
      SELECT jsonb_agg(to_jsonb(amounts) ORDER BY amounts.currency)
      FROM (
        SELECT curr.currency,
          coalesce((SELECT sum(c.opening_balance) FROM public.cash_registers c
             WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.warehouse_id=site AND c.currency=curr.currency),0) AS opening,
          coalesce((SELECT sum(c.current_balance) FROM public.cash_registers c
             WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.warehouse_id=site AND c.currency=curr.currency),0) AS balance,
          coalesce(sum(m.amount) FILTER(WHERE m.created_at>=start_at),0) AS received,
          coalesce(sum(m.amount) FILTER(WHERE m.created_at<start_at),0) AS previous
        FROM (VALUES('CDF'),('USD')) curr(currency)
        LEFT JOIN public.cash_registers r ON r.warehouse_id=site AND r.currency=curr.currency
          AND r.delivery_driver_id IS NULL
        LEFT JOIN public.cash_movements m ON m.cash_register_id=r.id AND m.currency=curr.currency
          AND m.movement_type='in' AND m.related_entity_type='customer_payment'
          AND m.created_at>=prior_at AND m.created_at<end_at
        GROUP BY curr.currency
      ) amounts
    ),
    'invoices', (
      SELECT count(*) FROM public.invoice_open_balances b
      JOIN public.customers c ON c.id=b.customer_id
      LEFT JOIN public.sales_orders o ON o.id=b.order_id
      WHERE coalesce(o.warehouse_id,c.warehouse_id)=site AND b.outstanding_amount>0
    ),
    'forex', (
      SELECT count(*) FROM public.forex_cash_requests f
      LEFT JOIN public.cash_registers c ON c.id=f.usd_register_id
      WHERE f.requested_at>=start_at AND f.requested_at<end_at
        AND (c.warehouse_id=site OR (f.usd_register_id IS NULL AND f.requested_by=auth.uid()))
    ),
    'recent', (
      SELECT coalesce(jsonb_agg(to_jsonb(recent) ORDER BY recent.created_at DESC),'[]')
      FROM (
        SELECT m.currency,m.amount,m.created_at,c.name
        FROM public.cash_movements m JOIN public.cash_registers c ON c.id=m.cash_register_id
        WHERE c.warehouse_id=site AND c.delivery_driver_id IS NULL
          AND m.movement_type='in' AND m.related_entity_type='customer_payment'
        ORDER BY m.created_at DESC,m.id LIMIT 5
      ) recent
    )
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_cashier_dashboard() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_cashier_dashboard() TO authenticated;
COMMIT;
