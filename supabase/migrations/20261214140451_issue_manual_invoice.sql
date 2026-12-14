BEGIN;

CREATE TABLE public.manual_invoice_details (
  invoice_id uuid PRIMARY KEY REFERENCES public.invoices(id) ON DELETE RESTRICT,
  issued_by uuid NOT NULL,
  payload jsonb NOT NULL,
  snapshot jsonb NOT NULL
);
ALTER TABLE public.manual_invoice_details ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.manual_invoice_details FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.quote_manual_invoice_lines(
  p_customer_id uuid, p_currency text, p_items jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  item jsonb;
  product record;
  quantity integer;
  unit text;
  factor integer;
  price numeric;
  rate numeric;
  lines jsonb := '[]';
BEGIN
  IF auth.uid() IS NULL OR NOT (public.has_rbac_permission('invoices.issue_order') OR public.has_rbac_permission('invoices.manage'))
    OR NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = p_customer_id
                   AND c.is_active AND public.can_access_customer_site(c.id,c.warehouse_id))
  THEN RAISE EXCEPTION 'Manual invoice denied' USING ERRCODE = '42501'; END IF;
  IF p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
    OR jsonb_typeof(p_items) IS DISTINCT FROM 'array'
  THEN RAISE EXCEPTION 'Invalid invoice currency or lines' USING ERRCODE = '22023'; END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 500
  THEN RAISE EXCEPTION 'Invalid invoice line count' USING ERRCODE = '22023'; END IF;
  SELECT e.rate INTO rate FROM public.exchange_rates e
  WHERE e.currency_pair = 'USD/CDF' AND e.effective_at <= now()
    AND e.rate > 0 AND e.rate::text NOT IN ('NaN','Infinity','-Infinity');

  FOR item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    quantity := (item->>'quantity')::integer;
    unit := btrim(item->>'unit');
    IF quantity IS NULL OR quantity NOT BETWEEN 1 AND 100000
      OR unit IS NULL OR length(unit) NOT BETWEEN 1 AND 48
    THEN RAISE EXCEPTION 'Invalid invoice quantity or unit' USING ERRCODE = '22023'; END IF;
    SELECT p.id, p.name, coalesce(p.unit_of_measure,'pièce') AS base_unit, p.inventory_packaging,
           coalesce(cp.unit_price,p.unit_price) AS price,
           coalesce(cp.currency,p.currency) AS currency
      INTO product
    FROM public.products p
    LEFT JOIN public.customer_product_prices cp ON cp.product_id=p.id AND cp.customer_id=p_customer_id
    WHERE p.id=(item->>'product_id')::uuid AND p.is_active;
    IF NOT FOUND OR product.price IS NULL OR product.price < 0 OR
       product.price::text IN ('NaN','Infinity','-Infinity') OR
       product.currency IS NULL OR product.currency NOT IN ('CDF','USD')
    THEN RAISE EXCEPTION 'Product price unavailable' USING ERRCODE = '22023'; END IF;
    IF unit = product.base_unit THEN
      factor := 1;
    ELSIF product.inventory_packaging->>'base_unit' = product.base_unit THEN
      factor := (product.inventory_packaging->'packages'->>unit)::integer;
    ELSE
      factor := NULL;
    END IF;
    IF factor IS NULL OR factor < 1 OR quantity::bigint * factor > 100000
    THEN RAISE EXCEPTION 'Invalid invoice packaging' USING ERRCODE = '22023'; END IF;
    price := product.price;
    IF product.currency <> p_currency THEN
      IF rate IS NULL THEN RAISE EXCEPTION 'No configured USD/CDF rate' USING ERRCODE = '22023'; END IF;
      price := round(CASE WHEN p_currency='USD' THEN price/rate ELSE price*rate END,2);
    END IF;
    price := round(price * factor,2);
    IF item ? 'unit_price' AND (item->>'unit_price')::numeric IS DISTINCT FROM price
    THEN RAISE EXCEPTION 'Invoice price changed' USING ERRCODE = '22023'; END IF;
    lines := lines || jsonb_build_array(jsonb_build_object(
      'product_id', product.id, 'product_name', product.name, 'quantity', quantity,
      'unit', unit, 'base_quantity', quantity * factor, 'unit_price', price,
      'line_total', round(price * quantity,2)
    ));
  END LOOP;
  RETURN lines;
END;
$$;

CREATE FUNCTION public.issue_manual_invoice(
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
    OR issue_day IS NULL OR due_day IS NULL OR due_day < issue_day
    OR issue_day > (now() AT TIME ZONE 'Africa/Kinshasa')::date
    OR (immediate IS NOT NULL AND (immediate NOT IN ('Comptant','Cash à la livraison') OR due_day <> issue_day))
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
    currency, exchange_rate, payment_condition, created_at
  ) VALUES (
    p_request_id, p_customer_id, issue_day::timestamp AT TIME ZONE 'Africa/Kinshasa',
    due_day::timestamp AT TIME ZONE 'Africa/Kinshasa', subtotal, 0, 0,
    home_delivery, fee, subtotal + fee, 0, 'pending', p_payload->>'notes',
    p_currency, coalesce(rate,1), immediate, now()
  ) RETURNING * INTO invoice;

  INSERT INTO public.manual_invoice_details (invoice_id,issued_by,payload,snapshot)
  VALUES (invoice.id,actor,request,jsonb_build_object(
    'invoice',to_jsonb(invoice),
    'lines',lines,
    'terms',p_payload->>'terms',
    'payment_method',p_payload->>'payment_method'
  )) RETURNING * INTO saved;
  RETURN saved.snapshot;
END;
$$;

CREATE FUNCTION public.create_invoice_quick_customer(
  p_company_name text, p_phone text, p_address text, p_warehouse_id uuid
) RETURNS public.customers LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  customer public.customers;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('customers.manage')
    OR NOT public.has_rbac_permission('invoices.manage')
    OR p_warehouse_id IS NULL OR NOT public.can_access_warehouse(p_warehouse_id)
    OR NOT EXISTS (SELECT 1 FROM public.warehouse_locations w WHERE w.id=p_warehouse_id AND w.is_active)
  THEN RAISE EXCEPTION 'Quick customer creation denied' USING ERRCODE='42501'; END IF;
  IF coalesce(length(btrim(p_company_name)),0) NOT BETWEEN 1 AND 160
    OR coalesce(length(btrim(p_phone)),0) NOT BETWEEN 1 AND 40
    OR coalesce(length(btrim(p_address)),0) NOT BETWEEN 1 AND 400
  THEN RAISE EXCEPTION 'Invalid customer details' USING ERRCODE='22023'; END IF;
  INSERT INTO public.customers(company_name,contact_person,phone,address,warehouse_id)
  VALUES (btrim(p_company_name),btrim(p_company_name),btrim(p_phone),btrim(p_address),p_warehouse_id)
  RETURNING * INTO customer;
  RETURN customer;
END;
$$;

REVOKE ALL ON FUNCTION public.create_invoice_quick_customer(text,text,text,uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_invoice_quick_customer(text,text,text,uuid)
  TO authenticated;

REVOKE ALL ON FUNCTION public.quote_manual_invoice_lines(uuid,text,jsonb),
  public.issue_manual_invoice(uuid,uuid,text,jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.quote_manual_invoice_lines(uuid,text,jsonb),
  public.issue_manual_invoice(uuid,uuid,text,jsonb) TO authenticated;

COMMIT;
