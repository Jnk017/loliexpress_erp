BEGIN;
INSERT INTO public.permissions(code) VALUES ('compat.b2b_customer');
INSERT INTO public.role_permissions(role_code, permission_code) VALUES ('b2b_customer', 'compat.b2b_customer');

CREATE OR REPLACE FUNCTION public.is_b2b_customer()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT public.has_rbac_permission('compat.b2b_customer') $$;

COMMIT;
