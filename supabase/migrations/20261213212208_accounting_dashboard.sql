BEGIN;

CREATE FUNCTION public.accounting_treasury_lines(
  p_start timestamptz, p_end timestamptz, p_currency text
) RETURNS TABLE(id uuid, occurred_at timestamptz, account text, channel text,
                reference text, description text, signed_amount numeric)
LANGUAGE sql STABLE SET search_path TO ''
AS $$
  SELECT m.id,m.created_at,c.name::text,'cash',m.related_entity_id::text,
         coalesce(m.related_entity_type,m.reason),
         CASE WHEN m.movement_type='in' THEN m.amount ELSE -m.amount END
  FROM public.cash_movements m JOIN public.cash_registers c ON c.id=m.cash_register_id
  WHERE public.has_rbac_permission('finance.treasury') AND public.can_access_warehouse(c.warehouse_id)
    AND m.currency=p_currency AND m.created_at>=p_start AND m.created_at<p_end
    AND m.movement_type IN ('in','out')
  UNION ALL
  SELECT t.id,coalesce(t.transaction_date,t.created_at),b.account_name,b.account_channel,t.reference,t.description,
         CASE WHEN t.transaction_type='credit' THEN t.amount ELSE -t.amount END
  FROM public.bank_transactions t JOIN public.bank_accounts b ON b.id=t.bank_account_id
  WHERE public.has_rbac_permission('finance.treasury') AND public.has_global_warehouse_access()
    AND t.currency=p_currency AND coalesce(t.transaction_date,t.created_at)>=p_start
    AND coalesce(t.transaction_date,t.created_at)<p_end AND t.transaction_type IN ('credit','debit')
$$;

CREATE FUNCTION public.list_accounting_journal(
  p_start timestamptz, p_end timestamptz, p_currency text, p_offset integer
) RETURNS TABLE(id uuid, occurred_at timestamptz, account text, channel text,
                reference text, description text, signed_amount numeric)
LANGUAGE plpgsql STABLE SET search_path TO ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('finance.treasury')
  THEN RAISE EXCEPTION 'Treasury access denied' USING ERRCODE='42501'; END IF;
  RETURN QUERY SELECT * FROM public.accounting_treasury_lines(p_start,p_end,p_currency) l
    ORDER BY l.occurred_at DESC,l.channel,l.id LIMIT 500 OFFSET greatest(p_offset,0);
END;
$$;

