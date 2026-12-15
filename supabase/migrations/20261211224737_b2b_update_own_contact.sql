CREATE FUNCTION public.update_b2b_contact(
    p_contact text, p_email text, p_phone text, p_address text
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    updated_customer uuid;
BEGIN
    IF actor IS NULL OR NOT public.has_rbac_permission('customer.portal') THEN
        RAISE EXCEPTION 'Accès au compte client refusé' USING ERRCODE = '42501';
    END IF;
    IF coalesce(length(btrim(p_contact)), 0) NOT BETWEEN 1 AND 160
       OR coalesce(length(btrim(p_phone)), 0) NOT BETWEEN 1 AND 64
       OR length(coalesce(p_email, '')) > 254
       OR length(coalesce(p_address, '')) > 500
       OR (nullif(btrim(p_email), '') IS NOT NULL
           AND btrim(p_email) !~ '^[^[:space:]@]+@[^[:space:]@]+$') THEN
        RAISE EXCEPTION 'Coordonnées invalides' USING ERRCODE = '22023';
    END IF;

    UPDATE public.customers
       SET contact_person = btrim(p_contact),
           email = nullif(btrim(p_email), ''),
           phone = btrim(p_phone),
           address = nullif(btrim(p_address), '')
     WHERE user_id = actor AND is_active IS TRUE
     RETURNING id INTO updated_customer;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Compte client actif introuvable' USING ERRCODE = '42501';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.update_b2b_contact(text,text,text,text)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_b2b_contact(text,text,text,text)
TO authenticated;
