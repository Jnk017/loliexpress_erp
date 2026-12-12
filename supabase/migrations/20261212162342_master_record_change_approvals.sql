ALTER TYPE public.notification_type ADD VALUE IF NOT EXISTS 'change_request';

BEGIN;
INSERT INTO public.permissions(code) VALUES ('changes.review');
INSERT INTO public.role_permissions(role_code,permission_code)
VALUES ('admin','changes.review'),('manager','changes.review');

CREATE TABLE public.master_record_change_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    entity text NOT NULL CHECK (entity IN ('customer','product','employee','supplier')),
    entity_id uuid NOT NULL,
    label text NOT NULL,
    requester_id uuid REFERENCES public.user_profiles(id) ON DELETE SET NULL,
    patch jsonb NOT NULL,
    baseline jsonb NOT NULL,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
    created_at timestamptz NOT NULL DEFAULT now(),
    decided_by uuid REFERENCES public.user_profiles(id) ON DELETE SET NULL,
    decided_at timestamptz,
    decision_note text
);
CREATE UNIQUE INDEX one_pending_master_record_change
    ON public.master_record_change_requests(entity,entity_id) WHERE status='pending';
ALTER TABLE public.master_record_change_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.master_record_change_requests FROM PUBLIC,anon,authenticated;

CREATE POLICY customer_master_update_review ON public.customers
AS RESTRICTIVE FOR UPDATE TO authenticated
USING (public.has_global_warehouse_access()) WITH CHECK (public.has_global_warehouse_access());
CREATE POLICY product_master_update_review ON public.products
AS RESTRICTIVE FOR UPDATE TO authenticated
USING (public.has_global_warehouse_access()) WITH CHECK (public.has_global_warehouse_access());

CREATE POLICY supplier_master_update_review ON public.suppliers
AS RESTRICTIVE FOR UPDATE TO authenticated
USING (public.has_global_warehouse_access()) WITH CHECK (public.has_global_warehouse_access());

