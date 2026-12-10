-- The accounting draft form reads active customer and product references.
CREATE POLICY accountant_read_active_invoice_customers ON public.customers
FOR SELECT TO authenticated
USING ((SELECT public.is_comptable()) AND is_active);

-- Migration 030 continues to limit the product columns exposed by PostgREST.
CREATE POLICY accountant_read_active_invoice_products ON public.products
FOR SELECT TO authenticated
USING ((SELECT public.is_comptable()) AND is_active);
