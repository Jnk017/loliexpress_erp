BEGIN;

INSERT INTO public.roles(code,label,legacy_role) VALUES
 ('site_manager','Gérant de site',NULL);
UPDATE public.roles SET label='Manager global' WHERE code='manager';
INSERT INTO public.role_permissions(role_code,permission_code)
 SELECT 'site_manager',p.code FROM public.permissions p
 WHERE p.code IN ('sales.backoffice','orders.fulfill','stock.read','purchases.receive','finance.expenses.request');

CREATE TABLE public.user_warehouses (
 user_id uuid NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
 warehouse_id uuid NOT NULL REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT,
 PRIMARY KEY (user_id,warehouse_id)
);
CREATE INDEX user_warehouses_warehouse_idx ON public.user_warehouses(warehouse_id);
ALTER TABLE public.user_warehouses ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.user_warehouses FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.user_warehouses TO authenticated;
CREATE POLICY user_warehouses_read ON public.user_warehouses FOR SELECT TO authenticated
 USING (user_id=(SELECT auth.uid()) OR (SELECT public.has_rbac_permission('users.manage_roles')));

INSERT INTO public.user_warehouses(user_id,warehouse_id)
 SELECT u.id,u.warehouse_id FROM public.user_profiles u
 WHERE u.warehouse_id IS NOT NULL AND NOT EXISTS (
   SELECT 1 FROM public.user_roles r WHERE r.user_id=u.id AND r.role_code IN ('admin','manager','comptable')
 );

-- This predicate affects scope only. Existing approval predicates retain their
-- Admin/Manager meaning, and existing module permissions remain in force.
CREATE FUNCTION public.has_cross_site_visibility()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT public.has_global_warehouse_access() OR EXISTS (
   SELECT 1 FROM public.user_profiles u JOIN public.user_roles r ON r.user_id=u.id
   WHERE u.id=auth.uid() AND u.is_active AND NOT coalesce(u.must_change_password,false)
     AND r.role_code='comptable'
 )
$$;