ALTER FUNCTION public.save_personnel_profile(uuid,jsonb,jsonb) RENAME TO apply_personnel_profile;
REVOKE ALL ON FUNCTION public.apply_personnel_profile(uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.save_personnel_profile(p_id uuid,p_profile jsonb,p_fixed_payments jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF NOT public.has_global_warehouse_access() THEN
        RAISE EXCEPTION 'Employee changes require approval' USING ERRCODE='42501';
    END IF;
    RETURN public.apply_personnel_profile(p_id,p_profile,p_fixed_payments);
END;
$$;
REVOKE ALL ON FUNCTION public.save_personnel_profile(uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.save_personnel_profile(uuid,jsonb,jsonb) TO authenticated;

CREATE FUNCTION public.read_master_record_for_change(p_entity text,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE record_data jsonb;
BEGIN
    IF auth.uid() IS NULL THEN RETURN NULL; END IF;
    CASE p_entity
    WHEN 'customer' THEN
        SELECT to_jsonb(c) INTO record_data FROM public.customers c
        WHERE c.id=p_id AND public.can_access_warehouse(c.warehouse_id)
          AND (public.has_global_warehouse_access()
            OR (public.has_rbac_permission('customers.assigned') AND c.commercial_id=auth.uid())
            OR (public.has_rbac_permission('customers.manage') AND c.is_active));
    WHEN 'product' THEN
        SELECT to_jsonb(p) INTO record_data FROM public.products p
        WHERE p.id=p_id AND (public.has_rbac_permission('catalog.manage')
          OR (p.is_active AND public.has_rbac_permission('stock.manage')));
    WHEN 'supplier' THEN
        SELECT to_jsonb(s) INTO record_data FROM public.suppliers s
        WHERE s.id=p_id AND public.has_rbac_permission('purchases.manage') AND s.is_active;
    WHEN 'employee' THEN
        SELECT to_jsonb(e) INTO record_data FROM public.personnel_employees e
        WHERE e.id=p_id AND public.has_rbac_permission('personnel.manage')
          AND public.can_access_warehouse(e.warehouse_id);
        IF FOUND THEN
            record_data := record_data || jsonb_build_object('fixed_payments',coalesce((
              SELECT jsonb_agg(jsonb_build_object('category_id',f.category_id,
                  'amount',f.amount,'currency',f.currency) ORDER BY f.category_id)
              FROM public.personnel_fixed_payments f WHERE f.employee_id=p_id
            ),'[]'::jsonb));
        END IF;
    ELSE RETURN NULL;
    END CASE;
    RETURN record_data;
END;
$$;
REVOKE ALL ON FUNCTION public.read_master_record_for_change(text,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.submit_master_record_change(p_entity text,p_id uuid,p_patch jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE baseline jsonb;
        allowed text[];
        request_id uuid;
BEGIN
    IF auth.uid() IS NULL OR public.has_global_warehouse_access() THEN
        RAISE EXCEPTION 'Change request denied' USING ERRCODE='42501';
    END IF;
    baseline := public.read_master_record_for_change(p_entity,p_id);
    IF baseline IS NULL THEN RAISE EXCEPTION 'Record unavailable' USING ERRCODE='42501'; END IF;
    allowed := CASE p_entity
      WHEN 'customer' THEN ARRAY['company_name','contact_person','phone','email','address','city','commune','quartier','postal_code','warehouse_id']
      WHEN 'product' THEN
        CASE WHEN public.has_rbac_permission('catalog.manage')
          THEN ARRAY['name','sku','unit_price','currency','unit_of_measure','is_kitchen_ingredient',
            'inventory_packaging','min_stock_level','barcode','description','category_id','supplier_id','image_url']
          ELSE ARRAY['name','sku','unit_of_measure','inventory_packaging','min_stock_level','barcode','description'] END
      WHEN 'supplier' THEN ARRAY['company_name','contact_person','phone','email','address','city','country']
      WHEN 'employee' THEN ARRAY['employee_code','full_name','job_title','email','phone','address',
        'emergency_contact','contract_type','hired_on','warehouse_id','fixed_payments']
    END;
    IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' OR p_patch='{}' OR octet_length(p_patch::text)>16384
       OR EXISTS (SELECT FROM jsonb_object_keys(p_patch) AS fields(key) WHERE NOT (key=ANY(allowed))) THEN
        RAISE EXCEPTION 'Invalid change fields' USING ERRCODE='22023';
    END IF;
    IF p_patch ? 'warehouse_id' AND (p_patch->>'warehouse_id') IS DISTINCT FROM baseline->>'warehouse_id' THEN
        RAISE EXCEPTION 'Warehouse reassignment requires a manager' USING ERRCODE='42501';
    END IF;
    IF p_entity='product' AND p_patch ? 'image_url' THEN
        IF (p_patch->>'image_url') IS DISTINCT FROM baseline->>'image_url' THEN
            RAISE EXCEPTION 'Photo must be changed by a manager' USING ERRCODE='42501';
        END IF;
    END IF;
    IF p_entity='employee' AND p_patch ? 'fixed_payments'
       AND jsonb_typeof(p_patch->'fixed_payments')='array' THEN
        p_patch := jsonb_set(p_patch,'{fixed_payments}',coalesce((
          SELECT jsonb_agg(item ORDER BY item->>'category_id')
          FROM jsonb_array_elements(p_patch->'fixed_payments') item
        ),'[]'::jsonb));
    END IF;
    SELECT coalesce(jsonb_object_agg(key,value),'{}'::jsonb) INTO p_patch
      FROM jsonb_each(p_patch) WHERE value IS DISTINCT FROM coalesce(baseline->key,'null'::jsonb);
    IF p_patch='{}' THEN
        RAISE EXCEPTION 'No changes requested' USING ERRCODE='P0003';
    END IF;
    INSERT INTO public.master_record_change_requests(entity,entity_id,label,requester_id,patch,baseline)
    VALUES(p_entity,p_id,coalesce(baseline->>'company_name',baseline->>'name',baseline->>'full_name'),
           auth.uid(),p_patch,baseline) RETURNING id INTO request_id;
    RETURN request_id;
END;
$$;

CREATE FUNCTION public.master_record_change_pending(p_entity text,p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.master_record_change_requests
       WHERE entity=p_entity AND entity_id=p_id AND status='pending') THEN RETURN false; END IF;
    RETURN public.read_master_record_for_change(p_entity,p_id) IS NOT NULL;
END;
$$;

CREATE FUNCTION public.list_master_record_changes()
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF NOT (public.has_global_warehouse_access() AND public.has_rbac_permission('changes.review')) THEN
        RAISE EXCEPTION 'Review denied' USING ERRCODE='42501';
    END IF;
    RETURN QUERY SELECT jsonb_build_object('id',r.id,'entity',r.entity,'label',r.label,
        'patch',r.patch,'before', (SELECT jsonb_object_agg(k,r.baseline->k) FROM jsonb_object_keys(r.patch) k),
        'created_at',r.created_at,'requester',u.full_name)
    FROM public.master_record_change_requests r LEFT JOIN public.user_profiles u ON u.id=r.requester_id
    WHERE r.status='pending' ORDER BY r.created_at,r.id LIMIT 100;
END;
$$;

CREATE FUNCTION public.decide_master_record_change(p_id uuid,p_approve boolean,p_note text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE req public.master_record_change_requests;
        current_data jsonb;
        desired jsonb;
        c public.customers;
        p public.products;
        s public.suppliers;
BEGIN
    IF NOT (public.has_global_warehouse_access() AND public.has_rbac_permission('changes.review')) THEN
        RAISE EXCEPTION 'Review denied' USING ERRCODE='42501';
    END IF;
    IF p_approve IS NULL OR length(coalesce(p_note,''))>500 THEN
        RAISE EXCEPTION 'Invalid decision' USING ERRCODE='22023';
    END IF;
    SELECT * INTO req FROM public.master_record_change_requests WHERE id=p_id FOR UPDATE;
    IF NOT FOUND OR req.status<>'pending' THEN
        RAISE EXCEPTION 'Request already decided or missing' USING ERRCODE='P0002';
    END IF;
    IF p_approve THEN
        CASE req.entity
          WHEN 'customer' THEN PERFORM 1 FROM public.customers WHERE id=req.entity_id FOR UPDATE;
          WHEN 'product' THEN PERFORM 1 FROM public.products WHERE id=req.entity_id FOR UPDATE;
          WHEN 'supplier' THEN PERFORM 1 FROM public.suppliers WHERE id=req.entity_id FOR UPDATE;
          WHEN 'employee' THEN PERFORM 1 FROM public.personnel_employees WHERE id=req.entity_id FOR UPDATE;
        END CASE;
        current_data := public.read_master_record_for_change(req.entity,req.entity_id);
        IF current_data IS NULL
           OR current_data->'warehouse_id' IS DISTINCT FROM req.baseline->'warehouse_id'
           OR current_data->'is_active' IS DISTINCT FROM req.baseline->'is_active'
           OR EXISTS (SELECT FROM jsonb_object_keys(req.patch) AS fields(key)
             WHERE current_data->key IS DISTINCT FROM req.baseline->key) THEN
            RAISE EXCEPTION 'Record changed since submission' USING ERRCODE='40001';
        END IF;
        desired := current_data || req.patch;
        CASE req.entity
        WHEN 'customer' THEN
            c := jsonb_populate_record(NULL::public.customers,desired);
            IF coalesce(length(btrim(c.company_name)),0)=0 OR coalesce(length(btrim(c.contact_person)),0)=0
               OR coalesce(length(btrim(c.phone)),0)=0 THEN
                RAISE EXCEPTION 'Invalid customer' USING ERRCODE='22023';
            END IF;
            UPDATE public.customers SET company_name=c.company_name,contact_person=c.contact_person,
              phone=c.phone,email=c.email,address=c.address,city=c.city,commune=c.commune,
              quartier=c.quartier,postal_code=c.postal_code WHERE id=req.entity_id;
        WHEN 'product' THEN
            p := jsonb_populate_record(NULL::public.products,desired);
            IF coalesce(length(btrim(p.name)),0)=0 OR coalesce(length(btrim(p.sku)),0)=0
               OR p.unit_price IS NULL OR p.unit_price<0 OR p.unit_price::text IN ('NaN','Infinity','-Infinity')
               OR p.currency NOT IN ('CDF','USD') OR p.min_stock_level<0 THEN
                RAISE EXCEPTION 'Invalid product' USING ERRCODE='22023';
            END IF;
            UPDATE public.products SET name=p.name,sku=p.sku,unit_price=p.unit_price,currency=p.currency,
              unit_of_measure=p.unit_of_measure,is_kitchen_ingredient=p.is_kitchen_ingredient,
              inventory_packaging=p.inventory_packaging,min_stock_level=p.min_stock_level,
              barcode=p.barcode,description=p.description,category_id=p.category_id,
              supplier_id=p.supplier_id WHERE id=req.entity_id;
        WHEN 'supplier' THEN
            s := jsonb_populate_record(NULL::public.suppliers,desired);
            IF coalesce(length(btrim(s.company_name)),0)=0 THEN
                RAISE EXCEPTION 'Invalid supplier' USING ERRCODE='22023';
            END IF;
            UPDATE public.suppliers SET company_name=s.company_name,contact_person=s.contact_person,
              phone=s.phone,email=s.email,address=s.address,city=s.city,country=s.country WHERE id=req.entity_id;
        WHEN 'employee' THEN
            PERFORM public.apply_personnel_profile(req.entity_id,desired,desired->'fixed_payments');
        END CASE;
    END IF;
    UPDATE public.master_record_change_requests SET
      status=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      decided_by=auth.uid(),decided_at=now(),decision_note=nullif(btrim(p_note),'')
    WHERE id=p_id;
    INSERT INTO public.audit_logs(table_name,record_id,action_type,user_id,new_values)
    VALUES('master_record_change_requests',p_id,'update',auth.uid(),
      jsonb_build_object('operation',CASE WHEN p_approve THEN 'approve' ELSE 'reject' END,
        'entity',req.entity,'entity_id',req.entity_id,'requester_id',req.requester_id));
    IF NOT p_approve THEN
        INSERT INTO public.notification_queue(notification_type,recipient_id,recipient_email,channel,subject,message)
        SELECT 'change_request',u.id,coalesce(u.email,''),'push',
          'Demande de modification rejetée',
          'Votre demande pour « ' || req.label || ' » a été rejetée.' ||
            coalesce(' Motif : ' || nullif(btrim(p_note),''),'')
        FROM auth.users u WHERE u.id=req.requester_id;
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_master_record_change(text,uuid,jsonb),
  public.master_record_change_pending(text,uuid),public.list_master_record_changes(),
  public.decide_master_record_change(uuid,boolean,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.submit_master_record_change(text,uuid,jsonb),
  public.master_record_change_pending(text,uuid),public.list_master_record_changes(),
  public.decide_master_record_change(uuid,boolean,text) TO authenticated;
COMMIT;