CREATE FUNCTION public.get_accounting_dashboard(
  p_start timestamptz,p_end timestamptz,p_currency text,p_include_position boolean DEFAULT true
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  profit jsonb;
  purchase_total numeric;
  due_total numeric;
  recovery numeric;
  payment_days numeric;
  flow jsonb;
  net numeric;
  open_invoices jsonb;
  balances jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('finance.reports')
    OR NOT public.has_rbac_permission('finance.treasury')
  THEN RAISE EXCEPTION 'Accounting access denied' USING ERRCODE='42501'; END IF;
  IF p_start IS NULL OR p_end IS NULL OR p_start>=p_end OR coalesce(p_currency,'') NOT IN ('CDF','USD')
  THEN RAISE EXCEPTION 'Invalid accounting period' USING ERRCODE='22023'; END IF;

  profit := public.get_report_profit(p_start,p_end,p_currency);
  SELECT coalesce(sum(p.total_amount),0) INTO purchase_total
  FROM public.purchases p
  WHERE p.currency=p_currency AND p.status IS DISTINCT FROM 'cancelled'
    AND p.purchase_date>=p_start AND p.purchase_date<p_end
    AND public.can_access_warehouse(p.warehouse_id);

  WITH cohort AS (
    SELECT i.id,i.invoice_date,greatest(i.total_amount-coalesce((
       SELECT sum(a.amount) FROM (
         SELECT c.amount FROM public.invoice_item_credits c WHERE c.invoice_id=i.id AND c.created_at<p_end
         UNION ALL
         SELECT c.amount FROM public.invoice_delivery_fee_credits c WHERE c.invoice_id=i.id AND c.created_at<p_end
       ) a
    ),0),0) AS bill
    FROM public.invoices i
    WHERE i.currency=p_currency AND i.invoice_date>=p_start AND i.invoice_date<p_end
      AND public.can_access_invoice_site(i.order_id,i.customer_id)
  ), payments_by_invoice AS (
    SELECT i.id,i.invoice_date,i.bill,
      coalesce(max(p.running_paid),0) AS paid,
      min(p.payment_date) FILTER(WHERE p.running_paid>=i.bill) AS paid_at
    FROM cohort i
    LEFT JOIN LATERAL (
      SELECT p.payment_date,
             sum(p.amount) OVER(ORDER BY p.payment_date,p.id ROWS UNBOUNDED PRECEDING) AS running_paid
      FROM public.payments p
      WHERE p.invoice_id=i.id AND p.currency=p_currency AND p.amount>0 AND p.payment_date<p_end
    ) p ON true
    WHERE i.bill>0
    GROUP BY i.id,i.invoice_date,i.bill
  )
  SELECT round(100*sum(least(paid,bill))/nullif(sum(bill),0),2),
         round(avg(greatest(0,(paid_at AT TIME ZONE 'Africa/Kinshasa')::date
              -(invoice_date AT TIME ZONE 'Africa/Kinshasa')::date))
              FILTER(WHERE paid_at IS NOT NULL),1)
    INTO recovery,payment_days FROM payments_by_invoice;

  SELECT coalesce(jsonb_agg(to_jsonb(d) ORDER BY d.day),'[]'),coalesce(sum(d.incoming-d.outgoing),0)
    INTO flow,net
  FROM (
    SELECT (l.occurred_at AT TIME ZONE 'Africa/Kinshasa')::date AS day,
           coalesce(sum(l.signed_amount) FILTER(WHERE l.signed_amount>0),0) AS incoming,
           coalesce(-sum(l.signed_amount) FILTER(WHERE l.signed_amount<0),0) AS outgoing
    FROM public.accounting_treasury_lines(p_start,p_end,p_currency) l
    WHERE l.description IS DISTINCT FROM 'opening_balance'
    GROUP BY 1
  ) d;

  IF p_include_position THEN
    SELECT coalesce(sum(b.outstanding_amount),0) INTO due_total
    FROM public.invoice_open_balances b
    WHERE b.currency=p_currency AND public.can_access_invoice_site(b.order_id,b.customer_id);

    SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r."dueDate",r.id),'[]') INTO open_invoices
    FROM (
      SELECT b.invoice_id AS id,i.invoice_number AS "invoiceNumber",c.company_name AS "customerName",
             c.email AS "customerEmail",b.due_date AS "dueDate",b.currency,b.outstanding_amount AS amount,
             greatest(0,(now() AT TIME ZONE 'Africa/Kinshasa')::date
               -(b.due_date AT TIME ZONE 'Africa/Kinshasa')::date) AS "daysOverdue",
             CASE WHEN b.due_date<now()-interval '60 days' THEN '60-day'
                  WHEN b.due_date<now()-interval '30 days' THEN '30-day' ELSE 'current' END AS status
      FROM public.invoice_open_balances b JOIN public.invoices i ON i.id=b.invoice_id
      LEFT JOIN public.customers c ON c.id=b.customer_id
      WHERE b.currency=p_currency AND public.can_access_invoice_site(b.order_id,b.customer_id)
      ORDER BY b.due_date,b.invoice_id LIMIT 30
    ) r;

    SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.currency,a.channel,a.name),'[]') INTO balances
    FROM (
      SELECT c.id,c.name::text,c.currency::text,'cash'::text AS channel,c.current_balance AS balance
      FROM public.cash_registers c WHERE c.is_active AND public.can_access_warehouse(c.warehouse_id)
      UNION ALL
      SELECT b.id,b.account_name,b.currency,b.account_channel,b.current_balance
      FROM public.bank_accounts b WHERE b.is_active AND public.has_global_warehouse_access()
    ) a;
  END IF;
  RETURN profit||jsonb_build_object(
    'purchases',purchase_total,'expensesAndPurchases',purchase_total+(profit->>'totalExpenses')::numeric,
    'receivables',due_total,'openInvoices',open_invoices,'accounts',balances,
    'recoveryRate',recovery,'paymentDays',payment_days,'flow',flow,'netCashFlow',net);
END;
$$;

REVOKE ALL ON FUNCTION public.accounting_treasury_lines(timestamptz,timestamptz,text),
  public.list_accounting_journal(timestamptz,timestamptz,text,integer),
  public.get_accounting_dashboard(timestamptz,timestamptz,text,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_treasury_lines(timestamptz,timestamptz,text),
  public.list_accounting_journal(timestamptz,timestamptz,text,integer),
  public.get_accounting_dashboard(timestamptz,timestamptz,text,boolean) TO authenticated;

COMMIT;
