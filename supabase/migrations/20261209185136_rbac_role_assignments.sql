BEGIN;

CREATE TABLE public.roles (
    code text PRIMARY KEY,
    label text NOT NULL,
    legacy_role public.user_role UNIQUE
);

CREATE TABLE public.permissions (
    code text PRIMARY KEY
);

CREATE TABLE public.role_permissions (
    role_code text NOT NULL REFERENCES public.roles(code),
    permission_code text NOT NULL REFERENCES public.permissions(code),
    PRIMARY KEY (role_code, permission_code)
);

CREATE TABLE public.user_roles (
    user_id uuid NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
    role_code text NOT NULL REFERENCES public.roles(code),
    PRIMARY KEY (user_id, role_code)
);
CREATE INDEX user_roles_role_code_idx ON public.user_roles(role_code);

INSERT INTO public.roles(code,label,legacy_role) VALUES
    ('admin','Super admin','admin'),
    ('manager','Gérant',NULL),
    ('sales_rep','Délégué commercial','sales_rep'),
    ('comptable','Comptable / RH','comptable'),
    ('cashier','Caissier',NULL),
    ('warehouse_staff','Magasinier','warehouse_staff'),
    ('waiter','Serveur',NULL),
    ('chef','Chef cuisinier',NULL),
    ('acheteur','Acheteur','acheteur'),
    ('delivery_agent','Agent de livraison','delivery_agent'),
    ('b2b_customer','Client B2B','b2b_customer');

-- The permissions are the target matrix. Existing module boundaries continue
-- to use the legacy primary role until each boundary is migrated and verified.
INSERT INTO public.permissions(code) VALUES
    ('users.manage_roles'),('settings.manage'),('audit.read'),
    ('customers.assigned'),('customers.manage'),('catalog.read'),('catalog.manage'),
    ('orders.assigned'),('sales.pos'),('invoices.manage'),
    ('purchases.manage'),('purchases.receive'),('stock.read'),('stock.manage'),
    ('finance.reports'),('finance.rebates'),('finance.treasury'),('finance.fx_report'),
    ('personnel.manage'),('fx.counter'),('restaurant.pos'),('restaurant.kds'),
    ('restaurant.manage'),('restaurant.approve_cancellation'),
    ('deliveries.assigned'),('customer.portal');

INSERT INTO public.role_permissions(role_code,permission_code)
SELECT 'admin',code FROM public.permissions
UNION ALL
SELECT 'manager',code FROM public.permissions
WHERE code NOT IN ('users.manage_roles','customer.portal')
UNION ALL
SELECT r.code, unnest(r.permissions)
FROM (VALUES
    ('sales_rep', ARRAY['customers.assigned','catalog.read','orders.assigned','stock.read']),
    ('comptable', ARRAY['finance.reports','finance.rebates','personnel.manage','finance.treasury','finance.fx_report']),
    ('cashier', ARRAY['sales.pos','invoices.manage','customers.manage','fx.counter']),
    ('warehouse_staff', ARRAY['purchases.receive','stock.read','stock.manage']),
    ('waiter', ARRAY['restaurant.pos']),
    ('chef', ARRAY['restaurant.kds']),
    ('acheteur', ARRAY['purchases.manage','catalog.read']),
    ('delivery_agent', ARRAY['deliveries.assigned']),
    ('b2b_customer', ARRAY['customer.portal'])
) r(code,permissions);

ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.roles,public.permissions,public.role_permissions,public.user_roles
    FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.roles,public.user_roles TO authenticated;
CREATE POLICY roles_admin_read ON public.roles FOR SELECT TO authenticated
    USING ((SELECT public.is_admin()));
CREATE POLICY user_roles_owner_or_admin_read ON public.user_roles FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()) OR (SELECT public.is_admin()));

INSERT INTO public.user_roles(user_id,role_code)
SELECT p.id,r.code FROM public.user_profiles p JOIN public.roles r ON r.legacy_role=p.role;

-- Keep existing invitation and first-admin provisioning compatible.
CREATE FUNCTION public.sync_legacy_profile_role()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF OLD.role IS NOT DISTINCT FROM NEW.role THEN RETURN NEW; END IF;
        DELETE FROM public.user_roles u USING public.roles r
        WHERE u.user_id=NEW.id AND u.role_code=r.code AND r.legacy_role=OLD.role;
    END IF;
    INSERT INTO public.user_roles(user_id,role_code)
    SELECT NEW.id,r.code FROM public.roles r WHERE r.legacy_role=NEW.role
    ON CONFLICT DO NOTHING;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.sync_legacy_profile_role() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER sync_legacy_profile_role AFTER INSERT OR UPDATE OF role ON public.user_profiles
FOR EACH ROW EXECUTE FUNCTION public.sync_legacy_profile_role();

CREATE FUNCTION public.admin_update_user_roles(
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
       coalesce(cardinality(p_roles),0) NOT BETWEEN 1 AND 11 OR
       EXISTS (SELECT 1 FROM unnest(p_roles) input(code)
               WHERE NOT EXISTS (SELECT 1 FROM public.roles r WHERE r.code=input.code)) THEN
        RAISE EXCEPTION 'Invalid profile or role selection' USING ERRCODE='22023';
    END IF;
    SELECT legacy_role INTO primary_role FROM public.roles WHERE code=p_primary_role;
    IF primary_role IS NULL OR NOT (p_primary_role=ANY(p_roles))
        OR (('admin'=ANY(p_roles)) <> (primary_role='admin')) THEN
        RAISE EXCEPTION 'Select a compatible primary role' USING ERRCODE='22023';
    END IF;
    SELECT * INTO STRICT profile FROM public.user_profiles WHERE id=p_user_id FOR UPDATE;
    SELECT coalesce(array_agg(role_code ORDER BY role_code),ARRAY[]::text[]) INTO previous_roles
    FROM public.user_roles WHERE user_id=p_user_id;
    SELECT array_agg(DISTINCT input.code ORDER BY input.code) INTO selected_roles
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
REVOKE ALL ON FUNCTION public.admin_update_user_roles(uuid,text,text,text,text,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.admin_update_user_roles(uuid,text,text,text,text,text[]) TO authenticated;

COMMIT;
