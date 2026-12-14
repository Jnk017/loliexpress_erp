BEGIN;

INSERT INTO public.permissions(code) VALUES ('treasury.accounts.open');
INSERT INTO public.role_permissions(role_code, permission_code)
VALUES ('admin','treasury.accounts.open'),('comptable','treasury.accounts.open');

ALTER TABLE public.cash_registers ADD COLUMN is_global boolean NOT NULL DEFAULT false
  CHECK (NOT is_global OR warehouse_id IS NULL);
ALTER TABLE public.bank_accounts ADD COLUMN warehouse_id uuid
  REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
CREATE INDEX bank_accounts_warehouse_idx ON public.bank_accounts(warehouse_id);

ALTER TABLE public.forex_cash_requests ADD COLUMN warehouse_id uuid
  REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
CREATE FUNCTION public.capture_forex_warehouse()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $$
BEGIN
  NEW.warehouse_id := public.assigned_warehouse();
  RETURN NEW;
END;
$$;
CREATE TRIGGER capture_forex_warehouse BEFORE INSERT ON public.forex_cash_requests
FOR EACH ROW EXECUTE FUNCTION public.capture_forex_warehouse();
REVOKE ALL ON FUNCTION public.capture_forex_warehouse() FROM PUBLIC,anon,authenticated;

CREATE POLICY bank_accounts_site_guard ON public.bank_accounts AS RESTRICTIVE
FOR ALL TO authenticated
USING (public.can_access_warehouse(warehouse_id))
WITH CHECK (public.can_access_warehouse(warehouse_id));
CREATE POLICY bank_transactions_site_guard ON public.bank_transactions AS RESTRICTIVE
FOR ALL TO authenticated
USING (EXISTS (SELECT FROM public.bank_accounts b WHERE b.id=bank_account_id))
WITH CHECK (EXISTS (SELECT FROM public.bank_accounts b WHERE b.id=bank_account_id));

