BEGIN;
ALTER TABLE public.invoices ADD COLUMN payment_condition text
    CHECK (payment_condition IN ('Comptant','Cash à la livraison'));

CREATE FUNCTION public.list_orders_to_invoice()
RETURNS TABLE (
    id uuid, order_number text, currency text, subtotal numeric,
    discount_amount numeric, customers jsonb
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT public.has_rbac_permission('invoices.issue_order') THEN
        RAISE EXCEPTION 'Invoice issuance denied' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT o.id,o.order_number::text,o.currency::text,o.subtotal,o.discount_amount,
           jsonb_build_object('company_name',c.company_name)
    FROM public.sales_orders o
    JOIN public.customers c ON c.id=o.customer_id AND c.is_active
    WHERE o.order_status IN ('confirmed','processing','shipped','delivered')
      AND public.can_access_warehouse(o.warehouse_id)
      AND NOT EXISTS (SELECT 1 FROM public.invoices i WHERE i.order_id=o.id)
    ORDER BY o.created_at DESC,o.id LIMIT 100;
END;
$$;
REVOKE ALL ON FUNCTION public.list_orders_to_invoice() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_orders_to_invoice() TO authenticated;

CREATE FUNCTION public.issue_order_invoice_with_terms(
    p_order_id uuid, p_home_delivery boolean,
    p_delivery_fee numeric, p_payment_condition text
) RETURNS public.invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    today timestamptz := date_trunc('day',now() AT TIME ZONE 'Africa/Kinshasa')
        AT TIME ZONE 'Africa/Kinshasa';
    scheduled timestamptz;
    invoice public.invoices;
BEGIN
    IF auth.uid() IS NULL OR NOT public.has_rbac_permission('invoices.issue_order') THEN
        RAISE EXCEPTION 'Invoice issuance denied' USING ERRCODE='42501';
    END IF;
    IF p_payment_condition IS NULL OR p_payment_condition NOT IN ('Comptant','Cash à la livraison') THEN
        RAISE EXCEPTION 'Invalid immediate payment condition' USING ERRCODE='22023';
    END IF;
    PERFORM 1 FROM public.sales_orders
    WHERE id=p_order_id AND public.can_access_warehouse(warehouse_id) FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
    SELECT i.* INTO invoice FROM public.invoices i WHERE i.order_id=p_order_id;
    IF FOUND THEN
        IF invoice.payment_condition IS DISTINCT FROM p_payment_condition THEN
            RAISE EXCEPTION 'Invoice already has different payment terms' USING ERRCODE='22023';
        END IF;
        RETURN public.issue_order_invoice(p_order_id,invoice.due_date,p_home_delivery,p_delivery_fee);
    END IF;
    IF p_payment_condition='Cash à la livraison' THEN
        SELECT coalesce(route.route_date, (d.estimated_time AT TIME ZONE 'Africa/Kinshasa')::date)::timestamp
               AT TIME ZONE 'Africa/Kinshasa'
        INTO scheduled FROM public.deliveries d
        LEFT JOIN public.delivery_routes route ON route.id=d.route_id
        WHERE d.order_id=p_order_id AND coalesce(route.route_date, (d.estimated_time AT TIME ZONE 'Africa/Kinshasa')::date) IS NOT NULL
        ORDER BY d.created_at DESC,d.id LIMIT 1;
    END IF;
    invoice := public.issue_order_invoice(
        p_order_id,coalesce(scheduled,today),p_home_delivery,p_delivery_fee);
    UPDATE public.invoices SET payment_condition=p_payment_condition
    WHERE id=invoice.id RETURNING * INTO STRICT invoice;
    RETURN invoice;
END;
$$;
REVOKE ALL ON FUNCTION public.issue_order_invoice_with_terms(uuid,boolean,numeric,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.issue_order_invoice_with_terms(uuid,boolean,numeric,text) TO authenticated;
COMMIT;