CREATE OR REPLACE FUNCTION public.can_access_warehouse(p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT public.has_cross_site_visibility() OR EXISTS (
   SELECT 1 FROM public.user_warehouses a
   JOIN public.user_profiles u ON u.id=a.user_id
   JOIN public.warehouse_locations w ON w.id=a.warehouse_id AND w.is_active
   WHERE a.user_id=auth.uid() AND a.warehouse_id=p_site
     AND u.is_active AND NOT coalesce(u.must_change_password,false)
 )
$$;

CREATE OR REPLACE FUNCTION public.assigned_warehouse()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT u.warehouse_id FROM public.user_profiles u
 JOIN public.warehouse_locations w ON w.id=u.warehouse_id AND w.is_active
 WHERE u.id=auth.uid() AND u.is_active AND NOT coalesce(u.must_change_password,false)
   AND public.can_access_warehouse(u.warehouse_id)
$$;

CREATE FUNCTION public.list_accessible_warehouses()
RETURNS TABLE(id uuid,name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT w.id,w.name::text FROM public.warehouse_locations w
 WHERE w.is_active AND public.can_access_warehouse(w.id) ORDER BY w.name,w.id
$$;
REVOKE ALL ON FUNCTION public.has_cross_site_visibility(),public.list_accessible_warehouses()
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.has_cross_site_visibility(),public.list_accessible_warehouses()
 TO authenticated;

CREATE FUNCTION public.validate_user_warehouse_assignment(p_roles text[], p_warehouse_ids uuid[])
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE global_scope boolean;
        site_limit integer;
        site_count integer := cardinality(p_warehouse_ids);
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_rbac_permission('users.manage_roles') THEN
   RAISE EXCEPTION 'Profile administration denied' USING ERRCODE='42501';
 END IF;
 IF p_roles IS NULL OR p_warehouse_ids IS NULL OR
    EXISTS(SELECT FROM unnest(p_roles) x(code) WHERE NOT EXISTS (
      SELECT FROM public.roles r WHERE r.code=x.code))
 THEN RAISE EXCEPTION 'Invalid user roles' USING ERRCODE='22023'; END IF;
 global_scope := p_roles && ARRAY['admin','manager','comptable'];
 site_limit := CASE WHEN 'sales_rep'=ANY(p_roles) AND NOT
   p_roles && ARRAY['site_manager','cashier','warehouse_staff','b2b_customer'] THEN NULL ELSE 1 END;
 IF (global_scope AND site_count<>0)
    OR (NOT global_scope AND cardinality(p_roles)>0 AND site_count=0)
    OR (NOT global_scope AND cardinality(p_roles)=0 AND site_count<>0)
    OR (site_limit IS NOT NULL AND site_count>site_limit)
    OR site_count<>(SELECT count(DISTINCT x.id) FROM unnest(p_warehouse_ids) x(id)
                    JOIN public.warehouse_locations w ON w.id=x.id AND w.is_active)
 THEN RAISE EXCEPTION 'Invalid warehouse assignment' USING ERRCODE='22023'; END IF;
END;
$$;

CREATE FUNCTION public.admin_update_user_access(
 p_user_id uuid,p_full_name text,p_phone text,p_company_name text,
 p_primary_role text,p_roles text[],p_warehouse_ids uuid[]
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE previous_default uuid;
        selected_default uuid;
        previous_sites uuid[];
        selected_sites uuid[];
BEGIN
 PERFORM public.validate_user_warehouse_assignment(p_roles,p_warehouse_ids);
 PERFORM 1 FROM public.warehouse_locations WHERE id=ANY(p_warehouse_ids) AND is_active FOR SHARE;
 PERFORM public.validate_user_warehouse_assignment(p_roles,p_warehouse_ids);

 -- The role helper serializes admin edits and protects the current admin.
 PERFORM public.admin_update_user_roles(
   p_user_id,p_full_name,p_phone,p_company_name,p_primary_role,p_roles);
 SELECT u.warehouse_id INTO previous_default FROM public.user_profiles u WHERE u.id=p_user_id;
 SELECT coalesce(array_agg(a.warehouse_id ORDER BY a.warehouse_id),ARRAY[]::uuid[]) INTO previous_sites
 FROM public.user_warehouses a WHERE a.user_id=p_user_id;
 SELECT coalesce(array_agg(w.id ORDER BY w.id),ARRAY[]::uuid[]) INTO selected_sites
 FROM unnest(p_warehouse_ids) AS w(id);
 selected_default := CASE WHEN previous_default=ANY(p_warehouse_ids)
    THEN previous_default ELSE p_warehouse_ids[1] END;
 IF selected_default IS NULL AND p_roles && ARRAY['admin','manager','comptable'] THEN
   -- Preserve an existing operation default. It never confers membership.
   selected_default := previous_default;
 END IF;
 IF selected_default IS NULL AND EXISTS(SELECT FROM public.customers WHERE user_id=p_user_id)
 THEN RAISE EXCEPTION 'Linked B2B profile requires an active site' USING ERRCODE='22023'; END IF;

 DELETE FROM public.user_warehouses WHERE user_id=p_user_id AND NOT warehouse_id=ANY(selected_sites);
 INSERT INTO public.user_warehouses(user_id,warehouse_id)
 SELECT p_user_id,unnest(selected_sites) ON CONFLICT DO NOTHING;
 UPDATE public.user_profiles SET warehouse_id=selected_default WHERE id=p_user_id;
 IF selected_default IS NOT NULL THEN
   UPDATE public.customers SET warehouse_id=selected_default
   WHERE user_id=p_user_id AND warehouse_id IS DISTINCT FROM selected_default;
 END IF;
 IF previous_sites IS DISTINCT FROM selected_sites OR previous_default IS DISTINCT FROM selected_default THEN
   INSERT INTO public.audit_logs(table_name,record_id,action_type,old_values,new_values,user_id)
   VALUES ('user_warehouses',p_user_id,'update',
      jsonb_build_object('sites',previous_sites,'default_site',previous_default),
      jsonb_build_object('sites',selected_sites,'default_site',selected_default),auth.uid());
 END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_update_user_roles(uuid,text,text,text,text,text[])
 FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.validate_user_warehouse_assignment(text[],uuid[]),
 public.admin_update_user_access(uuid,text,text,text,text,text[],uuid[])
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.validate_user_warehouse_assignment(text[],uuid[]),
 public.admin_update_user_access(uuid,text,text,text,text,text[],uuid[]) TO authenticated;

-- Existing single-site clients can still update profiles without dropping
-- secondary sites. A multi-site reassignment requires the new form.
CREATE OR REPLACE FUNCTION public.admin_update_user_profile_site(
 p_user_id uuid,p_full_name text,p_phone text,p_company_name text,
 p_primary_role text,p_roles text[],p_warehouse_id uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE sites uuid[];
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_rbac_permission('users.manage_roles') THEN
   RAISE EXCEPTION 'Profile administration denied' USING ERRCODE='42501';
 END IF;
 SELECT array_agg(a.warehouse_id ORDER BY a.warehouse_id) INTO sites
 FROM public.user_warehouses a WHERE a.user_id=p_user_id;
 IF p_roles && ARRAY['admin','manager','comptable'] OR cardinality(p_roles)=0 THEN
   sites := ARRAY[]::uuid[];
 ELSIF cardinality(sites)>1 THEN
   IF p_warehouse_id IS DISTINCT FROM
      (SELECT u.warehouse_id FROM public.user_profiles u WHERE u.id=p_user_id) THEN
     RAISE EXCEPTION 'Use the multi-site editor' USING ERRCODE='22023';
   END IF;
 ELSE
   sites := ARRAY[p_warehouse_id];
 END IF;
 PERFORM public.admin_update_user_access(p_user_id,p_full_name,p_phone,p_company_name,
    p_primary_role,p_roles,sites);
END;
$$;

-- Sales reps may pick any assigned site when a POS-capable profile creates
-- a customer. The restrictive site policy still applies independently.
ALTER POLICY pos_create_customer_at_assigned_warehouse ON public.customers
 WITH CHECK (public.has_rbac_permission('sales.pos')
   AND public.has_rbac_permission('customers.manage')
   AND public.can_access_warehouse(warehouse_id)
   AND is_active AND user_id IS NULL AND commercial_id IS NULL);

COMMIT;
