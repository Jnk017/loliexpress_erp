BEGIN;

CREATE FUNCTION public.get_admin_gross_margin(p_start timestamptz, p_end timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT coalesce(public.is_admin(), false) THEN
        RAISE EXCEPTION 'Gross margin report denied' USING ERRCODE = '42501';
    END IF;
    IF p_start IS NULL OR p_end IS NULL OR p_start > p_end THEN
        RAISE EXCEPTION 'Invalid reporting period' USING ERRCODE = '22023';
    END IF;

    WITH delivered_invoices AS NOT MATERIALIZED (
        SELECT i.id, i.order_id, h.delivery_id, h.warehouse_id,
               greatest(i.invoice_date, h.handed_over_at) AS recognized_at,
               i.subtotal - i.discount_amount AS goods_net,
               CASE i.currency
                   WHEN 'CDF' THEN 1::numeric
                   WHEN 'USD' THEN CASE WHEN i.exchange_rate > 0
                       AND i.exchange_rate::text NOT IN ('NaN','Infinity','-Infinity')
                       THEN i.exchange_rate END
               END AS rate
        FROM public.invoices i
        JOIN public.stock_handovers h ON h.order_id = i.order_id
        WHERE i.invoice_date <= p_end AND h.handed_over_at <= p_end
    ), period_sales AS (
        SELECT d.*, d.goods_net * d.rate AS revenue,
               CASE WHEN shipped.complete THEN shipped.cost END AS cost
        FROM delivered_invoices d
        CROSS JOIN LATERAL (
            WITH expected AS (
                SELECT oi.product_id, sum(l.original_qty) AS quantity
                FROM public.invoice_lines l
                JOIN public.order_items oi ON oi.id = l.order_item_id
                WHERE l.invoice_id = d.id
                GROUP BY oi.product_id
            ), outgoing AS (
                SELECT m.product_id, sum(m.quantity) AS quantity,
                       sum(-c.value_delta_cdf) AS cost,
                       bool_and(c.value_delta_cdf IS NOT NULL AND
                                c.quantity_delta = -m.quantity) AS priced
                FROM public.stock_movements m
                LEFT JOIN public.inventory_movement_costs c ON c.movement_id = m.id
                WHERE m.reference_type = 'customer_handover'
                  AND m.reference_id = d.delivery_id AND m.warehouse_id = d.warehouse_id
                  AND m.movement_type = 'out'
                GROUP BY m.product_id
            )
            SELECT count(*) > 0 AND bool_and(
                       e.quantity IS NOT NULL AND o.quantity IS NOT NULL
                       AND e.quantity = o.quantity AND o.priced
                   ) AS complete,
                   sum(o.cost) AS cost
            FROM expected e FULL JOIN outgoing o USING (product_id)
        ) shipped
        WHERE d.recognized_at >= p_start
    ), period_credits AS (
        SELECT c.amount * d.rate AS credit
        FROM public.invoice_item_credits c
        JOIN delivered_invoices d ON d.id = c.invoice_id
        WHERE c.created_at <= p_end AND greatest(c.created_at, d.recognized_at) >= p_start
    ), period_recoveries AS (
        SELECT recovered.cost
        FROM public.customer_return_inspections r
        JOIN public.order_items item ON item.id = r.order_item_id
        JOIN delivered_invoices d ON d.order_id = item.order_id
        CROSS JOIN LATERAL (
            SELECT CASE WHEN count(*) = 1 AND bool_and(
                       c.value_delta_cdf IS NOT NULL
                       AND c.quantity_delta = r.sellable_quantity
                       AND m.quantity = r.sellable_quantity
                   ) THEN sum(c.value_delta_cdf) END AS cost
            FROM public.stock_movements m
            LEFT JOIN public.inventory_movement_costs c ON c.movement_id = m.id
            WHERE m.reference_type = 'inspected_customer_return'
              AND m.reference_id = r.id AND m.product_id = item.product_id
              AND m.warehouse_id = r.warehouse_id AND m.movement_type = 'return'
        ) recovered
        WHERE r.sellable_quantity > 0 AND r.inspected_at <= p_end
          AND greatest(r.inspected_at, d.recognized_at) >= p_start
    ), totals AS (
        SELECT
            (SELECT count(*) FROM period_sales) AS delivered_invoice_count,
            (SELECT count(*) FROM period_sales WHERE revenue IS NULL)
                + (SELECT count(*) FROM period_credits WHERE credit IS NULL) AS missing_rates,
            (SELECT count(*) FROM period_sales WHERE cost IS NULL)
                + (SELECT count(*) FROM period_recoveries WHERE cost IS NULL) AS missing_costs,
            coalesce((SELECT sum(revenue) FROM period_sales), 0)
                - coalesce((SELECT sum(credit) FROM period_credits), 0) AS net_revenue,
            coalesce((SELECT sum(cost) FROM period_sales), 0)
                - coalesce((SELECT sum(cost) FROM period_recoveries), 0) AS net_cost
    )
    SELECT jsonb_build_object(
        'delivered_invoice_count', delivered_invoice_count,
        'missing_exchange_rates', missing_rates,
        'missing_costs', missing_costs,
        'net_goods_revenue_cdf', CASE WHEN missing_rates = 0 THEN round(net_revenue, 2) END,
        'net_cost_of_goods_sold_cdf', CASE WHEN missing_costs = 0 THEN round(net_cost, 2) END,
        'gross_margin_cdf', CASE WHEN missing_rates = 0 AND missing_costs = 0
            THEN round(net_revenue - net_cost, 2) END
    ) INTO result FROM totals;
    RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.get_admin_gross_margin(timestamptz, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_gross_margin(timestamptz, timestamptz) TO authenticated;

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
        'gross_margin', public.get_admin_gross_margin(p_start, p_end),
        'operations', public.get_admin_operations_report(p_start, p_end) || public.admin_inventory_valuation()
    );
END;
$$;

COMMIT;
