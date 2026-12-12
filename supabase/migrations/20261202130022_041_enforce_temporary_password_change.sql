CREATE FUNCTION public.finish_password_change_from_auth()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  UPDATE public.user_profiles SET must_change_password = false
  WHERE id = NEW.id AND is_active AND must_change_password;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.finish_password_change_from_auth() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER finish_password_change_from_auth
AFTER UPDATE OF encrypted_password ON auth.users
FOR EACH ROW WHEN (
  OLD.encrypted_password IS DISTINCT FROM NEW.encrypted_password
  AND NEW.encrypted_password IS NOT NULL AND NEW.encrypted_password <> ''
)
EXECUTE FUNCTION public.finish_password_change_from_auth();

CREATE OR REPLACE FUNCTION public.complete_password_setup()
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.user_profiles
    WHERE id = auth.uid() AND is_active AND NOT must_change_password
  ) THEN
    RAISE EXCEPTION 'Active profile with changed password required' USING ERRCODE = '42501';
  END IF;
  RETURN true;
END;
$$;
