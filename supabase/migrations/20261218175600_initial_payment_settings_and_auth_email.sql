GRANT INSERT ON public.invoice_payment_settings TO authenticated;

CREATE POLICY payment_settings_insert ON public.invoice_payment_settings
  FOR INSERT TO authenticated
  WITH CHECK (public.has_rbac_permission('settings.manage'));

CREATE FUNCTION public.sync_profile_confirmed_auth_email()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  UPDATE public.user_profiles
  SET email=NEW.email
  WHERE id=NEW.id AND email IS DISTINCT FROM NEW.email;
  RETURN NEW;
END
$$;

REVOKE ALL ON FUNCTION public.sync_profile_confirmed_auth_email()
FROM PUBLIC,anon,authenticated;

-- GoTrue stores pending requests separately and updates email upon completion.
CREATE TRIGGER sync_profile_confirmed_auth_email
AFTER UPDATE OF email ON auth.users
FOR EACH ROW
WHEN (OLD.email IS DISTINCT FROM NEW.email
      AND NEW.email IS NOT NULL AND NEW.email_confirmed_at IS NOT NULL)
EXECUTE FUNCTION public.sync_profile_confirmed_auth_email();
