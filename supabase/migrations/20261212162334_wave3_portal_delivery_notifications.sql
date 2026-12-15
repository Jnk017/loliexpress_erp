BEGIN;

CREATE FUNCTION public.list_b2b_documents()
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 WITH client AS (
   SELECT id FROM public.customers c WHERE c.user_id=auth.uid() AND c.is_active
     AND public.has_rbac_permission('customer.portal')
     AND public.can_access_warehouse(c.warehouse_id)
 ), orders AS (
   SELECT o.* FROM public.sales_orders o JOIN client c ON c.id=o.customer_id
   WHERE public.can_access_warehouse(o.warehouse_id)
 ), invoices AS (
   SELECT i.* FROM public.invoices i JOIN client c ON c.id=i.customer_id
   WHERE public.can_access_invoice_site(i.order_id,i.customer_id)
 ), documents AS (
   SELECT o.id, 'order' AS kind, o.order_number::text AS reference, o.created_at AS date,
     o.currency::text AS currency, o.total_amount AS amount, o.id AS order_id,
     o.subtotal,o.tax_amount,o.discount_amount,NULL::numeric AS delivery_fee,
     NULL::text AS terms FROM orders o
   UNION ALL SELECT d.id,'delivery',o.order_number::text,d.actual_delivery_time,
     o.currency::text,NULL,o.id,NULL,NULL,NULL,NULL,NULL FROM public.deliveries d JOIN orders o ON o.id=d.order_id
     WHERE d.status='delivered' AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))
   UNION ALL SELECT i.id,'invoice',i.invoice_number::text,coalesce(i.invoice_date,i.created_at),
     i.currency::text,i.total_amount,i.order_id,i.subtotal,i.tax_amount,i.discount_amount,
     CASE WHEN i.home_delivery THEN i.delivery_fee END,i.payment_condition FROM invoices i
   UNION ALL SELECT p.id,'receipt',coalesce(nullif(p.reference_number,''),left(p.id::text,8)),
     coalesce(p.payment_date,p.created_at),coalesce(p.currency,i.currency)::text,p.amount,NULL::uuid,
     NULL,NULL,NULL,NULL,NULL
     FROM public.payments p JOIN invoices i ON i.id=p.invoice_id
 ), page AS (
   SELECT * FROM documents ORDER BY date DESC NULLS LAST,id
 )
 SELECT to_jsonb(d) || jsonb_build_object('lines',coalesce((
   SELECT jsonb_agg(jsonb_build_object(
     'label',concat_ws(' · ',p.name,coalesce(oi.sale_unit,p.unit_of_measure)),
     'quantity',coalesce(oi.sale_quantity,oi.quantity),
     'unit_price',CASE WHEN d.kind <> 'delivery' THEN oi.unit_price*coalesce(oi.base_units_per_sale_unit,1) END,
     'total',CASE WHEN d.kind <> 'delivery' THEN oi.line_total END) ORDER BY oi.id)
   FROM public.order_items oi JOIN public.products p ON p.id=oi.product_id
   WHERE oi.order_id=d.order_id
 ),'[]'::jsonb),'customer_name', (SELECT c.company_name FROM client
     JOIN public.customers c USING (id) LIMIT 1))
 FROM page d;
$$;

