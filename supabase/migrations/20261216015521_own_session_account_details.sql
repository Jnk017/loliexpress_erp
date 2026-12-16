BEGIN;

CREATE FUNCTION public.get_my_session_account_details()
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'full_name', u.full_name,
    'phone', u.phone,
    'roles', coalesce((
      SELECT jsonb_agg(r.label ORDER BY r.code)
      FROM public.user_roles ur JOIN public.roles r ON r.code=ur.role_code
      WHERE ur.user_id=u.id
    ), '[]'::jsonb),
    'warehouses', coalesce((
      SELECT jsonb_agg(w.name ORDER BY w.name, w.id)
      FROM public.user_warehouses uw JOIN public.warehouse_locations w ON w.id=uw.warehouse_id
      WHERE uw.user_id=u.id AND w.is_active
    ), '[]'::jsonb),
    'employee_code', (
      SELECT CASE WHEN count(*)=1 THEN min(e.employee_code) END
      FROM public.personnel_employees e
      WHERE nullif(btrim(e.email),'') IS NOT NULL
        AND lower(btrim(e.email))=lower(btrim(u.email))
    )
  )
  FROM public.user_profiles u
  WHERE u.id=auth.uid() AND u.is_active AND NOT coalesce(u.must_change_password,false)
$$;

REVOKE ALL ON FUNCTION public.get_my_session_account_details() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_session_account_details() TO authenticated;

COMMIT;
