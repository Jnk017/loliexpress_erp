CREATE OR REPLACE FUNCTION public.save_assistant_configuration(
  p_base_url text, p_model text, p_api_key text DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE secret_id uuid; old_config jsonb; config jsonb;
BEGIN
  IF NOT public.has_rbac_permission('users.manage_roles') THEN
    RAISE EXCEPTION 'Assistant settings denied' USING ERRCODE = '42501';
  END IF;
  IF p_base_url IS NULL OR char_length(p_base_url) > 300
    OR p_base_url !~ '^https://([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}(/[A-Za-z0-9_-]+)*$'
    OR coalesce(p_model, '') !~ '^[A-Za-z0-9_.:/-]{1,128}$'
    OR (p_api_key IS NOT NULL AND (char_length(p_api_key) NOT BETWEEN 8 AND 2048
                                   OR p_api_key ~ '[[:space:][:cntrl:]]')) THEN
    RAISE EXCEPTION 'Invalid assistant provider' USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('loliexpress_assistant_provider', 0));
  SELECT id, decrypted_secret::jsonb INTO secret_id, old_config
    FROM vault.decrypted_secrets WHERE name = 'loliexpress_assistant_provider';
  IF p_api_key IS NULL AND (old_config->>'base_url' IS DISTINCT FROM p_base_url
      OR nullif(old_config->>'api_key', '') IS NULL) THEN
    RAISE EXCEPTION 'A key is required for this provider' USING ERRCODE = '22023';
  END IF;
  config := jsonb_build_object('base_url', p_base_url, 'model', p_model,
      'api_key', coalesce(p_api_key, old_config->>'api_key'));
  IF secret_id IS NULL THEN
    PERFORM vault.create_secret(config::text, 'loliexpress_assistant_provider');
  ELSE
    PERFORM vault.update_secret(secret_id, config::text);
  END IF;
END;
$$;
