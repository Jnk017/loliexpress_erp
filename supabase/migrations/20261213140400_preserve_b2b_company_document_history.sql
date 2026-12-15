BEGIN;
CREATE OR REPLACE FUNCTION public.list_b2b_documents()
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 WITH client AS (
   SELECT id FROM public.customers c WHERE c.user_id=auth.uid() AND c.is_active
     AND public.has_rbac_permission('customer.portal')
     AND public.can_access_warehouse(c.warehouse_id)
 ), orders AS (
   SELECT o.* FROM public.sales_orders o JOIN client c ON c.id=o.customer_id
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
     WHERE d.status='delivered'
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

COMMIT;
