BEGIN;
INSERT INTO public.permissions(code) VALUES ('changes.review.site');
INSERT INTO public.role_permissions(role_code,permission_code)
VALUES ('site_manager','changes.review.site'),('site_manager','finance.expenses.approve');

CREATE FUNCTION public.can_review_site_change(p_entity text,p_id uuid,p_baseline jsonb,p_patch jsonb)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT p_entity='customer' AND NOT (p_patch ? 'warehouse_id')
   AND public.has_rbac_permission('changes.review.site') AND EXISTS(
     SELECT FROM public.customers c JOIN public.user_warehouses a ON a.warehouse_id=c.warehouse_id
     JOIN public.warehouse_locations w ON w.id=a.warehouse_id AND w.is_active
     WHERE c.id=p_id AND a.user_id=auth.uid() AND c.warehouse_id::text=p_baseline->>'warehouse_id'
   )
$$;
REVOKE ALL ON FUNCTION public.can_review_site_change(text,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;

CREATE POLICY expenses_site_manager_boundary ON public.expenses AS RESTRICTIVE FOR SELECT TO authenticated
USING (NOT public.has_rbac_permission('changes.review.site') OR public.can_access_warehouse(warehouse_id)
       OR requested_by=auth.uid());

CREATE OR REPLACE FUNCTION public.read_master_record_for_change(p_entity text,p_id uuid)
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
            OR public.can_review_site_change('customer',c.id,jsonb_build_object('warehouse_id',c.warehouse_id),'{}'::jsonb)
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
CREATE OR REPLACE FUNCTION public.list_master_record_changes()
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
    IF NOT (public.has_global_warehouse_access() AND public.has_rbac_permission('changes.review'))
        AND NOT public.has_rbac_permission('changes.review.site') THEN
        RAISE EXCEPTION 'Review denied' USING ERRCODE='42501';
    END IF;
    RETURN QUERY SELECT jsonb_build_object('id',r.id,'entity',r.entity,'label',r.label,
        'patch',r.patch,'before', (SELECT jsonb_object_agg(k,r.baseline->k) FROM jsonb_object_keys(r.patch) k),
        'created_at',r.created_at,'requester',u.full_name)
    FROM public.master_record_change_requests r LEFT JOIN public.user_profiles u ON u.id=r.requester_id
    WHERE r.status='pending' AND ((public.has_global_warehouse_access()
      AND public.has_rbac_permission('changes.review'))
      OR public.can_review_site_change(r.entity,r.entity_id,r.baseline,r.patch)) ORDER BY r.created_at,r.id LIMIT 100;
END;
$$;

CREATE OR REPLACE FUNCTION public.decide_master_record_change(p_id uuid,p_approve boolean,p_note text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE req public.master_record_change_requests;
        current_data jsonb;
        desired jsonb;
        c public.customers;
        p public.products;
        s public.suppliers;
BEGIN
    IF NOT (public.has_global_warehouse_access() AND public.has_rbac_permission('changes.review'))
        AND NOT public.has_rbac_permission('changes.review.site') THEN
        RAISE EXCEPTION 'Review denied' USING ERRCODE='42501';
    END IF;
    IF p_approve IS NULL OR length(coalesce(p_note,''))>500 THEN
        RAISE EXCEPTION 'Invalid decision' USING ERRCODE='22023';
    END IF;
    SELECT * INTO req FROM public.master_record_change_requests WHERE id=p_id FOR UPDATE;
    IF NOT FOUND OR req.status<>'pending' THEN
        RAISE EXCEPTION 'Request already decided or missing' USING ERRCODE='P0002';
    END IF;
    IF NOT (public.has_global_warehouse_access() AND public.has_rbac_permission('changes.review'))
       AND NOT public.can_review_site_change(req.entity,req.entity_id,req.baseline,req.patch)
    THEN RAISE EXCEPTION 'Review denied' USING ERRCODE='42501'; END IF;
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

CREATE OR REPLACE FUNCTION public.review_expense_request(p_expense_id uuid,p_approve boolean,p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('finance.expenses.approve') THEN
    RAISE EXCEPTION 'Expense review denied' USING ERRCODE='42501';
  END IF;
  IF NOT public.has_global_warehouse_access() AND NOT EXISTS (
      SELECT FROM public.expenses e JOIN public.user_warehouses a ON a.warehouse_id=e.warehouse_id
      JOIN public.warehouse_locations w ON w.id=a.warehouse_id AND w.is_active
      WHERE e.id=p_expense_id AND a.user_id=auth.uid()
  ) THEN RAISE EXCEPTION 'Expense review denied' USING ERRCODE='42501'; END IF;
  IF p_approve IS NULL OR coalesce(char_length(btrim(p_comment)),0)>500
     OR (NOT p_approve AND nullif(btrim(p_comment),'') IS NULL) THEN
    RAISE EXCEPTION 'Invalid expense decision' USING ERRCODE='22023';
  END IF;
  UPDATE public.expenses SET
      status=CASE WHEN p_approve THEN 'pending_payment' ELSE 'rejected' END,
      approved_by=CASE WHEN p_approve THEN auth.uid() END,
      approved_at=CASE WHEN p_approve THEN now() END,
      rejection_reason=CASE WHEN NOT p_approve THEN btrim(p_comment) END,
      updated_at=now()
  WHERE id=p_expense_id AND status='pending_approval';
  IF NOT FOUND THEN RAISE EXCEPTION 'Pending expense required' USING ERRCODE='22023'; END IF;
  INSERT INTO public.expense_approval_history(expense_id,action,performed_by,comment)
  VALUES (p_expense_id,CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    auth.uid(),nullif(btrim(p_comment),''));
END;
$$;


COMMIT;
