BEGIN;

-- Preserve the scope of compatibility predicates used by older callers.
-- Administrators have general order and delivery permissions by default.
INSERT INTO public.permissions(code) VALUES ('compat.sales_rep'), ('compat.delivery_agent');
INSERT INTO public.role_permissions(role_code, permission_code) VALUES
    ('sales_rep', 'compat.sales_rep'),
    ('delivery_agent', 'compat.delivery_agent');

CREATE OR REPLACE FUNCTION public.is_sales_rep()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT public.has_rbac_permission('compat.sales_rep') $$;

CREATE OR REPLACE FUNCTION public.is_delivery_agent()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT public.has_rbac_permission('compat.delivery_agent') $$;

COMMIT;
