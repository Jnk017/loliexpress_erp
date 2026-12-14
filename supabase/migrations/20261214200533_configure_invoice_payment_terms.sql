BEGIN;
CREATE TABLE public.invoice_payment_settings (
  singleton boolean PRIMARY KEY CHECK (singleton),
  enabled_modes text[] NOT NULL CHECK (
    cardinality(enabled_modes) BETWEEN 1 AND 3
    AND enabled_modes <@ ARRAY['cash','delivery','term']
    AND array_position(enabled_modes,NULL) IS NULL),
  allowed_days integer[] NOT NULL CHECK (
    cardinality(allowed_days) BETWEEN 1 AND 90
    AND array_position(allowed_days,NULL) IS NULL
    AND 1 <= ALL(allowed_days) AND 365 >= ALL(allowed_days)),
  default_mode text NOT NULL CHECK (default_mode=ANY(enabled_modes)),
  default_days integer NOT NULL CHECK (default_days=ANY(allowed_days)),
  terms jsonb NOT NULL CHECK (
    jsonb_typeof(terms)='object' AND terms ?& ARRAY['cash','delivery','term']
    AND jsonb_typeof(terms->'cash')='string' AND length(terms->>'cash')<=4000
    AND jsonb_typeof(terms->'delivery')='string' AND length(terms->>'delivery')<=4000
    AND jsonb_typeof(terms->'term')='string' AND length(terms->>'term')<=4000)
);
ALTER TABLE public.invoice_payment_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.invoice_payment_settings FROM PUBLIC,anon,authenticated;
GRANT SELECT,UPDATE ON public.invoice_payment_settings TO authenticated;
CREATE POLICY payment_settings_read ON public.invoice_payment_settings FOR SELECT TO authenticated
  USING (public.has_rbac_permission('invoices.issue_order') OR
     public.has_rbac_permission('invoices.manage') OR public.has_rbac_permission('settings.manage'));
CREATE POLICY payment_settings_update ON public.invoice_payment_settings FOR UPDATE TO authenticated
  USING (public.has_rbac_permission('settings.manage'))
  WITH CHECK (public.has_rbac_permission('settings.manage'));
INSERT INTO public.invoice_payment_settings VALUES
 (true,ARRAY['cash','delivery','term'],ARRAY[15,30,45,60,90],'term',30,
 '{"cash":"Paiement comptant à la facturation.","delivery":"Paiement à la remise de la marchandise.","term":"Pénalités de retard applicables selon les conditions générales de vente."}');
ALTER TABLE public.invoices
 ADD COLUMN payment_mode text CHECK (payment_mode IN ('cash','delivery','term')),
 ADD COLUMN payment_delay_days integer CHECK (payment_delay_days BETWEEN 0 AND 365),
 ADD COLUMN payment_delivery_date date,
 ADD COLUMN payment_terms text;

