BEGIN;
ALTER TABLE public.company_settings
  ADD COLUMN rccm text CHECK (char_length(rccm)<=120),
  ADD COLUMN id_nat text CHECK (char_length(id_nat)<=120),
  ADD COLUMN payment_instructions text CHECK (char_length(payment_instructions)<=1000);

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
            'default_currency','tax_rate','pdf_title','pdf_footer','sender_name','sender_email',
            'company_website','company_email','company_slogan','rccm', 'id_nat', 'payment_instructions')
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
        company_website = CASE WHEN p_patch ? 'company_website' THEN nullif(btrim(p_patch->>'company_website'),'') ELSE s.company_website END,
        company_email = CASE WHEN p_patch ? 'company_email' THEN nullif(btrim(p_patch->>'company_email'),'') ELSE s.company_email END,
        company_slogan = CASE WHEN p_patch ? 'company_slogan' THEN nullif(btrim(p_patch->>'company_slogan'),'') ELSE s.company_slogan END,
        rccm = CASE WHEN p_patch ? 'rccm' THEN nullif(btrim(p_patch->>'rccm'),'') ELSE s.rccm END,
        id_nat = CASE WHEN p_patch ? 'id_nat' THEN nullif(btrim(p_patch->>'id_nat'),'') ELSE s.id_nat END,
        payment_instructions = CASE WHEN p_patch ? 'payment_instructions' THEN nullif(btrim(p_patch->>'payment_instructions'),'') ELSE s.payment_instructions END,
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

CREATE OR REPLACE FUNCTION public.get_document_defaults()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT (public.has_rbac_permission('orders.assigned')
        OR public.has_rbac_permission('sales.pos')
        OR public.has_rbac_permission('invoices.manage')
        OR public.has_rbac_permission('invoices.issue_order')
        OR public.has_rbac_permission('purchases.manage')
        OR public.has_rbac_permission('restaurant.manage')
        OR public.has_rbac_permission('restaurant.pos')
        OR public.has_rbac_permission('restaurant.kds')
        OR public.has_rbac_permission('customer.portal')) THEN
        RAISE EXCEPTION 'Document defaults unavailable' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'default_currency', default_currency, 'tax_rate', tax_rate,
        'company_name', company_name, 'company_address', company_address,
        'company_phone', company_phone, 'tax_identifier', tax_identifier,
        'company_website', company_website, 'company_email', company_email, 'company_slogan', company_slogan,
        'pdf_title', pdf_title, 'pdf_footer', pdf_footer,
        'rccm',rccm, 'id_nat',id_nat, 'payment_instructions',payment_instructions
    ) INTO STRICT result FROM public.company_settings WHERE singleton;
    RETURN result;
END;
$$;
CREATE OR REPLACE FUNCTION public.snapshot_invoice_company_presentation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $presentation$
BEGIN
    SELECT jsonb_build_object('company_name',company_name,'company_address',company_address,
        'company_phone',company_phone,'company_email',company_email,'company_website',company_website,
        'company_slogan',company_slogan,'tax_identifier',tax_identifier,'pdf_title',pdf_title,'pdf_footer',pdf_footer,
        'rccm',rccm, 'id_nat',id_nat, 'payment_instructions',payment_instructions)
    INTO NEW.company_presentation FROM public.company_settings WHERE singleton;
    RETURN NEW;
END;
$presentation$;
COMMIT;
