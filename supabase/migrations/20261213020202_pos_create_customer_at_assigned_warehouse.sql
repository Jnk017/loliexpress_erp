CREATE POLICY pos_create_customer_at_assigned_warehouse ON public.customers
FOR INSERT TO authenticated
WITH CHECK (
  (SELECT public.has_rbac_permission('sales.pos'))
  AND (SELECT public.has_rbac_permission('customers.manage'))
  AND warehouse_id = (SELECT public.assigned_warehouse())
  AND is_active AND user_id IS NULL AND commercial_id IS NULL
);