CREATE OR REPLACE FUNCTION public.issue_manual_invoice(
  p_request_id uuid, p_customer_id uuid, p_currency text, p_payload jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  actor uuid := auth.uid();
  saved public.manual_invoice_details;
  invoice public.invoices;
  lines jsonb;
  subtotal numeric;
  fee numeric := (p_payload->>'delivery_fee')::numeric;
  issue_day date := (p_payload->>'issue_date')::date;
  due_day date := (p_payload->>'due_date')::date;
  immediate text := p_payload->>'payment_condition';
  home_delivery boolean := (p_payload->>'home_delivery')::boolean;
  rate numeric;
  mode text := p_payload->>'payment_mode';
  delay_days integer := (p_payload->>'payment_days')::integer;
  delivery_day date := (p_payload->>'delivery_date')::date;
  config public.invoice_payment_settings%ROWTYPE;
  terms text := p_payload->>'terms';
  request jsonb := jsonb_build_object('customer_id',p_customer_id,'currency',p_currency,'form',p_payload);
BEGIN
  IF actor IS NULL OR NOT (public.has_rbac_permission('invoices.issue_order') OR public.has_rbac_permission('invoices.manage')) THEN
    RAISE EXCEPTION 'Manual invoice denied' USING ERRCODE = '42501';
  END IF;
  PERFORM 1 FROM public.customers c WHERE c.id=p_customer_id AND c.is_active
    AND public.can_access_customer_site(c.id,c.warehouse_id) FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE = '42501'; END IF;
  IF p_request_id IS NULL OR fee IS NULL OR fee < 0 OR fee > 9999999999.99 OR fee <> round(fee,2)
    OR home_delivery IS NULL OR (NOT home_delivery AND fee <> 0)
    OR issue_day IS NULL OR (mode IS NULL AND (due_day IS NULL OR due_day < issue_day))
    OR issue_day > (now() AT TIME ZONE 'Africa/Kinshasa')::date
    OR (mode IS NULL AND immediate IS NOT NULL AND (immediate NOT IN ('Comptant','Cash à la livraison') OR due_day <> issue_day))
    OR length(coalesce(p_payload->>'notes','')) > 4000
    OR length(coalesce(p_payload->>'terms','')) > 4000
    OR length(coalesce(p_payload->>'payment_method','')) > 80
  THEN RAISE EXCEPTION 'Invalid invoice dates, terms or delivery fee' USING ERRCODE = '22023'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text, 931));
  SELECT * INTO saved FROM public.manual_invoice_details WHERE invoice_id=p_request_id;
  IF FOUND THEN
    IF saved.issued_by <> actor OR saved.payload IS DISTINCT FROM request THEN
      RAISE EXCEPTION 'Invoice request already used' USING ERRCODE = '22023';
    END IF;
    RETURN saved.snapshot;
  END IF;

  IF mode IS NULL THEN
    mode := CASE immediate WHEN 'Comptant' THEN 'cash'
      WHEN 'Cash à la livraison' THEN 'delivery' ELSE 'term' END;
    delay_days := due_day-issue_day;
    IF mode='delivery' THEN delivery_day := due_day; END IF;
  END IF;
  SELECT * INTO STRICT config FROM public.invoice_payment_settings WHERE singleton;
  IF NOT (mode=ANY(config.enabled_modes)) THEN
    RAISE EXCEPTION 'Payment mode is unavailable' USING ERRCODE='22023';
  END IF;
  CASE mode
    WHEN 'cash' THEN
      immediate := 'Comptant';
      delay_days := 0;
      delivery_day := NULL;
      due_day := issue_day;
    WHEN 'delivery' THEN
      IF delivery_day IS NULL OR delivery_day<issue_day THEN
        RAISE EXCEPTION 'A valid delivery date is required' USING ERRCODE='22023';
      END IF;
      immediate := 'Cash à la livraison';
      delay_days := 0;
      due_day := delivery_day;
    WHEN 'term' THEN
      IF delay_days IS NULL OR NOT (delay_days=ANY(config.allowed_days)) THEN
        RAISE EXCEPTION 'Payment delay is unavailable' USING ERRCODE='22023';
      END IF;
      immediate := NULL;
      delivery_day := NULL;
      due_day := issue_day+delay_days;
  END CASE;
  terms := config.terms->>mode;

  lines := public.quote_manual_invoice_lines(p_customer_id,p_currency,p_payload->'items');
  SELECT sum((line->>'line_total')::numeric) INTO subtotal FROM jsonb_array_elements(lines) AS line;
  IF subtotal + fee <= 0 OR subtotal + fee > 9999999999.99
     OR subtotal + fee IS DISTINCT FROM (p_payload->>'expected_total')::numeric
  THEN RAISE EXCEPTION 'Invoice total changed' USING ERRCODE = '22023'; END IF;
  IF p_currency='USD' THEN
    SELECT e.rate INTO rate FROM public.exchange_rates e
    WHERE e.currency_pair='USD/CDF' AND e.effective_at <= now()
      AND e.rate > 0 AND e.rate::text NOT IN ('NaN','Infinity','-Infinity');
    IF rate IS NULL THEN RAISE EXCEPTION 'No configured USD/CDF rate' USING ERRCODE = '22023'; END IF;
  END IF;

  INSERT INTO public.invoices (
    id, customer_id, invoice_date, due_date, subtotal, tax_amount, discount_amount,
    home_delivery, delivery_fee, total_amount, amount_paid, payment_status, notes,
    currency, exchange_rate, payment_condition, created_at, payment_mode, payment_delay_days, payment_delivery_date, payment_terms
  ) VALUES (
    p_request_id, p_customer_id, issue_day::timestamp AT TIME ZONE 'Africa/Kinshasa',
    due_day::timestamp AT TIME ZONE 'Africa/Kinshasa', subtotal, 0, 0,
    home_delivery, fee, subtotal + fee, 0, 'pending', p_payload->>'notes',
    p_currency, coalesce(rate,1), immediate, now(), mode, delay_days, delivery_day, terms
  ) RETURNING * INTO invoice;

  INSERT INTO public.manual_invoice_details (invoice_id,issued_by,payload,snapshot)
  VALUES (invoice.id,actor,request,jsonb_build_object(
    'invoice',to_jsonb(invoice),
    'lines',lines,
    'terms',terms,
    'payment_method',p_payload->>'payment_method'
  )) RETURNING * INTO saved;
  RETURN saved.snapshot;
