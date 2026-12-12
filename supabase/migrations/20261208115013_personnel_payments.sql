BEGIN;

CREATE TABLE public.personnel_employees (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_code text NOT NULL CHECK (char_length(btrim(employee_code)) BETWEEN 1 AND 48),
    full_name text NOT NULL CHECK (char_length(btrim(full_name)) BETWEEN 1 AND 160),
    is_active boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX personnel_employees_code_idx ON public.personnel_employees(lower(employee_code));

CREATE TABLE public.personnel_payment_categories (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    label text NOT NULL CHECK (char_length(btrim(label)) BETWEEN 1 AND 80),
    is_active boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX personnel_payment_categories_label_idx
ON public.personnel_payment_categories(lower(label));

INSERT INTO public.personnel_payment_categories(label)
VALUES ('Salaire'), ('Transport'), ('Médical'), ('Communication');

CREATE TABLE public.personnel_payments (
    expense_id uuid PRIMARY KEY REFERENCES public.expenses(id),
    employee_id uuid NOT NULL REFERENCES public.personnel_employees(id),
    category_id uuid NOT NULL REFERENCES public.personnel_payment_categories(id),
    proof_path text NOT NULL UNIQUE,
    recorded_by uuid NOT NULL REFERENCES public.user_profiles(id),
    recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX personnel_payments_employee_idx
ON public.personnel_payments(employee_id,recorded_at DESC,expense_id);
CREATE INDEX personnel_payments_category_idx ON public.personnel_payments(category_id);

ALTER TABLE public.personnel_employees ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.personnel_payment_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.personnel_payments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.personnel_employees, public.personnel_payment_categories,
    public.personnel_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.personnel_employees, public.personnel_payment_categories,
    public.personnel_payments TO authenticated;
CREATE POLICY personnel_employee_read ON public.personnel_employees FOR SELECT TO authenticated
USING ((SELECT public.current_user_role()) IN ('admin','comptable'));
CREATE POLICY personnel_category_read ON public.personnel_payment_categories FOR SELECT TO authenticated
USING ((SELECT public.current_user_role()) IN ('admin','comptable'));
CREATE POLICY personnel_payment_read ON public.personnel_payments FOR SELECT TO authenticated
USING ((SELECT public.current_user_role()) IN ('admin','comptable'));

INSERT INTO storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
VALUES ('personnel-payment-proofs','personnel-payment-proofs',false,5242880,
        ARRAY['application/pdf','image/jpeg','image/png','image/webp']);

CREATE POLICY personnel_proof_insert ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.current_user_role()) IN ('admin','comptable')
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
CREATE POLICY personnel_proof_read ON storage.objects FOR SELECT TO authenticated
USING (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.current_user_role()) IN ('admin','comptable')
    AND ((storage.foldername(name))[1] = (SELECT auth.uid())::text
        OR EXISTS (SELECT 1 FROM public.personnel_payments p WHERE p.proof_path = objects.name)));
CREATE POLICY personnel_proof_remove_unused ON storage.objects FOR DELETE TO authenticated
USING (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.current_user_role()) IN ('admin','comptable')
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND NOT EXISTS (SELECT 1 FROM public.personnel_payments p WHERE p.proof_path = objects.name));

CREATE FUNCTION public.create_personnel_employee(p_code text,p_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result uuid;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Employee management denied' USING ERRCODE='42501';
    END IF;
    INSERT INTO public.personnel_employees(employee_code,full_name)
    VALUES (btrim(p_code), btrim(p_name)) RETURNING id INTO result;
    RETURN result;
END;
$$;

CREATE FUNCTION public.create_personnel_payment_category(p_label text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result uuid;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Payment category management denied' USING ERRCODE='42501';
    END IF;
    INSERT INTO public.personnel_payment_categories(label)
    VALUES (btrim(p_label)) RETURNING id INTO result;
    RETURN result;
END;
$$;

CREATE FUNCTION public.set_personnel_reference_active(p_type text,p_id uuid,p_active boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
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

CREATE FUNCTION public.submit_personnel_payment(
    p_request_id uuid,p_employee_id uuid,p_category_id uuid,p_amount numeric,
    p_currency text,p_proof_path text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE existing record;
BEGIN
    IF coalesce(public.current_user_role(),'') NOT IN ('admin','comptable') OR auth.uid() IS NULL THEN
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

CREATE FUNCTION public.personnel_payment_history(
    p_employee_id uuid,p_limit integer DEFAULT 50,p_offset integer DEFAULT 0
)
RETURNS TABLE (expense_id uuid,category text,amount numeric,currency text,
    status text,recorded_at timestamptz,paid_at timestamptz,proof_path text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF coalesce(public.current_user_role(),'') NOT IN ('admin','comptable') THEN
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

REVOKE ALL ON FUNCTION public.create_personnel_employee(text,text),
    public.create_personnel_payment_category(text),public.set_personnel_reference_active(text,uuid,boolean),
    public.submit_personnel_payment(uuid,uuid,uuid,numeric,text,text),
    public.personnel_payment_history(uuid,integer,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_personnel_employee(text,text),
    public.create_personnel_payment_category(text),public.set_personnel_reference_active(text,uuid,boolean),
    public.submit_personnel_payment(uuid,uuid,uuid,numeric,text,text),
    public.personnel_payment_history(uuid,integer,integer) TO authenticated;

COMMIT;
