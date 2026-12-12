BEGIN;

CREATE FUNCTION public.can_access_invoice_site(p_order uuid,p_customer uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
    SELECT public.can_access_customer_site(p_customer,
        CASE WHEN p_order IS NULL THEN (SELECT c.warehouse_id FROM public.customers c WHERE c.id=p_customer)
             ELSE (SELECT o.warehouse_id FROM public.sales_orders o WHERE o.id=p_order) END)
$$;

CREATE FUNCTION public.can_access_attachment_site(p_type public.attachment_entity_type,p_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
    SELECT CASE p_type
        WHEN 'invoice' THEN EXISTS (SELECT 1 FROM public.invoices i WHERE i.id=p_id
            AND public.can_access_invoice_site(i.order_id,i.customer_id))
        WHEN 'customer' THEN EXISTS (SELECT 1 FROM public.customers c WHERE c.id=p_id
            AND public.can_access_customer_site(c.id,c.warehouse_id))
        WHEN 'purchase_order' THEN EXISTS (SELECT 1 FROM public.purchases p WHERE p.id=p_id
            AND public.can_access_warehouse(p.warehouse_id))
        WHEN 'delivery' THEN EXISTS (SELECT 1 FROM public.deliveries d JOIN public.sales_orders o ON o.id=d.order_id
            WHERE d.id=p_id AND public.can_access_customer_site(o.customer_id,coalesce(d.warehouse_id,o.warehouse_id)))
        WHEN 'expense' THEN EXISTS (SELECT 1 FROM public.expenses e WHERE e.id=p_id
            AND (public.has_global_warehouse_access() OR e.requested_by=auth.uid() OR e.created_by=auth.uid()))
        ELSE false END
$$;

REVOKE ALL ON FUNCTION public.can_access_invoice_site(uuid,uuid),
    public.can_access_attachment_site(public.attachment_entity_type,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.can_access_invoice_site(uuid,uuid),
    public.can_access_attachment_site(public.attachment_entity_type,uuid) TO authenticated;

CREATE POLICY invoices_warehouse ON public.invoices AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_invoice_site(order_id,customer_id))
WITH CHECK (public.can_access_invoice_site(order_id,customer_id));
CREATE POLICY invoice_drafts_warehouse ON public.invoice_drafts AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_invoice_site(NULL,customer_id))
WITH CHECK (public.can_access_invoice_site(NULL,customer_id));
CREATE POLICY payments_warehouse ON public.payments AS RESTRICTIVE FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.invoices i WHERE i.id=invoice_id))
WITH CHECK (EXISTS (SELECT 1 FROM public.invoices i WHERE i.id=invoice_id));
CREATE POLICY invoice_item_credits_warehouse ON public.invoice_item_credits AS RESTRICTIVE FOR SELECT TO authenticated
USING (EXISTS (SELECT 1 FROM public.invoices i WHERE i.id=invoice_id));
CREATE POLICY invoice_delivery_credits_warehouse ON public.invoice_delivery_fee_credits AS RESTRICTIVE FOR SELECT TO authenticated
USING (EXISTS (SELECT 1 FROM public.invoices i WHERE i.id=invoice_id));
CREATE POLICY attachments_warehouse ON public.document_attachments AS RESTRICTIVE FOR ALL TO authenticated
USING (public.can_access_attachment_site(entity_type,entity_id))
WITH CHECK (public.can_access_attachment_site(entity_type,entity_id));

-- The file is readable only when the attached record is readable as well.
-- This restricts the existing permissive owner policy and signed URL creation.
CREATE POLICY erp_documents_read_attached ON storage.objects AS RESTRICTIVE FOR SELECT TO authenticated, anon
USING (bucket_id <> 'erp-documents' OR EXISTS (
    SELECT 1 FROM public.document_attachments a WHERE a.file_path=objects.name
));

CREATE OR REPLACE FUNCTION public.issue_order_invoice(p_order_id uuid, p_due_date timestamp with time zone, p_home_delivery boolean DEFAULT false, p_delivery_fee numeric DEFAULT 0)
 RETURNS invoices
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    order_row public.sales_orders%ROWTYPE;
    invoice_row public.invoices%ROWTYPE;
    fee numeric(12,2);
