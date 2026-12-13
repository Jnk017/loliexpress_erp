BEGIN;
CREATE OR REPLACE FUNCTION public.get_admin_total_report(p_start timestamptz,p_end timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    report jsonb;
    end_exclusive timestamptz := p_end + interval '1 microsecond';
BEGIN
    IF NOT coalesce(public.is_admin(),false) THEN
        RAISE EXCEPTION 'admin only' USING ERRCODE='42501';
    END IF;
    -- The administrative RPC uses inclusive end dates. The accounting RPC
    -- and its drill-down share half-open period boundaries.
    report := public.get_report_profit(p_start,end_exclusive,'CDF');
    RETURN jsonb_build_object(
        'period',jsonb_build_object('start',p_start,'end',p_end),
        'sales',public.get_admin_sales_report(p_start,p_end),
        'finance',jsonb_build_object(
            'net_profit_cdf',report->'netProfit',
            'expenses_cdf',report->'totalExpenses',
            'purchase_cost_cdf',(SELECT coalesce(round(sum(p.total_amount),2),0)
                FROM public.purchases p WHERE p.currency='CDF'
                  AND p.status IS DISTINCT FROM 'cancelled'
                  AND p.purchase_date>=p_start AND p.purchase_date<end_exclusive),
            'supplier_rebates_received_cdf',(SELECT coalesce(round(sum(r.amount),2),0)
                FROM public.supplier_rebate_receipts r WHERE r.currency='CDF'
                  AND r.received_at>=p_start AND r.received_at<end_exclusive)
        ),
        'gross_margin',jsonb_build_object(
          'net_goods_revenue_cdf',report->'totalRevenue',
          'net_cost_of_goods_sold_cdf',report->'cogs',
          'gross_margin_cdf',report->'grossProfit',
          'missing_costs',report->'missing_costs'
        ),
        'operations',public.get_admin_operations_report(p_start,p_end) || public.admin_inventory_valuation()
    );
END;
$$;
COMMIT;
