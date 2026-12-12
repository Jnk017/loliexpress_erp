CREATE FUNCTION public.admin_update_user_profile_site(
    p_user_id uuid,p_full_name text,p_phone text,p_company_name text,
    p_primary_role text,p_roles text[],p_warehouse_id uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT public.has_rbac_permission('users.manage_roles') THEN
        RAISE EXCEPTION 'Profile administration denied' USING ERRCODE='42501';
    END IF;
    PERFORM 1 FROM public.warehouse_locations WHERE id=p_warehouse_id AND is_active FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active warehouse required' USING ERRCODE='22023';
    END IF;
    PERFORM public.admin_update_user_roles(
        p_user_id,p_full_name,p_phone,p_company_name,p_primary_role,p_roles);
    UPDATE public.user_profiles SET warehouse_id=p_warehouse_id WHERE id=p_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profile unavailable' USING ERRCODE='P0002';
    END IF;
    UPDATE public.customers SET warehouse_id=p_warehouse_id
    WHERE user_id=p_user_id AND warehouse_id IS DISTINCT FROM p_warehouse_id;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_update_user_profile_site(uuid,text,text,text,text,text[],uuid)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_update_user_profile_site(uuid,text,text,text,text,text[],uuid)
TO authenticated;

CREATE FUNCTION public.validate_customer_site()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.warehouse_id IS NOT DISTINCT FROM OLD.warehouse_id
       AND NEW.user_id IS NOT DISTINCT FROM OLD.user_id THEN RETURN NEW; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.warehouse_locations w
        WHERE w.id=NEW.warehouse_id AND w.is_active) THEN
        RAISE EXCEPTION 'Active warehouse required' USING ERRCODE='22023';
    END IF;
    IF NEW.user_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.user_profiles u WHERE u.id=NEW.user_id
        AND u.warehouse_id=NEW.warehouse_id
    ) THEN
        RAISE EXCEPTION 'Customer and B2B account warehouses must match' USING ERRCODE='22023';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_customer_site() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER zz_validate_customer_site
BEFORE INSERT OR UPDATE OF user_id,warehouse_id ON public.customers
FOR EACH ROW EXECUTE FUNCTION public.validate_customer_site();