CREATE FUNCTION public.get_b2b_mariel_summary(p_topic text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 WITH client AS (
   SELECT c.id FROM public.customers c WHERE c.user_id=auth.uid() AND c.is_active
   AND public.has_rbac_permission('customer.portal') AND public.can_access_warehouse(c.warehouse_id)
 )
 SELECT CASE p_topic WHEN 'open_orders' THEN (
   SELECT to_jsonb(count(*)) FROM public.sales_orders o JOIN client c ON c.id=o.customer_id
    WHERE public.can_access_warehouse(o.warehouse_id)
      AND o.order_status IN ('pending','confirmed','processing','shipped')
 ) WHEN 'receivables' THEN (
   SELECT coalesce(jsonb_object_agg(b.currency,b.amount),'{}'::jsonb) FROM (
     SELECT i.currency,sum(i.outstanding_amount) AS amount
     FROM public.invoice_open_balances i JOIN client c ON c.id=i.customer_id
     WHERE public.can_access_invoice_site(i.order_id,i.customer_id) AND i.currency IN ('CDF','USD')
     GROUP BY i.currency
   ) b
 ) END WHERE EXISTS (SELECT FROM client);
$$;

REVOKE ALL ON public.support_tickets FROM anon;
DROP POLICY support_tickets_user_manage_own ON public.support_tickets;
CREATE POLICY requester_read_b2b_support ON public.support_tickets FOR SELECT TO authenticated
 USING (user_id=auth.uid() AND EXISTS (SELECT FROM public.customers c
   WHERE c.id=customer_id AND c.user_id=auth.uid() AND c.is_active));
GRANT SELECT ON public.notification_center_preferences TO service_role;

CREATE FUNCTION public.submit_b2b_support_request(p_message text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE ticket uuid;
BEGIN
 IF coalesce(length(btrim(p_message)),0) NOT BETWEEN 1 AND 2000 THEN
   RAISE EXCEPTION 'Support message required' USING ERRCODE='22023';
 END IF;
 INSERT INTO public.support_tickets(customer_id,user_id,subject,message)
 SELECT c.id,auth.uid(),'Demande de support B2B',btrim(p_message)
 FROM public.customers c WHERE c.user_id=auth.uid() AND c.is_active
   AND public.has_rbac_permission('customer.portal') AND public.can_access_warehouse(c.warehouse_id)
 RETURNING id INTO ticket;
 IF NOT FOUND THEN RAISE EXCEPTION 'Support denied' USING ERRCODE='42501'; END IF;
 RETURN ticket;
END;
$$;

CREATE FUNCTION public.list_scoped_delivery_missions(p_status text DEFAULT NULL,p_route_id uuid DEFAULT NULL,p_limit integer DEFAULT 100)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT jsonb_build_object(
   'id',d.id,'status',d.status,'warehouse_id',coalesce(d.warehouse_id,o.warehouse_id),
   'delivery_address',coalesce(nullif(btrim(d.delivery_address),''),c.address),
   'estimated_time',d.estimated_time,'actual_delivery_time',d.actual_delivery_time,
   'notes',d.notes,'latitude',d.latitude,'longitude',d.longitude,
   'sales_orders',jsonb_build_object('order_number',o.order_number,
     'currency',coalesce(i.currency,o.currency),
     'outstanding',coalesce(CASE WHEN i.id IS NOT NULL THEN greatest(i.total_amount-coalesce(i.amount_paid,0)-i.delivery_fee_credited-i.item_amount_credited,0) END,
       CASE WHEN o.payment_status='paid' THEN 0 ELSE o.total_amount END),
     'customers',jsonb_build_object('company_name',c.company_name,'phone',c.phone)),
   'delivery_routes',jsonb_build_object('route_name',r.route_name,'route_date',r.route_date),
   'items',coalesce((SELECT jsonb_agg(jsonb_build_object('name',p.name,'quantity',coalesce(oi.sale_quantity,oi.quantity),
     'unit',coalesce(oi.sale_unit,p.unit_of_measure)) ORDER BY oi.id) FROM public.order_items oi
     JOIN public.products p ON p.id=oi.product_id WHERE oi.order_id=o.id),'[]'::jsonb))
 FROM public.deliveries d JOIN public.sales_orders o ON o.id=d.order_id
 JOIN public.customers c ON c.id=o.customer_id
 LEFT JOIN public.delivery_routes r ON r.id=d.route_id
 LEFT JOIN public.invoices i ON i.order_id=o.id
 WHERE auth.uid() IS NOT NULL AND
    ((public.has_rbac_permission('deliveries.assigned') AND r.driver_id=auth.uid())
     OR (public.has_rbac_permission('deliveries.manage')
         AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))))
   AND (p_status IS NULL OR d.status::text=p_status)
   AND (p_route_id IS NULL OR r.id=p_route_id)
 ORDER BY d.created_at DESC,d.id LIMIT greatest(1,least(coalesce(p_limit,100),100));
