INSERT INTO public.role_permissions(role_code,permission_code)
VALUES ('site_manager','restaurant.kds')
ON CONFLICT DO NOTHING;
