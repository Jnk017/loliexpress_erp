BEGIN;

CREATE TABLE public.security_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_type text NOT NULL,
    actor_id uuid REFERENCES public.user_profiles(id) ON DELETE SET NULL,
    success boolean NOT NULL,
    ip_address inet,
    user_agent text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.security_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.security_events FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.security_events TO authenticated;
GRANT SELECT, INSERT ON public.security_events TO service_role;

CREATE POLICY security_events_admin_read ON public.security_events
    FOR SELECT TO authenticated
    USING ((SELECT public.has_rbac_permission('security.admin')));

INSERT INTO public.system_configuration
    (config_key, config_value, config_type, description, category)
VALUES (
    'bootstrap_admin_enabled', 'false', 'boolean',
    'Enable temporarily for initial administrator bootstrap on a controlled instance',
    'security'
)
ON CONFLICT (config_key) DO NOTHING;

COMMIT;