BEGIN
    IF NOT public.has_rbac_permission('invoices.issue_order') THEN
        RAISE EXCEPTION 'Invoice issuance denied' USING ERRCODE = '42501';
    END IF;
    IF p_due_date IS NULL OR p_home_delivery IS NULL OR p_delivery_fee IS NULL
        OR p_delivery_fee < 0 OR p_delivery_fee::text IN ('NaN','Infinity','-Infinity')
        OR (NOT p_home_delivery AND p_delivery_fee <> 0) THEN
        RAISE EXCEPTION 'Invalid invoice due date or delivery fee' USING ERRCODE = '22023';
    END IF;
    fee := round(p_delivery_fee,2);
    SELECT * INTO order_row FROM public.sales_orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND OR order_row.customer_id IS NULL OR order_row.order_status IS NULL
        OR order_row.order_status IN ('pending','cancelled') THEN
        RAISE EXCEPTION 'A confirmed order is required' USING ERRCODE = '22023';
    END IF;
    IF NOT public.can_access_warehouse(order_row.warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
    SELECT * INTO invoice_row FROM public.invoices WHERE order_id = p_order_id;
    IF FOUND THEN
        IF invoice_row.home_delivery IS DISTINCT FROM p_home_delivery
            OR invoice_row.delivery_fee IS DISTINCT FROM fee
            OR invoice_row.due_date IS DISTINCT FROM p_due_date THEN
            RAISE EXCEPTION 'The order has already been invoiced with other terms' USING ERRCODE = '22023';
        END IF;
        RETURN invoice_row;
    END IF;
    IF order_row.currency IS NULL OR order_row.currency NOT IN ('CDF','USD')
        OR order_row.subtotal < coalesce(order_row.discount_amount,0) THEN
        RAISE EXCEPTION 'Invalid order amount or currency' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.invoices(order_id, customer_id, invoice_date, due_date,
        subtotal, tax_amount, discount_amount, home_delivery, delivery_fee,
        total_amount, amount_paid, payment_status, notes, currency, exchange_rate)
    VALUES (order_row.id, order_row.customer_id, now(), p_due_date,
        order_row.subtotal, 0, coalesce(order_row.discount_amount,0), p_home_delivery, fee,
        order_row.subtotal - coalesce(order_row.discount_amount,0) + fee,
        0, 'pending', order_row.notes, order_row.currency, order_row.exchange_rate)
    RETURNING * INTO invoice_row;
    RETURN invoice_row;
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_invoice_draft(p_draft_id uuid, p_customer_id uuid, p_currency text, p_payload jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    draft_id uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.customers c WHERE c.id = p_customer_id AND c.is_active AND public.can_access_warehouse(c.warehouse_id)
          AND (public.has_rbac_permission('invoices.issue_order') OR (public.has_rbac_permission('orders.assigned') AND c.commercial_id = auth.uid()))
    ) THEN
        RAISE EXCEPTION 'Invoice draft denied' USING ERRCODE = '42501';
    END IF;
    IF p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
        OR jsonb_typeof(p_payload) IS DISTINCT FROM 'object'
        OR jsonb_typeof(p_payload->'items') IS DISTINCT FROM 'array'
        OR octet_length(p_payload::text) > 262144 THEN
        RAISE EXCEPTION 'Invalid invoice draft' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_payload->'items') NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Invalid draft item count' USING ERRCODE = '22023';
    END IF;
    IF (p_payload ? 'home_delivery' AND jsonb_typeof(p_payload->'home_delivery') <> 'boolean')
        OR (p_payload ? 'delivery_fee' AND jsonb_typeof(p_payload->'delivery_fee') <> 'number') THEN
        RAISE EXCEPTION 'Invalid draft delivery fields' USING ERRCODE = '22023';
    END IF;
    IF coalesce((p_payload->>'delivery_fee')::numeric,0) NOT BETWEEN 0 AND 9999999999.99
        OR (NOT coalesce((p_payload->>'home_delivery')::boolean,false)
            AND coalesce((p_payload->>'delivery_fee')::numeric,0) <> 0) THEN
        RAISE EXCEPTION 'Invalid draft delivery fee' USING ERRCODE = '22023';
    END IF;
    IF p_draft_id IS NULL THEN
        INSERT INTO public.invoice_drafts(customer_id, created_by, currency, payload)
        VALUES (p_customer_id, auth.uid(), p_currency, p_payload) RETURNING id INTO draft_id;
    ELSE
        UPDATE public.invoice_drafts d
        SET customer_id = p_customer_id, currency = p_currency, payload = p_payload, updated_at = now()
        WHERE d.id = p_draft_id AND public.can_access_invoice_site(NULL,d.customer_id) AND (public.has_rbac_permission('invoices.issue_order') OR
            (public.has_rbac_permission('orders.assigned') AND d.created_by = auth.uid() AND EXISTS (
                SELECT 1 FROM public.customers c WHERE c.id = d.customer_id AND c.commercial_id = auth.uid()
            )))
        RETURNING id INTO draft_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invoice draft unavailable' USING ERRCODE = '42501';
        END IF;
    END IF;
    RETURN draft_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.receive_invoice_payment(
  p_invoice_id uuid, p_amount numeric, p_currency text, p_reference text,
  p_kind text, p_account_id uuid, p_request_id uuid, p_method text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
  invoice public.invoices%ROWTYPE;
  result jsonb;
  paid_id uuid;
  existing public.payments%ROWTYPE;
BEGIN
  IF NOT public.can_read_finance() THEN
    RAISE EXCEPTION 'Payment denied' USING ERRCODE='42501';
  END IF;
  IF p_request_id IS NULL OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity')
    OR p_amount<=0 OR p_amount<>round(p_amount,2)
    OR coalesce(length(btrim(p_reference)),0) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Invalid payment' USING ERRCODE='22023';
  END IF;
  PERFORM public.validate_payment_account(p_method,p_kind,p_account_id);
  SELECT * INTO STRICT invoice FROM public.invoices WHERE id=p_invoice_id FOR UPDATE;
  IF NOT public.can_access_invoice_site(invoice.order_id,invoice.customer_id) THEN
    RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
  END IF;
  SELECT pay.* INTO existing FROM public.payments pay JOIN public.operational_treasury_postings t
    ON t.source_id=pay.id AND t.source_type='customer_payment' WHERE t.operation_id=p_request_id;
  IF FOUND THEN
    IF existing.invoice_id IS DISTINCT FROM p_invoice_id OR existing.reference_number IS DISTINCT FROM btrim(p_reference) THEN
      RAISE EXCEPTION 'Conflicting payment request' USING ERRCODE='22023';
    END IF;
    IF NOT EXISTS (
      SELECT FROM public.operational_treasury_postings
      WHERE source_type='customer_payment' AND source_id=existing.id
        AND coalesce(payment_method,CASE WHEN account_kind='cash' THEN 'cash' ELSE 'bank_transfer' END)=p_method
    ) THEN
      RAISE EXCEPTION 'Conflicting payment method' USING ERRCODE='22023';
    END IF;
    PERFORM public.post_operational_treasury('customer_payment',existing.id,p_request_id,
      p_kind,p_account_id,p_currency,p_amount);
    RETURN existing.id;
  END IF;
  IF p_currency IS DISTINCT FROM invoice.currency OR p_amount >
      invoice.total_amount-coalesce(invoice.amount_paid,0)-invoice.item_amount_credited-invoice.delivery_fee_credited THEN
    RAISE EXCEPTION 'Amount exceeds net invoice balance or currency differs' USING ERRCODE='22023';
  END IF;
  result := public.record_payment(p_invoice_id,p_amount,p_currency,
    CASE p_method WHEN 'cash' THEN 'Espèces' WHEN 'mobile_money' THEN 'Mobile Money' ELSE 'Virement bancaire' END,btrim(p_reference),NULL);
  IF result->>'success' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Payment rejected: %', result->>'error' USING ERRCODE='22023';
  END IF;
  paid_id := (result->>'payment_id')::uuid;
  PERFORM public.post_operational_treasury('customer_payment',paid_id,p_request_id,
    p_kind,p_account_id,p_currency,p_amount);
  UPDATE public.operational_treasury_postings SET payment_method=p_method
    WHERE source_type='customer_payment' AND source_id=paid_id;
  IF coalesce(invoice.amount_paid,0)+p_amount+invoice.item_amount_credited+invoice.delivery_fee_credited = invoice.total_amount THEN
    UPDATE public.invoices SET payment_status='paid' WHERE id=p_invoice_id;
    UPDATE public.sales_orders SET payment_status='paid' WHERE id=invoice.order_id;
  ELSE
    UPDATE public.invoices SET payment_status='partial' WHERE id=p_invoice_id;
    UPDATE public.sales_orders SET payment_status='partial' WHERE id=invoice.order_id;
  END IF;
  RETURN paid_id;
END;
$fn$;

COMMIT;
