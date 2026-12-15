BEGIN;

ALTER TABLE public.sales_orders ADD COLUMN warehouse_id uuid REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
ALTER TABLE public.purchases ADD COLUMN warehouse_id uuid REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
ALTER TABLE public.cash_registers ADD COLUMN warehouse_id uuid REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
ALTER TABLE public.customers ADD COLUMN warehouse_id uuid REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;

CREATE UNIQUE INDEX customers_one_account ON public.customers(user_id) WHERE user_id IS NOT NULL;

-- Schema maintenance has no application actor. Keep the audit trigger active
-- outside the transactional backfill, where the new origin becomes auditable.
ALTER TABLE public.customers DISABLE TRIGGER audit_customers;
ALTER TABLE public.sales_orders DISABLE TRIGGER audit_sales_orders;
UPDATE public.customers c SET warehouse_id=p.warehouse_id
FROM public.user_profiles p WHERE p.id=c.user_id AND p.warehouse_id IS NOT NULL;

-- Recover only unambiguous origins from the existing fulfillment records.
WITH sites AS (
    SELECT order_id, (array_agg(DISTINCT warehouse_id))[1] AS site
    FROM public.deliveries WHERE warehouse_id IS NOT NULL
    GROUP BY order_id HAVING count(DISTINCT warehouse_id)=1
)
UPDATE public.sales_orders o SET warehouse_id=sites.site FROM sites WHERE sites.order_id=o.id;

WITH sites AS (
    SELECT i.purchase_id,
           (array_agg(DISTINCT coalesce(w.kitchen_site_warehouse_id,r.warehouse_id)))[1] AS site
    FROM public.purchase_receipts r
    JOIN public.purchase_items i ON i.id=r.purchase_item_id
    JOIN public.warehouse_locations w ON w.id=r.warehouse_id
    GROUP BY i.purchase_id
    HAVING count(DISTINCT coalesce(w.kitchen_site_warehouse_id,r.warehouse_id))=1
)
UPDATE public.purchases p SET warehouse_id=sites.site FROM sites WHERE sites.purchase_id=p.id;

ALTER TABLE public.customers ENABLE TRIGGER audit_customers;
ALTER TABLE public.sales_orders ENABLE TRIGGER audit_sales_orders;

CREATE INDEX sales_orders_warehouse_idx ON public.sales_orders(warehouse_id);
CREATE INDEX purchases_warehouse_idx ON public.purchases(warehouse_id);
CREATE INDEX cash_registers_warehouse_idx ON public.cash_registers(warehouse_id);
CREATE INDEX customers_warehouse_idx ON public.customers(warehouse_id);

COMMIT;