$$;

CREATE TABLE public.delivery_incidents (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 delivery_id uuid NOT NULL REFERENCES public.deliveries(id) ON DELETE CASCADE,
 reported_by uuid NOT NULL REFERENCES public.user_profiles(id),
 description text NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 1000),
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.delivery_incidents ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.delivery_incidents TO authenticated;
CREATE POLICY read_delivery_incidents ON public.delivery_incidents FOR SELECT TO authenticated
 USING (reported_by=auth.uid() OR (public.has_rbac_permission('deliveries.manage')
   AND EXISTS (SELECT 1 FROM public.deliveries d WHERE d.id=delivery_id)));

CREATE FUNCTION public.report_delivery_incident(p_delivery_id uuid,p_description text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE incident uuid;
BEGIN
 INSERT INTO public.delivery_incidents(delivery_id,reported_by,description)
 SELECT d.id,auth.uid(),btrim(p_description) FROM public.deliveries d
 LEFT JOIN public.delivery_routes r ON r.id=d.route_id
 WHERE d.id=p_delivery_id AND d.status IN ('pending','in_transit')
    AND ((public.has_rbac_permission('deliveries.assigned') AND r.driver_id=auth.uid())
      OR (public.has_rbac_permission('deliveries.manage') AND public.can_access_warehouse(d.warehouse_id)))
 RETURNING id INTO incident;
 IF NOT FOUND THEN RAISE EXCEPTION 'Delivery unavailable' USING ERRCODE='42501'; END IF;
 RETURN incident;
END;
$$;

CREATE FUNCTION public.confirm_delivery_mission(p_delivery_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE result jsonb;
BEGIN
 BEGIN
   UPDATE public.deliveries d SET warehouse_id=o.warehouse_id
   FROM public.sales_orders o,public.delivery_routes r
   WHERE d.id=p_delivery_id AND d.warehouse_id IS NULL AND d.order_id=o.id AND d.route_id=r.id
     AND o.warehouse_id IS NOT NULL AND d.status IN ('pending','in_transit')
     AND ((r.driver_id=auth.uid() AND public.has_rbac_permission('deliveries.assigned'))
       OR (public.has_rbac_permission('deliveries.manage') AND public.can_access_warehouse(o.warehouse_id)));
   result := public.confirm_delivery(p_delivery_id);
   IF result->>'success' IS DISTINCT FROM 'true' THEN
     RAISE EXCEPTION USING MESSAGE=coalesce(result->>'error','Delivery unavailable'), ERRCODE='P0001';
   END IF;
 EXCEPTION WHEN raise_exception THEN
   RETURN result;
 END;
 RETURN result;
END;
$$;

CREATE POLICY recipient_notification_preferences ON public.notification_queue
 AS RESTRICTIVE FOR SELECT TO authenticated USING (
 NOT EXISTS (SELECT 1 FROM public.notification_center_preferences p
  WHERE p.user_id=recipient_id AND notification_type=ANY(p.hidden_types))
);

CREATE FUNCTION public.suppress_disabled_notification()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
 IF EXISTS (SELECT 1 FROM public.notification_center_preferences p
   WHERE p.user_id=NEW.recipient_id AND NEW.notification_type=ANY(p.hidden_types)) THEN
   RETURN NULL;
 END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER suppress_disabled_notification BEFORE INSERT ON public.notification_queue
 FOR EACH ROW EXECUTE FUNCTION public.suppress_disabled_notification();

REVOKE ALL ON FUNCTION public.list_b2b_documents(), public.get_b2b_mariel_summary(text), public.submit_b2b_support_request(text),
 public.list_scoped_delivery_missions(text,uuid,integer),public.report_delivery_incident(uuid,text),
 public.confirm_delivery_mission(uuid),public.suppress_disabled_notification() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_b2b_documents(), public.get_b2b_mariel_summary(text), public.submit_b2b_support_request(text),
 public.list_scoped_delivery_missions(text,uuid,integer),public.report_delivery_incident(uuid,text),
 public.confirm_delivery_mission(uuid) TO authenticated;

COMMIT;
