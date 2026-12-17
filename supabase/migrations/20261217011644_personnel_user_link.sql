ALTER TABLE public.personnel_employees ADD COLUMN user_id uuid
  UNIQUE REFERENCES public.user_profiles(id) ON DELETE SET NULL;

CREATE FUNCTION public.link_personnel_account(p_user_id uuid,p_employee_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE profile public.user_profiles; existing uuid; target public.personnel_employees;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('users.manage_roles') THEN
    RAISE EXCEPTION 'Personnel account link denied' USING ERRCODE='42501';
  END IF;
  SELECT * INTO profile FROM public.user_profiles WHERE id=p_user_id AND is_active FOR UPDATE;
  IF NOT FOUND OR nullif(btrim(profile.email),'') IS NULL THEN
    RAISE EXCEPTION 'Active account required' USING ERRCODE='22023';
  END IF;
  SELECT e.id INTO existing FROM public.personnel_employees e WHERE e.user_id=p_user_id;
  IF existing IS NOT NULL THEN
    IF p_employee_id IS NULL OR p_employee_id=existing THEN RETURN existing; END IF;
    RAISE EXCEPTION 'Account already linked' USING ERRCODE='22023';
  END IF;
  IF p_employee_id IS NOT NULL THEN
    SELECT * INTO target FROM public.personnel_employees WHERE id=p_employee_id AND is_active FOR UPDATE;
    IF NOT FOUND OR target.user_id IS NOT NULL
       OR (nullif(btrim(target.email),'') IS NOT NULL
        AND lower(btrim(target.email))<>lower(btrim(profile.email)))
    THEN RAISE EXCEPTION 'Employee must be unlinked and match the account email' USING ERRCODE='22023'; END IF;
    UPDATE public.personnel_employees SET user_id=p_user_id,
      email=profile.email,phone=coalesce(phone,profile.phone)
      WHERE id=target.id RETURNING id INTO existing;
  ELSE
    IF EXISTS (SELECT FROM public.personnel_employees WHERE lower(btrim(email))=lower(btrim(profile.email))) THEN
      RAISE EXCEPTION 'Select the existing employee to avoid a duplicate' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.personnel_employees(user_id,employee_code,full_name,email,phone,warehouse_id)
    VALUES(p_user_id,'USR-'||p_user_id::text,left(coalesce(nullif(btrim(profile.full_name),''),profile.email),160),
      profile.email,profile.phone,profile.warehouse_id)
    RETURNING id INTO existing;
  END IF;
  RETURN existing;
END;
$$;

CREATE FUNCTION public.link_personnel_account_by_email(p_employee_id uuid,p_email text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE account_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_rbac_permission('users.manage_roles') THEN
    RAISE EXCEPTION 'Personnel account link denied' USING ERRCODE='42501';
  END IF;
  SELECT id INTO STRICT account_id FROM public.user_profiles WHERE is_active
    AND lower(btrim(email))=lower(btrim(p_email));
  RETURN public.link_personnel_account(account_id,p_employee_id);
END;
$$;

REVOKE ALL ON FUNCTION public.link_personnel_account(uuid,uuid),
  public.link_personnel_account_by_email(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.link_personnel_account(uuid,uuid),
  public.link_personnel_account_by_email(uuid,text) TO authenticated;
