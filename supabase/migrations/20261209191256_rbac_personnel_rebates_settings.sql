BEGIN;

INSERT INTO public.permissions(code) VALUES ('personnel.references.manage'),('finance.rebates.agreements');
INSERT INTO public.role_permissions(role_code,permission_code) VALUES
 ('admin','personnel.references.manage'),('manager','personnel.references.manage'),
 ('admin','finance.rebates.agreements'),('manager','finance.rebates.agreements');

CREATE OR REPLACE FUNCTION public.create_personnel_employee(p_code text,p_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result uuid;
BEGIN
    IF NOT public.has_rbac_permission('personnel.references.manage') THEN
        RAISE EXCEPTION 'Employee management denied' USING ERRCODE='42501';
    END IF;
    INSERT INTO public.personnel_employees(employee_code,full_name)
    VALUES (btrim(p_code), btrim(p_name)) RETURNING id INTO result;
    RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_personnel_payment_category(p_label text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result uuid;
BEGIN
    IF NOT public.has_rbac_permission('personnel.references.manage') THEN
        RAISE EXCEPTION 'Payment category management denied' USING ERRCODE='42501';
    END IF;
    INSERT INTO public.personnel_payment_categories(label)
    VALUES (btrim(p_label)) RETURNING id INTO result;
    RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_personnel_reference_active(p_type text,p_id uuid,p_active boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT public.has_rbac_permission('personnel.references.manage') THEN
        RAISE EXCEPTION 'Personnel reference management denied' USING ERRCODE='42501';
    END IF;
    CASE p_type
        WHEN 'employee' THEN UPDATE public.personnel_employees SET is_active=p_active WHERE id=p_id;
        WHEN 'category' THEN UPDATE public.personnel_payment_categories SET is_active=p_active WHERE id=p_id;
        ELSE RAISE EXCEPTION 'Invalid personnel reference type' USING ERRCODE='22023';
    END CASE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Personnel reference not found' USING ERRCODE='P0002'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.submit_personnel_payment(
    p_request_id uuid,p_employee_id uuid,p_category_id uuid,p_amount numeric,
    p_currency text,p_proof_path text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE existing record;
BEGIN
    IF NOT public.has_rbac_permission('personnel.manage') OR auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Personnel payment denied' USING ERRCODE='42501';
    END IF;
    IF p_request_id IS NULL OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
       OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity')
       OR p_amount <= 0 OR p_amount >= 1e10 OR p_amount <> round(p_amount,2)
       OR p_proof_path IS NULL OR split_part(p_proof_path,'/',1) <> auth.uid()::text
       OR split_part(p_proof_path,'/',2) !~ ('^' || p_request_id::text || '[.](pdf|jpg|jpeg|png|webp)$')
       OR split_part(p_proof_path,'/',3) <> '' THEN
        RAISE EXCEPTION 'Invalid personnel payment' USING ERRCODE='22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text, 39));
    SELECT p.employee_id,p.category_id,p.proof_path,p.recorded_by,e.amount,e.currency INTO existing
    FROM public.personnel_payments p JOIN public.expenses e ON e.id=p.expense_id
    WHERE p.expense_id=p_request_id;
    IF FOUND THEN
        IF ROW(existing.employee_id,existing.category_id,existing.proof_path,existing.recorded_by,
               existing.amount,existing.currency)
            IS DISTINCT FROM ROW(p_employee_id,p_category_id,p_proof_path,auth.uid(),p_amount,p_currency) THEN
            RAISE EXCEPTION 'Personnel request already used with other details' USING ERRCODE='22023';
        END IF;
        RETURN p_request_id;
    END IF;

    PERFORM 1 FROM public.personnel_employees WHERE id=p_employee_id AND is_active FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Active employee required' USING ERRCODE='22023'; END IF;
    PERFORM 1 FROM public.personnel_payment_categories WHERE id=p_category_id AND is_active FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Active category required' USING ERRCODE='22023'; END IF;
    PERFORM 1 FROM storage.objects WHERE bucket_id='personnel-payment-proofs'
        AND name=p_proof_path FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Payment proof required' USING ERRCODE='22023'; END IF;

    INSERT INTO public.expenses(id,category,description,amount,currency,status,
        requested_by,created_by,expense_date,urgency)
    VALUES (p_request_id,'Personnel','Paiement du personnel',p_amount,p_currency,
        'pending_approval',auth.uid(),auth.uid(),(now() AT TIME ZONE 'Africa/Kinshasa')::date,'normal');
    INSERT INTO public.personnel_payments(expense_id,employee_id,category_id,proof_path,recorded_by)
    VALUES (p_request_id,p_employee_id,p_category_id,p_proof_path,auth.uid());
    INSERT INTO public.expense_approval_history(expense_id,action,performed_by)
    VALUES (p_request_id,'submitted',auth.uid());
    RETURN p_request_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.personnel_payment_history(
    p_employee_id uuid,p_limit integer DEFAULT 50,p_offset integer DEFAULT 0
)
RETURNS TABLE (expense_id uuid,category text,amount numeric,currency text,
    status text,recorded_at timestamptz,paid_at timestamptz,proof_path text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT public.has_rbac_permission('personnel.manage') THEN
        RAISE EXCEPTION 'Personnel history denied' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT e.id,c.label,e.amount,e.currency,e.status,p.recorded_at,e.paid_at,p.proof_path
    FROM public.personnel_payments p
    JOIN public.personnel_payment_categories c ON c.id=p.category_id
    JOIN public.expenses e ON e.id=p.expense_id
    WHERE p.employee_id=p_employee_id
    ORDER BY p.recorded_at DESC,p.expense_id
    LIMIT greatest(1,least(coalesce(p_limit,50),100)) OFFSET greatest(coalesce(p_offset,0),0);
END;
$$;

CREATE OR REPLACE FUNCTION public.update_personnel_employee(
    p_id uuid, p_code text, p_name text, p_job_title text, p_email text,
    p_phone text, p_contract_type text, p_hired_on date
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT public.has_rbac_permission('personnel.references.manage') THEN
        RAISE EXCEPTION 'Employee management denied' USING ERRCODE = '42501';
    END IF;

    UPDATE public.personnel_employees
    SET employee_code = btrim(p_code),
        full_name = btrim(p_name),
        job_title = nullif(btrim(p_job_title), ''),
        email = nullif(btrim(p_email), ''),
        phone = nullif(btrim(p_phone), ''),
        contract_type = nullif(btrim(p_contract_type), ''),
        hired_on = p_hired_on
    WHERE id = p_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Employee not found' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.activate_supplier_rebate(p_supplier_id uuid,p_eligible_from date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT public.has_rbac_permission('finance.rebates.agreements') THEN
        RAISE EXCEPTION 'Rebate agreement denied' USING ERRCODE = '42501';
    END IF;
    IF p_eligible_from IS NULL THEN
        RAISE EXCEPTION 'Rebate start date required' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.supplier_rebate_agreements(supplier_id,eligible_from,created_by)
    VALUES (p_supplier_id,p_eligible_from,auth.uid())
    ON CONFLICT (supplier_id) DO NOTHING;
    IF NOT FOUND AND NOT EXISTS (SELECT 1 FROM public.supplier_rebate_agreements
        WHERE supplier_id = p_supplier_id AND eligible_from = p_eligible_from) THEN
        RAISE EXCEPTION 'Rebate start date is already set' USING ERRCODE = '22023';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_supplier_rebates(p_period date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT public.has_rbac_permission('finance.rebates') THEN
        RAISE EXCEPTION 'Rebate report denied' USING ERRCODE = '42501';
    END IF;
    IF p_period IS NULL OR extract(day FROM p_period) <> 1 THEN
        RAISE EXCEPTION 'Month start required' USING ERRCODE = '22023';
    END IF;
    SELECT jsonb_build_object(
        'suppliers', coalesce((SELECT jsonb_agg(jsonb_build_object(
            'id', s.id, 'name', s.company_name, 'eligible_from', a.eligible_from
        ) ORDER BY s.company_name) FROM public.suppliers s
          LEFT JOIN public.supplier_rebate_agreements a ON a.supplier_id = s.id
          WHERE s.is_active OR a.supplier_id IS NOT NULL),'[]'::jsonb),
        'lines', coalesce((SELECT jsonb_agg(to_jsonb(d) || jsonb_build_object(
            'name',s.company_name,
            'received',coalesce((SELECT sum(r.amount) FROM public.supplier_rebate_receipts r
                WHERE r.supplier_id=d.supplier_id AND r.period_start=p_period AND r.currency=d.currency),0),
            'receipts',coalesce((SELECT jsonb_agg(jsonb_build_object(
                'proof_path',r.proof_path,'amount',r.amount,'received_at',r.received_at
            ) ORDER BY r.received_at,r.id) FROM public.supplier_rebate_receipts r
                WHERE r.supplier_id=d.supplier_id AND r.period_start=p_period AND r.currency=d.currency),'[]'::jsonb)
        ) ORDER BY s.company_name,d.currency)
        FROM public.supplier_rebate_monthly_due(p_period) d JOIN public.suppliers s ON s.id=d.supplier_id),'[]'::jsonb),
        'legacy_bill_count', (SELECT count(*) FROM public.supplier_bills WHERE invoice_date IS NULL)
    ) INTO result;
    RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.receive_supplier_rebate(
    p_request_id uuid,p_supplier_id uuid,p_period date,p_currency text,
    p_amount numeric,p_proof_path text,p_account_kind text,p_account_id uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE existing public.supplier_rebate_receipts%ROWTYPE;
        expected_amount numeric;
        rate numeric := 1;
BEGIN
    IF NOT public.has_rbac_permission('finance.rebates') OR auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Rebate receipt denied' USING ERRCODE = '42501';
    END IF;
    IF p_request_id IS NULL OR p_period IS NULL OR extract(day FROM p_period) <> 1
       OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
       OR p_amount IS NULL OR p_amount <= 0 OR p_amount <> round(p_amount,2)
       OR p_amount::text IN ('NaN','Infinity','-Infinity')
       OR p_proof_path IS NULL OR split_part(p_proof_path,'/',1) <> auth.uid()::text
       OR split_part(p_proof_path,'/',2) !~ ('^' || p_request_id::text || '[.](pdf|jpg|jpeg|png|webp)$')
       OR split_part(p_proof_path,'/',3) <> '' THEN
        RAISE EXCEPTION 'Invalid rebate receipt' USING ERRCODE = '22023';
    END IF;
    PERFORM 1 FROM public.supplier_rebate_agreements WHERE supplier_id=p_supplier_id FOR UPDATE;
    SELECT * INTO existing FROM public.supplier_rebate_receipts WHERE id=p_request_id;
    IF FOUND THEN
        IF ROW(existing.supplier_id,existing.period_start,existing.currency,existing.amount,
               existing.proof_path,existing.received_by) IS DISTINCT FROM
           ROW(p_supplier_id,p_period,p_currency,p_amount,p_proof_path,auth.uid()) THEN
            RAISE EXCEPTION 'Rebate receipt request already used' USING ERRCODE = '22023';
        END IF;
        PERFORM public.post_operational_treasury('supplier_rebate',p_request_id,p_request_id,
            p_account_kind,p_account_id,p_currency,p_amount);
        RETURN;
    END IF;
    SELECT d.expected INTO expected_amount FROM public.supplier_rebate_monthly_due(p_period) d
    WHERE d.supplier_id=p_supplier_id AND d.currency=p_currency;
    IF coalesce(expected_amount,0) <= 0
       OR expected_amount <= (SELECT coalesce(sum(r.amount), 0)
          FROM public.supplier_rebate_receipts r WHERE r.supplier_id=p_supplier_id
            AND r.period_start=p_period AND r.currency=p_currency)
       OR NOT EXISTS (SELECT 1 FROM storage.objects
        WHERE bucket_id='supplier-rebate-proofs' AND name=p_proof_path) THEN
        RAISE EXCEPTION 'Eligible rebate and proof required' USING ERRCODE = '22023';
    END IF;
    IF p_currency = 'USD' THEN
        SELECT e.rate INTO rate FROM public.exchange_rates e WHERE e.currency_pair='USD/CDF'
            AND e.effective_at <= now() AND e.rate > 0
            AND e.rate::text NOT IN ('NaN','Infinity','-Infinity')
        ORDER BY e.effective_at DESC,e.id DESC LIMIT 1;
        IF rate IS NULL THEN RAISE EXCEPTION 'USD/CDF rate required' USING ERRCODE='22023'; END IF;
    END IF;
    INSERT INTO public.supplier_rebate_receipts(id,supplier_id,period_start,currency,amount,
        exchange_rate,expected_at_receipt,proof_path,received_by)
    VALUES (p_request_id,p_supplier_id,p_period,p_currency,p_amount,rate,expected_amount,p_proof_path,auth.uid());
    PERFORM public.post_operational_treasury('supplier_rebate',p_request_id,p_request_id,
        p_account_kind,p_account_id,p_currency,p_amount);
END;
$$;

ALTER POLICY personnel_employee_read ON public.personnel_employees
USING ((SELECT public.has_rbac_permission('personnel.manage')));

ALTER POLICY personnel_category_read ON public.personnel_payment_categories
USING ((SELECT public.has_rbac_permission('personnel.manage')));

ALTER POLICY personnel_payment_read ON public.personnel_payments
USING ((SELECT public.has_rbac_permission('personnel.manage')));

ALTER POLICY personnel_proof_insert ON storage.objects
WITH CHECK (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.has_rbac_permission('personnel.manage'))
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

ALTER POLICY personnel_proof_read ON storage.objects
USING (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.has_rbac_permission('personnel.manage'))
    AND ((storage.foldername(name))[1] = (SELECT auth.uid())::text
        OR EXISTS (SELECT 1 FROM public.personnel_payments p WHERE p.proof_path = objects.name)));

ALTER POLICY personnel_proof_remove_unused ON storage.objects
USING (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.has_rbac_permission('personnel.manage'))
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND NOT EXISTS (SELECT 1 FROM public.personnel_payments p WHERE p.proof_path = objects.name));
ALTER POLICY rebate_receipt_read ON public.supplier_rebate_receipts
USING ((SELECT public.has_rbac_permission('finance.rebates')));

ALTER POLICY rebate_proof_insert ON storage.objects
WITH CHECK (bucket_id = 'supplier-rebate-proofs' AND (SELECT public.has_rbac_permission('finance.rebates'))
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
ALTER POLICY rebate_proof_read ON storage.objects
USING (bucket_id = 'supplier-rebate-proofs' AND (SELECT public.has_rbac_permission('finance.rebates'))
    AND ((storage.foldername(name))[1] = (SELECT auth.uid())::text
         OR EXISTS (SELECT 1 FROM public.supplier_rebate_receipts r WHERE r.proof_path = objects.name)));
ALTER POLICY rebate_proof_remove_unused ON storage.objects
USING (bucket_id = 'supplier-rebate-proofs' AND (SELECT public.has_rbac_permission('finance.rebates'))
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND NOT EXISTS (SELECT 1 FROM public.supplier_rebate_receipts r WHERE r.proof_path = objects.name));

CREATE OR REPLACE FUNCTION public.get_company_settings()
RETURNS public.company_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $settings$
DECLARE
    settings public.company_settings%ROWTYPE;
BEGIN
    IF NOT public.has_rbac_permission('settings.manage') THEN
        RAISE EXCEPTION 'Company settings unavailable' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO STRICT settings FROM public.company_settings WHERE singleton;
    RETURN settings;
END;
$settings$;

CREATE OR REPLACE FUNCTION public.update_company_settings(p_patch jsonb)
RETURNS public.company_settings LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $settings$
DECLARE
    settings public.company_settings%ROWTYPE;
BEGIN
    IF NOT public.has_rbac_permission('settings.manage') THEN
        RAISE EXCEPTION 'Company settings modification denied' USING ERRCODE = '42501';
    END IF;
    IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' OR p_patch = '{}'::jsonb
        OR octet_length(p_patch::text) > 12000 THEN
        RAISE EXCEPTION 'Invalid settings patch' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (
        SELECT 1 FROM jsonb_each(p_patch) e
        WHERE e.key NOT IN ('company_name','company_address','company_phone','tax_identifier',
            'default_currency','tax_rate','pdf_title','pdf_footer','sender_name','sender_email')
            OR (e.key = 'tax_rate' AND e.value IS DISTINCT FROM '0'::jsonb)
            OR (e.key <> 'tax_rate' AND jsonb_typeof(e.value) NOT IN ('string','null'))
            OR length(e.value::text) > 2000
    ) THEN
        RAISE EXCEPTION 'Unsupported settings value' USING ERRCODE = '22023';
    END IF;
    UPDATE public.company_settings s SET
        company_name = CASE WHEN p_patch ? 'company_name' THEN nullif(btrim(p_patch->>'company_name'),'') ELSE s.company_name END,
        company_address = CASE WHEN p_patch ? 'company_address' THEN nullif(btrim(p_patch->>'company_address'),'') ELSE s.company_address END,
        company_phone = CASE WHEN p_patch ? 'company_phone' THEN nullif(btrim(p_patch->>'company_phone'),'') ELSE s.company_phone END,
        tax_identifier = CASE WHEN p_patch ? 'tax_identifier' THEN nullif(btrim(p_patch->>'tax_identifier'),'') ELSE s.tax_identifier END,
        default_currency = CASE WHEN p_patch ? 'default_currency' THEN p_patch->>'default_currency' ELSE s.default_currency END,
        tax_rate = 0,
        pdf_title = CASE WHEN p_patch ? 'pdf_title' THEN btrim(p_patch->>'pdf_title') ELSE s.pdf_title END,
        pdf_footer = CASE WHEN p_patch ? 'pdf_footer' THEN nullif(btrim(p_patch->>'pdf_footer'),'') ELSE s.pdf_footer END,
        sender_name = CASE WHEN p_patch ? 'sender_name' THEN nullif(btrim(p_patch->>'sender_name'),'') ELSE s.sender_name END,
        sender_email = CASE WHEN p_patch ? 'sender_email' THEN nullif(btrim(p_patch->>'sender_email'),'') ELSE s.sender_email END,
        updated_at = now(),
        updated_by = auth.uid()
    WHERE singleton RETURNING * INTO STRICT settings;
    RETURN settings;
END;
$settings$;

CREATE FUNCTION public.get_document_defaults()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT (public.has_rbac_permission('orders.assigned')
        OR public.has_rbac_permission('sales.pos')
        OR public.has_rbac_permission('invoices.manage')
        OR public.has_rbac_permission('purchases.manage')
        OR public.has_rbac_permission('customer.portal')) THEN
        RAISE EXCEPTION 'Document defaults unavailable' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'default_currency', default_currency, 'tax_rate', tax_rate,
        'company_name', company_name, 'company_address', company_address,
        'company_phone', company_phone, 'tax_identifier', tax_identifier,
        'pdf_title', pdf_title, 'pdf_footer', pdf_footer
    ) INTO STRICT result FROM public.company_settings WHERE singleton;
    RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.get_document_defaults() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_document_defaults() TO authenticated;

COMMIT;