CREATE OR REPLACE FUNCTION public.enforce_warehouse_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    site uuid;
BEGIN
    IF actor IS NULL THEN
        IF coalesce(auth.role(),'') IN ('anon','authenticated') THEN
            RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
        END IF;
        IF TG_OP='DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME IN ('inventory_stock','stock_movements') AND TG_OP <> 'DELETE' THEN
        IF EXISTS (
            SELECT FROM public.stock_transfer_write_context c
            WHERE c.transaction_id=pg_current_xact_id() AND c.actor_id=actor
              AND c.product_id=NEW.product_id AND c.warehouse_id=NEW.warehouse_id
        ) THEN
            IF TG_TABLE_NAME='inventory_stock' THEN
                IF TG_OP='INSERT' OR (OLD.product_id=NEW.product_id AND OLD.warehouse_id=NEW.warehouse_id) THEN
                    RETURN NEW;
                END IF;
            ELSIF TG_OP='INSERT' AND NEW.reference_type='warehouse_transfer' AND NEW.quantity>0 THEN
                RETURN NEW;
            END IF;
        END IF;
    END IF;

    IF TG_OP <> 'INSERT' AND NOT public.can_access_warehouse(OLD.warehouse_id) THEN
        -- B2B contact writes preserve the currently linked company's site.
        IF TG_TABLE_NAME <> 'customers' OR TG_OP <> 'UPDATE' THEN
            RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
        END IF;
        IF NOT public.can_access_customer_site(OLD.id,OLD.warehouse_id)
            OR NEW.warehouse_id IS DISTINCT FROM OLD.warehouse_id THEN
            RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP='DELETE' THEN RETURN OLD; END IF;
    IF TG_OP='UPDATE' AND TG_TABLE_NAME IN ('sales_orders','purchases')
       AND OLD.warehouse_id IS NOT NULL AND NEW.warehouse_id IS DISTINCT FROM OLD.warehouse_id THEN
        RAISE EXCEPTION 'Historical warehouse cannot be changed' USING ERRCODE='22023';
    END IF;
    IF TG_OP='INSERT' AND TG_TABLE_NAME='sales_orders' THEN
        SELECT c.warehouse_id INTO site FROM public.customers c WHERE c.id=NEW.customer_id;
        IF NEW.warehouse_id IS NOT NULL AND site IS NOT NULL AND NEW.warehouse_id<>site THEN
            RAISE EXCEPTION 'Order and customer warehouse differ' USING ERRCODE='22023';
        END IF;
        NEW.warehouse_id := coalesce(NEW.warehouse_id,site);
    END IF;
    IF TG_OP='INSERT' AND TG_TABLE_NAME='cash_registers' THEN
        IF NEW.is_global THEN
            IF NEW.warehouse_id IS NOT NULL OR NOT public.has_rbac_permission('treasury.accounts.open') THEN
                RAISE EXCEPTION 'Global account denied' USING ERRCODE='42501';
            END IF;
            RETURN NEW;
        END IF;
    END IF;
    IF TG_OP='INSERT' AND TG_TABLE_NAME IN ('sales_orders','purchases','cash_registers','customers') THEN
        NEW.warehouse_id := coalesce(NEW.warehouse_id,public.assigned_warehouse());
        IF NEW.warehouse_id IS NULL THEN
            RAISE EXCEPTION 'Warehouse required' USING ERRCODE='22023';
        END IF;
    END IF;
    IF NOT public.can_access_warehouse(NEW.warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.open_treasury_account(
  p_request_id uuid, p_method text, p_name text, p_provider text,
  p_currency text, p_opening numeric, p_warehouse_id uuid, p_global boolean
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
  kind text;
  details jsonb;
  previous jsonb;
BEGIN
  IF NOT public.has_rbac_permission('treasury.accounts.open') THEN
    RAISE EXCEPTION 'Treasury account creation requires authorization' USING ERRCODE='42501';
  END IF;
  IF p_request_id IS NULL OR p_method IS NULL
    OR p_method NOT IN ('cash','mobile_money','bank_transfer')
    OR coalesce(length(btrim(p_name)),0) NOT BETWEEN 1 AND 100
    OR (p_method<>'cash' AND coalesce(length(btrim(p_provider)),0) NOT BETWEEN 1 AND 100)
    OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
    OR p_opening IS NULL OR p_opening::text IN ('NaN','Infinity','-Infinity')
    OR p_opening<0 OR p_opening<>round(p_opening,2) OR p_opening>=10000000000000000 THEN
    RAISE EXCEPTION 'Invalid treasury account or opening balance' USING ERRCODE='22023';
  END IF;

  IF p_global IS NULL OR p_global IS DISTINCT FROM (p_warehouse_id IS NULL) THEN
    RAISE EXCEPTION 'Select a warehouse or explicitly choose a global account' USING ERRCODE='22023';
  END IF;
  IF NOT p_global AND NOT EXISTS (SELECT FROM public.warehouse_locations w
      WHERE w.id=p_warehouse_id AND w.is_active AND public.can_access_warehouse(w.id)) THEN
    RAISE EXCEPTION 'Warehouse unavailable' USING ERRCODE='42501';
  END IF;

  kind := CASE WHEN p_method='cash' THEN 'cash' ELSE 'bank' END;
  details := jsonb_build_object('event','treasury_account_opened','method',p_method,
    'name',btrim(p_name),'provider',CASE WHEN kind='bank' THEN btrim(p_provider) END,
    'currency',p_currency,'opening_balance',p_opening,'actor',auth.uid(),'warehouse_id',p_warehouse_id,'global',p_global);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text, 22));
  SELECT new_values INTO previous FROM public.audit_logs
    WHERE record_id=p_request_id AND new_values->>'event'='treasury_account_opened';
  IF FOUND THEN
    IF previous IS DISTINCT FROM details THEN
      RAISE EXCEPTION 'Account request already used with different data' USING ERRCODE='22023';
    END IF;
    RETURN p_request_id;
  END IF;

  IF kind='cash' THEN
    INSERT INTO public.cash_registers(id,name,currency,opening_balance,current_balance,warehouse_id,is_global)
      VALUES (p_request_id,btrim(p_name),p_currency,p_opening,0,p_warehouse_id,p_global);
  ELSE
    INSERT INTO public.bank_accounts(id,account_name,bank_name,currency,current_balance,account_channel,warehouse_id)
      VALUES (p_request_id,btrim(p_name),btrim(p_provider),p_currency,0,p_method,p_warehouse_id);
  END IF;
  IF p_opening>0 THEN
    PERFORM public.post_operational_treasury('opening_balance',p_request_id,p_request_id,
      kind,p_request_id,p_currency,p_opening);
  END IF;
  INSERT INTO public.audit_logs(table_name,record_id,action_type,new_values,user_id)
    VALUES (CASE WHEN kind='cash' THEN 'cash_registers' ELSE 'bank_accounts' END,
      p_request_id,'insert',details,auth.uid());
  RETURN p_request_id;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.open_treasury_account(
  p_request_id uuid, p_method text, p_name text, p_provider text,
  p_currency text, p_opening numeric
)
RETURNS uuid LANGUAGE sql SECURITY INVOKER SET search_path TO ''
AS $$
  SELECT public.open_treasury_account(p_request_id,p_method,p_name,p_provider,
    p_currency,p_opening,public.assigned_warehouse(),false)
