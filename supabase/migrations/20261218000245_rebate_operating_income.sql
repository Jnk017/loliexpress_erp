CREATE OR REPLACE FUNCTION public.get_report_profit(p_start timestamptz,p_end timestamptz,p_currency text)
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
    ), rebates AS (
      SELECT coalesce(sum(r.amount),0) AS received
      FROM public.supplier_rebate_receipts r
      JOIN public.operational_treasury_postings p
        ON p.source_type='supplier_rebate' AND p.source_id=r.id
        AND p.currency=r.currency AND p.signed_amount=r.amount
      LEFT JOIN public.cash_registers c ON p.account_kind='cash' AND c.id=p.account_id
      LEFT JOIN public.bank_accounts b ON p.account_kind='bank' AND b.id=p.account_id
      WHERE r.currency=p_currency AND r.received_at>=p_start AND r.received_at<p_end
        AND public.can_access_warehouse(coalesce(c.warehouse_id,b.warehouse_id))
    )
    SELECT to_jsonb(t)||jsonb_build_object(
      'rebatesReceived',received,
      'netProfitBeforeRebates',revenue-expenses-cogs,
      'netProfit',revenue-expenses-cogs+received,
      'grossProfit',revenue-cogs,
      'profitMargin',CASE WHEN revenue>0 THEN round(100*(revenue-cogs)/revenue,2) END,
      'netMarginBeforeRebates',CASE WHEN revenue>0 THEN round(100*(revenue-expenses-cogs)/revenue,2) END,
      'netMargin',CASE WHEN revenue>0 THEN round(100*(revenue-expenses-cogs+received)/revenue,2) END,
      'totalRevenue',revenue,'totalExpenses',expenses)
    FROM totals t CROSS JOIN rebates
  );
END;
$$;

