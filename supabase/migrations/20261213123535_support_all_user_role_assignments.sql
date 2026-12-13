BEGIN;

CREATE OR REPLACE FUNCTION public.admin_update_user_roles(
    p_user_id uuid,p_full_name text,p_phone text,p_company_name text,
    p_primary_role text,p_roles text[]
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    previous_roles text[];
    selected_roles text[];
    profile public.user_profiles%ROWTYPE;
    primary_role public.user_role;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Role assignment requires a super admin' USING ERRCODE='42501';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('admin_update_user_roles',0));
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Role assignment requires a super admin' USING ERRCODE='42501';
    END IF;
    IF coalesce(length(btrim(p_full_name)),0) = 0 OR
       p_roles IS NULL OR cardinality(p_roles) > (SELECT count(*) FROM public.roles) OR
       EXISTS (SELECT 1 FROM unnest(p_roles) input(code)
               WHERE NOT EXISTS (SELECT 1 FROM public.roles r WHERE r.code=input.code)) THEN
        RAISE EXCEPTION 'Invalid profile or role selection' USING ERRCODE='22023';
    END IF;
    SELECT legacy_role INTO primary_role FROM public.roles WHERE code=p_primary_role;
    IF (p_primary_role IS NULL AND EXISTS (
          SELECT 1 FROM public.roles WHERE code=ANY(p_roles) AND legacy_role IS NOT NULL
        ))
        OR (p_primary_role IS NOT NULL AND (primary_role IS NULL OR NOT (p_primary_role=ANY(p_roles))))
        OR (('admin'=ANY(p_roles)) <> coalesce(primary_role='admin',false)) THEN
        RAISE EXCEPTION 'Select a compatible primary role' USING ERRCODE='22023';
    END IF;
    SELECT * INTO STRICT profile FROM public.user_profiles WHERE id=p_user_id FOR UPDATE;
    SELECT coalesce(array_agg(role_code ORDER BY role_code),ARRAY[]::text[]) INTO previous_roles
    FROM public.user_roles WHERE user_id=p_user_id;
    SELECT coalesce(array_agg(DISTINCT input.code ORDER BY input.code),ARRAY[]::text[]) INTO selected_roles
    FROM unnest(p_roles) input(code);
    IF p_user_id=auth.uid() AND
       (selected_roles IS DISTINCT FROM previous_roles OR primary_role IS DISTINCT FROM profile.role) THEN
        RAISE EXCEPTION 'A super admin cannot change their own role assignment' USING ERRCODE='42501';
    END IF;

    UPDATE public.user_profiles
    SET full_name=btrim(p_full_name),phone=nullif(btrim(p_phone),''),
        company_name=nullif(btrim(p_company_name),''),role=primary_role
    WHERE id=p_user_id;

    DELETE FROM public.user_roles WHERE user_id=p_user_id AND NOT (role_code=ANY(selected_roles));
    INSERT INTO public.user_roles(user_id,role_code)
    SELECT p_user_id,unnest(selected_roles) ON CONFLICT DO NOTHING;
    IF selected_roles IS DISTINCT FROM previous_roles OR primary_role IS DISTINCT FROM profile.role THEN
        INSERT INTO public.audit_logs(table_name,record_id,action_type,old_values,new_values,user_id)
        VALUES ('user_roles',p_user_id,'update',
            jsonb_build_object('roles',previous_roles,'primary_role',profile.role),
            jsonb_build_object('roles',selected_roles,'primary_role',primary_role),auth.uid());
    END IF;
END;
$$;

COMMIT;
