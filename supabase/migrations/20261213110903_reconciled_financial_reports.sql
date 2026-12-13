BEGIN;

CREATE FUNCTION public.report_accounting_lines(
  p_start timestamptz, p_end timestamptz, p_currency text
)
RETURNS TABLE (
  kind text, id uuid, reference text, party text, occurred_at timestamptz,
  amount numeric, cost numeric
)
LANGUAGE sql STABLE SET search_path TO ''
AS $$
  WITH delivered AS NOT MATERIALIZED (
    SELECT i.id,i.order_id,i.invoice_number::text AS number,i.currency,
           h.delivery_id,h.warehouse_id,c.company_name::text AS customer,
           greatest(i.invoice_date,h.handed_over_at) AS recognized_at,
           i.subtotal-coalesce(i.discount_amount,0) AS goods_net,
           CASE WHEN i.currency='CDF' THEN 1::numeric
                WHEN i.exchange_rate>0 AND i.exchange_rate<'Infinity'::numeric THEN i.exchange_rate END AS rate
    FROM public.invoices i
    JOIN public.stock_handovers h ON h.order_id=i.order_id
    LEFT JOIN public.customers c ON c.id=i.customer_id
    WHERE i.currency=p_currency AND i.invoice_date<p_end AND h.handed_over_at<p_end
      AND public.can_access_warehouse(h.warehouse_id)
  )
  SELECT 'sale',d.id,d.number,d.customer,d.recognized_at,d.goods_net,
         shops.value_cdf/d.rate
  FROM delivered d
  CROSS JOIN LATERAL (
    WITH expected AS (
      SELECT oi.product_id,sum(l.original_qty) AS quantity
      FROM public.invoice_lines l JOIN public.order_items oi ON oi.id=l.order_item_id
      WHERE l.invoice_id=d.id GROUP BY oi.product_id
    ), outgoing AS (
      SELECT m.product_id,sum(m.quantity) AS quantity,sum(-v.value_delta_cdf) AS value,
             bool_and(v.value_delta_cdf IS NOT NULL AND v.quantity_delta=-m.quantity) AS priced
      FROM public.stock_movements m LEFT JOIN public.inventory_movement_costs v ON v.movement_id=m.id
      WHERE m.reference_type='customer_handover' AND m.reference_id=d.delivery_id
        AND m.warehouse_id=d.warehouse_id AND m.movement_type='out'
      GROUP BY m.product_id
    )
    SELECT CASE WHEN count(*)>0 AND bool_and(e.quantity IS NOT NULL AND o.quantity IS NOT NULL
               AND e.quantity=o.quantity AND o.priced) THEN sum(o.value) END AS value_cdf
    FROM expected e FULL JOIN outgoing o USING(product_id)
  ) shops
  WHERE d.recognized_at>=p_start
  UNION ALL
  SELECT 'credit',c.id,d.number,d.customer,greatest(c.created_at,d.recognized_at),-c.amount,0
  FROM public.invoice_item_credits c JOIN delivered d ON d.id=c.invoice_id
  WHERE c.created_at<p_end AND greatest(c.created_at,d.recognized_at)>=p_start
  UNION ALL
  SELECT 'return',r.id,d.number,d.customer,greatest(r.inspected_at,d.recognized_at),0,-recovered.value_cdf/d.rate
  FROM public.customer_return_inspections r
  JOIN public.order_items oi ON oi.id=r.order_item_id
  JOIN delivered d ON d.order_id=oi.order_id
  CROSS JOIN LATERAL (
    SELECT CASE WHEN count(*)=1 AND bool_and(v.value_delta_cdf IS NOT NULL
               AND v.quantity_delta=r.sellable_quantity AND m.quantity=r.sellable_quantity)
                THEN sum(v.value_delta_cdf) END AS value_cdf
    FROM public.stock_movements m LEFT JOIN public.inventory_movement_costs v ON v.movement_id=m.id
    WHERE m.reference_type='inspected_customer_return' AND m.reference_id=r.id
      AND m.product_id=oi.product_id AND m.warehouse_id=r.warehouse_id AND m.movement_type='return'
  ) recovered
  WHERE r.sellable_quantity>0 AND r.inspected_at<p_end
    AND greatest(r.inspected_at,d.recognized_at)>=p_start
    AND public.can_access_warehouse(r.warehouse_id)
  UNION ALL
  SELECT 'expense',e.id,e.description,e.category,
         e.expense_date::timestamp AT TIME ZONE 'Africa/Kinshasa',e.amount,0
  FROM public.expenses e
  WHERE e.currency=p_currency AND e.status IN ('paid','executed')
    AND e.expense_date::timestamp AT TIME ZONE 'Africa/Kinshasa'>=p_start
    AND e.expense_date::timestamp AT TIME ZONE 'Africa/Kinshasa'<p_end
    AND public.can_access_warehouse(e.warehouse_id)