END;
$$;
CREATE FUNCTION public.issue_order_invoice_with_payment_mode(
 p_order_id uuid,p_home_delivery boolean,p_delivery_fee numeric,
 p_payment_mode text,p_payment_days integer
) RETURNS public.invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  settings public.invoice_payment_settings%ROWTYPE;
  invoice public.invoices%ROWTYPE;
  issue_day date := (now() AT TIME ZONE 'Africa/Kinshasa')::date;
  due_day date;
  delivery_day date;
  delay_days integer := CASE WHEN p_payment_mode='term' THEN p_payment_days ELSE 0 END;
BEGIN
  IF NOT public.has_rbac_permission('invoices.issue_order') THEN
    RAISE EXCEPTION 'Invoice issuance denied' USING ERRCODE='42501';
  END IF;
  PERFORM 1 FROM public.sales_orders o
    WHERE o.id=p_order_id AND public.can_access_warehouse(o.warehouse_id) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order outside warehouse scope' USING ERRCODE='42501'; END IF;
  SELECT * INTO invoice FROM public.invoices WHERE order_id=p_order_id;
  IF FOUND THEN
    IF invoice.payment_mode IS DISTINCT FROM p_payment_mode OR
       invoice.payment_delay_days IS DISTINCT FROM delay_days THEN
      RAISE EXCEPTION 'Invoice already has different payment terms' USING ERRCODE='22023';
    END IF;
    RETURN public.issue_order_invoice(p_order_id,invoice.due_date,p_home_delivery,p_delivery_fee);
  END IF;

  SELECT * INTO STRICT settings FROM public.invoice_payment_settings WHERE singleton;
  IF p_payment_mode IS NULL OR NOT (p_payment_mode=ANY(settings.enabled_modes)) THEN
    RAISE EXCEPTION 'Payment mode unavailable' USING ERRCODE='22023';
  END IF;
  CASE p_payment_mode
    WHEN 'term' THEN
      IF delay_days IS NULL OR NOT (delay_days=ANY(settings.allowed_days)) THEN
        RAISE EXCEPTION 'Payment delay unavailable' USING ERRCODE='22023';
      END IF;
      due_day := issue_day+delay_days;
    WHEN 'cash' THEN due_day := issue_day;
    WHEN 'delivery' THEN
      SELECT coalesce(route.route_date,(d.estimated_time AT TIME ZONE 'Africa/Kinshasa')::date)
      INTO delivery_day FROM public.deliveries d
      LEFT JOIN public.delivery_routes route ON route.id=d.route_id
      WHERE d.order_id=p_order_id
        AND coalesce(route.route_date,(d.estimated_time AT TIME ZONE 'Africa/Kinshasa')::date) IS NOT NULL
      ORDER BY d.created_at DESC,d.id LIMIT 1;
      IF delivery_day IS NULL OR delivery_day<issue_day THEN
        RAISE EXCEPTION 'Schedule the delivery before issuing a COD invoice' USING ERRCODE='22023';
      END IF;
      due_day := delivery_day;
  END CASE;

  invoice := public.issue_order_invoice(p_order_id,
    due_day::timestamp AT TIME ZONE 'Africa/Kinshasa',p_home_delivery,p_delivery_fee);
  UPDATE public.invoices SET payment_mode=p_payment_mode, payment_delay_days=delay_days,
    payment_delivery_date=delivery_day, payment_terms=settings.terms->>p_payment_mode,
    payment_condition=CASE p_payment_mode WHEN 'cash' THEN 'Comptant'
      WHEN 'delivery' THEN 'Cash à la livraison' END
  WHERE id=invoice.id RETURNING * INTO STRICT invoice;
  RETURN invoice;
END;
$$;
REVOKE ALL ON FUNCTION public.issue_order_invoice_with_payment_mode(uuid,boolean,numeric,text,integer)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.issue_order_invoice_with_payment_mode(uuid,boolean,numeric,text,integer)
  TO authenticated;

COMMIT;