$$;

CREATE OR REPLACE FUNCTION public.list_expense_payment_accounts(p_expense_id uuid)
RETURNS TABLE (
  kind text, id uuid, name text, currency text, balance numeric,
  rate numeric, payment_amount numeric
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  e public.expenses;
  finance boolean := public.has_rbac_permission('finance.expenses.pay');
  buyer numeric;
  seller numeric;
BEGIN
  SELECT * INTO e FROM public.expenses WHERE expenses.id=p_expense_id;
  IF auth.uid() IS NULL OR (NOT finance AND NOT public.can_cashier_pay_expense(e.id)) THEN
    RAISE EXCEPTION 'Expense payment denied' USING ERRCODE='42501';
  END IF;
  IF e.id IS NULL OR coalesce(e.status,'') NOT IN ('pending_payment','approved') OR e.approved_by IS NULL
    OR coalesce(e.currency,'') NOT IN ('USD','CDF') OR e.amount IS NULL OR e.amount <= 0 THEN
    RAISE EXCEPTION 'Approved unpaid expense required' USING ERRCODE='22023';
  END IF;

  SELECT x.buyer_rate,x.seller_rate INTO buyer,seller
  FROM public.exchange_rates x WHERE x.currency_pair='USD/CDF' AND x.effective_at<=now()
  ORDER BY x.effective_at DESC,x.id DESC LIMIT 1;
  RETURN QUERY
    WITH accounts AS (
      SELECT 'cash'::text AS account_kind, c.id, c.name::text AS account_name,
          c.currency,c.current_balance
        FROM public.cash_registers c
        WHERE c.is_active AND c.delivery_driver_id IS NULL
          AND public.can_access_warehouse(c.warehouse_id)
          AND (c.warehouse_id=e.warehouse_id OR (finance AND c.warehouse_id IS NULL AND public.has_cross_site_visibility()))
      UNION ALL
      SELECT 'bank'::text,b.id,b.account_name::text,b.currency,b.current_balance
        FROM public.bank_accounts b WHERE b.is_active AND finance AND public.can_access_warehouse(b.warehouse_id)
          AND (b.warehouse_id=e.warehouse_id OR (b.warehouse_id IS NULL AND public.has_cross_site_visibility()))
    ), quoted AS (
      SELECT a.*, CASE WHEN a.currency=e.currency THEN NULL
             WHEN e.currency='USD' THEN seller ELSE buyer END AS applied_rate
        FROM accounts a WHERE a.currency IN ('USD','CDF')
    )
    SELECT q.account_kind,q.id,q.account_name,q.currency,q.current_balance,q.applied_rate,
      CASE WHEN q.currency=e.currency THEN e.amount
           WHEN q.applied_rate>0 AND q.applied_rate<'Infinity'::numeric THEN
             round(CASE WHEN e.currency='USD' THEN e.amount*q.applied_rate
                        ELSE e.amount/q.applied_rate END,2)
      END
    FROM quoted q ORDER BY (q.currency=e.currency) DESC,q.account_kind,q.account_name,q.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.post_operational_treasury(
  p_type text, p_source_id uuid, p_operation_id uuid, p_kind text, p_account_id uuid,
  p_currency text, p_signed_amount numeric
)
RETURNS void LANGUAGE plpgsql SET search_path = ''
AS $fn$
DECLARE account_site uuid;
        operation_site uuid;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('cash','bank') OR p_account_id IS NULL
    OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD') THEN
    RAISE EXCEPTION 'Select an active account in the transaction currency' USING ERRCODE='22023';
  END IF;
  INSERT INTO public.operational_treasury_postings
    VALUES (p_type,p_source_id,p_operation_id,p_kind,p_account_id,p_currency,p_signed_amount)
    ON CONFLICT (source_type,source_id) DO NOTHING;
  IF NOT FOUND THEN
    IF NOT EXISTS (
      SELECT FROM public.operational_treasury_postings
      WHERE source_type=p_type AND source_id=p_source_id AND operation_id=p_operation_id
        AND account_kind=p_kind AND account_id=p_account_id AND currency=p_currency
        AND signed_amount=p_signed_amount
    ) THEN
      RAISE EXCEPTION 'Payment already posted to another account' USING ERRCODE='22023';
    END IF;
    RETURN;
  END IF;

  IF p_kind='cash' THEN
    SELECT c.warehouse_id INTO account_site FROM public.cash_registers c WHERE c.id=p_account_id FOR UPDATE;
  ELSE
    SELECT b.warehouse_id INTO account_site FROM public.bank_accounts b WHERE b.id=p_account_id FOR UPDATE;
  END IF;
  IF NOT FOUND OR NOT public.can_access_warehouse(account_site) THEN
    RAISE EXCEPTION 'Treasury account outside authorized warehouses' USING ERRCODE='42501';
  END IF;

  CASE p_type
    WHEN 'customer_payment' THEN
      SELECT coalesce(o.warehouse_id,c.warehouse_id) INTO operation_site
      FROM public.payments p JOIN public.invoices i ON i.id=p.invoice_id
      LEFT JOIN public.sales_orders o ON o.id=i.order_id
      LEFT JOIN public.customers c ON c.id=i.customer_id WHERE p.id=p_source_id;
    WHEN 'supplier_payment' THEN
      SELECT purchase.warehouse_id INTO operation_site
      FROM public.supplier_bill_payments p JOIN public.supplier_bills b ON b.id=p.bill_id
      LEFT JOIN public.purchases purchase ON purchase.id=b.purchase_id WHERE p.id=p_source_id;
    WHEN 'expense' THEN
      SELECT e.warehouse_id INTO operation_site FROM public.expenses e WHERE e.id=p_source_id;
    WHEN 'forex_usd','forex_cdf' THEN
      SELECT f.warehouse_id INTO operation_site FROM public.forex_cash_requests f WHERE f.id=p_source_id;
    ELSE
      operation_site := account_site;
  END CASE;
  IF account_site IS NOT NULL AND operation_site IS NOT NULL AND operation_site<>account_site THEN
    RAISE EXCEPTION 'Treasury account and operation warehouse differ' USING ERRCODE='42501';
  END IF;

  IF p_kind='cash' THEN
    UPDATE public.cash_registers SET current_balance=current_balance+p_signed_amount
      WHERE id=p_account_id AND currency=p_currency AND is_active
        AND current_balance+p_signed_amount >= 0;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Cash register unavailable or insufficient balance' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.cash_movements
      (cash_register_id,movement_type,amount,currency,reason,related_entity_type,related_entity_id,created_by)
      VALUES (p_account_id,CASE WHEN p_signed_amount>0 THEN 'in' ELSE 'out' END,
        abs(p_signed_amount),p_currency,p_type,p_type,p_source_id,auth.uid());
  ELSE
    UPDATE public.bank_accounts SET current_balance=current_balance+p_signed_amount
      WHERE id=p_account_id AND currency=p_currency AND is_active
        AND current_balance+p_signed_amount >= 0;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Bank account unavailable or insufficient balance' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.bank_transactions
      (bank_account_id,transaction_type,amount,currency,reference,description,created_by)
      VALUES (p_account_id,CASE WHEN p_signed_amount>0 THEN 'credit' ELSE 'debit' END,
        abs(p_signed_amount),p_currency,p_source_id::text,p_type,auth.uid());
  END IF;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.accounting_treasury_lines(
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
  WHERE public.has_rbac_permission('finance.treasury') AND public.can_access_warehouse(b.warehouse_id)
    AND t.currency=p_currency AND coalesce(t.transaction_date,t.created_at)>=p_start
    AND coalesce(t.transaction_date,t.created_at)<p_end AND t.transaction_type IN ('credit','debit')
$$;

CREATE OR REPLACE FUNCTION public.get_accounting_dashboard(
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
      FROM public.bank_accounts b WHERE b.is_active AND public.can_access_warehouse(b.warehouse_id)
    ) a;
  END IF;
  RETURN profit||jsonb_build_object(
    'purchases',purchase_total,'expensesAndPurchases',purchase_total+(profit->>'totalExpenses')::numeric,
    'receivables',due_total,'openInvoices',open_invoices,'accounts',balances,
    'recoveryRate',recovery,'paymentDays',payment_days,'flow',flow,'netCashFlow',net);
END;
$$;

REVOKE ALL ON FUNCTION public.open_treasury_account(uuid,text,text,text,text,numeric,uuid,boolean)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.open_treasury_account(uuid,text,text,text,text,numeric,uuid,boolean)
  TO authenticated;
CREATE FUNCTION public.list_document_payment_accounts(
  p_document_kind text,p_document_id uuid,p_currency text
) RETURNS TABLE(id uuid,name text,current_balance numeric,account_channel text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE site uuid;
BEGIN
  IF p_document_kind='invoice' AND (
      public.has_rbac_permission('invoices.manage') OR public.has_rbac_permission('invoices.issue_order')) THEN
    SELECT coalesce(o.warehouse_id,c.warehouse_id) INTO site FROM public.invoices i
    LEFT JOIN public.sales_orders o ON o.id=i.order_id
    LEFT JOIN public.customers c ON c.id=i.customer_id
    WHERE i.id=p_document_id AND public.can_access_invoice_site(i.order_id,i.customer_id);
  ELSIF p_document_kind='supplier_bill' AND public.has_rbac_permission('purchases.settle') THEN
    SELECT p.warehouse_id INTO site FROM public.supplier_bills b
    JOIN public.purchases p ON p.id=b.purchase_id
    WHERE b.id=p_document_id AND public.can_access_warehouse(p.warehouse_id);
  ELSE
    RAISE EXCEPTION 'Document payment denied' USING ERRCODE='42501';
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Document payment denied' USING ERRCODE='42501'; END IF;
  RETURN QUERY
    SELECT c.id,c.name::text,c.current_balance,'cash'::text FROM public.cash_registers c
    WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.currency=p_currency
      AND (c.warehouse_id=site OR (c.warehouse_id IS NULL AND public.has_cross_site_visibility()))
    UNION ALL
    SELECT b.id,b.account_name,b.current_balance,b.account_channel FROM public.bank_accounts b
    WHERE b.is_active AND b.currency=p_currency AND public.has_rbac_permission('finance.treasury')
      AND (b.warehouse_id=site OR (b.warehouse_id IS NULL AND public.has_cross_site_visibility()))
    ORDER BY 2,1;
END;
$$;
REVOKE ALL ON FUNCTION public.list_document_payment_accounts(text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_document_payment_accounts(text,uuid,text) TO authenticated;

COMMIT;