$$;

CREATE FUNCTION public.get_report_profit(p_start timestamptz,p_end timestamptz,p_currency text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('finance.reports') THEN
    RAISE EXCEPTION 'Financial report denied' USING ERRCODE='42501';
  END IF;
  IF p_start IS NULL OR p_end IS NULL OR p_start>=p_end
      OR coalesce(p_currency,'') NOT IN ('CDF','USD') THEN
    RAISE EXCEPTION 'Invalid report period or currency' USING ERRCODE='22023';
  END IF;
  RETURN (
    WITH totals AS (
      SELECT round(coalesce(sum(amount) FILTER(WHERE kind IN ('sale','credit')),0),2) AS revenue,
             round(coalesce(sum(amount) FILTER(WHERE kind='sale'),0),2) AS sales,
             round(-coalesce(sum(amount) FILTER(WHERE kind='credit'),0),2) AS credits,
             round(coalesce(sum(amount) FILTER(WHERE kind='expense'),0),2) AS expenses,
             CASE WHEN count(*) FILTER (WHERE cost IS NULL)=0 THEN round(coalesce(sum(cost),0),2) END AS cogs,
             count(*) FILTER (WHERE cost IS NULL) AS missing_costs,
             count(*) AS transaction_count
      FROM public.report_accounting_lines(p_start,p_end,p_currency)
    )
    SELECT to_jsonb(t)||jsonb_build_object(
      'netProfit',revenue-expenses-cogs,
      'grossProfit',revenue-cogs,
      'profitMargin',CASE WHEN revenue>0 THEN round(100*(revenue-cogs)/revenue,2) END,
      'netMargin',CASE WHEN revenue>0 THEN round(100*(revenue-expenses-cogs)/revenue,2) END,
      'totalRevenue',revenue,'totalExpenses',expenses)
    FROM totals t
  );
END;
$$;

CREATE FUNCTION public.list_report_transactions(
  p_start timestamptz,p_end timestamptz,p_currency text,p_kind text,p_offset integer DEFAULT 0
)
RETURNS TABLE(id uuid,reference text,party text,occurred_at timestamptz,amount numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('finance.reports') THEN
    RAISE EXCEPTION 'Financial report denied' USING ERRCODE='42501';
  END IF;
  IF p_start IS NULL OR p_end IS NULL OR p_start>=p_end OR coalesce(p_currency,'') NOT IN ('CDF','USD')
      OR coalesce(p_kind,'') NOT IN ('sale','credit','expense') OR coalesce(p_offset,-1)<0 THEN
    RAISE EXCEPTION 'Invalid report filter' USING ERRCODE='22023';
  END IF;
  RETURN QUERY SELECT l.id,l.reference,l.party,l.occurred_at,l.amount
    FROM public.report_accounting_lines(p_start,p_end,p_currency) l
    WHERE l.kind=p_kind ORDER BY l.occurred_at DESC,l.id LIMIT 50 OFFSET p_offset;
END;
$$;

REVOKE ALL ON FUNCTION public.report_accounting_lines(timestamptz,timestamptz,text),
  public.get_report_profit(timestamptz,timestamptz,text),
  public.list_report_transactions(timestamptz,timestamptz,text,text,integer)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_report_profit(timestamptz,timestamptz,text),
  public.list_report_transactions(timestamptz,timestamptz,text,text,integer) TO authenticated;

COMMIT;
