BEGIN;

ALTER TABLE public.supplier_bills
    ADD COLUMN invoice_date date,
    ADD COLUMN merchandise_net numeric(12,2),
    ADD COLUMN delivery_net numeric(12,2),
    ADD CONSTRAINT supplier_bill_rebate_basis_check CHECK (
        (invoice_date IS NULL AND merchandise_net IS NULL AND delivery_net IS NULL)
        OR (invoice_date IS NOT NULL AND merchandise_net IS NOT NULL AND delivery_net IS NOT NULL
            AND merchandise_net >= 0 AND delivery_net >= 0
            AND merchandise_net + delivery_net <= amount)
    );
CREATE INDEX supplier_bill_eligible_period_idx
ON public.supplier_bills (supplier_id, invoice_date, currency)
WHERE invoice_date IS NOT NULL;

CREATE FUNCTION public.register_supplier_bill_with_tax_details(
    p_purchase_id uuid, p_bill_number text, p_due_date date, p_amount numeric,
    p_invoice_date date, p_merchandise_net numeric, p_delivery_net numeric
)
RETURNS public.supplier_bills LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    po public.purchases%ROWTYPE;
    bill public.supplier_bills%ROWTYPE;
    billed_net numeric;
BEGIN
    IF coalesce(public.current_user_role(), '') NOT IN ('admin','comptable','acheteur') THEN
        RAISE EXCEPTION 'Supplier bill denied' USING ERRCODE = '42501';
    END IF;
    IF p_amount IS NULL OR p_merchandise_net IS NULL OR p_delivery_net IS NULL
       OR p_amount::text IN ('NaN','Infinity','-Infinity')
       OR p_merchandise_net::text IN ('NaN','Infinity','-Infinity')
       OR p_delivery_net::text IN ('NaN','Infinity','-Infinity')
       OR p_amount <= 0 OR p_merchandise_net < 0 OR p_delivery_net < 0
       OR p_merchandise_net + p_delivery_net > p_amount
       OR p_amount <> round(p_amount,2) OR p_merchandise_net <> round(p_merchandise_net,2)
       OR p_delivery_net <> round(p_delivery_net,2)
       OR p_invoice_date IS NULL OR p_invoice_date > (now() AT TIME ZONE 'Africa/Kinshasa')::date
       OR p_due_date IS NULL OR p_due_date < p_invoice_date
       OR coalesce(char_length(btrim(p_bill_number)),0) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Invalid supplier bill breakdown' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO po FROM public.purchases WHERE id = p_purchase_id FOR UPDATE;
    IF NOT FOUND OR po.status = 'cancelled' OR po.supplier_id IS NULL THEN
        RAISE EXCEPTION 'Valid purchase required' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO bill FROM public.supplier_bills
    WHERE supplier_id = po.supplier_id AND bill_number = btrim(p_bill_number) FOR UPDATE;
    IF FOUND THEN
        IF bill.purchase_id IS DISTINCT FROM p_purchase_id OR bill.amount IS DISTINCT FROM p_amount
            OR bill.due_date IS DISTINCT FROM p_due_date THEN
            RAISE EXCEPTION 'Supplier bill number already used with different details' USING ERRCODE = '22023';
        END IF;
        IF bill.invoice_date IS NOT NULL THEN
            IF bill.invoice_date IS DISTINCT FROM p_invoice_date
                OR bill.merchandise_net IS DISTINCT FROM p_merchandise_net
                OR bill.delivery_net IS DISTINCT FROM p_delivery_net THEN
                RAISE EXCEPTION 'Supplier bill breakdown is already recorded' USING ERRCODE = '22023';
            END IF;
            RETURN bill;
        END IF;
    END IF;
    SELECT coalesce(sum(coalesce(merchandise_net, amount)), 0) INTO billed_net
    FROM public.supplier_bills
    WHERE purchase_id = po.id AND id IS DISTINCT FROM bill.id;
    IF billed_net + p_merchandise_net > po.total_amount THEN
        RAISE EXCEPTION 'Invoiced merchandise exceeds the purchase amount' USING ERRCODE = '22023';
    END IF;
    IF bill.id IS NOT NULL THEN
        UPDATE public.supplier_bills
        SET invoice_date = p_invoice_date, merchandise_net = p_merchandise_net, delivery_net = p_delivery_net
        WHERE id = bill.id RETURNING * INTO bill;
    ELSE
        INSERT INTO public.supplier_bills(purchase_id,supplier_id,bill_number,due_date,currency,
            amount,entered_by,invoice_date,merchandise_net,delivery_net)
        VALUES (po.id,po.supplier_id,btrim(p_bill_number),p_due_date,po.currency,
            p_amount,auth.uid(),p_invoice_date,p_merchandise_net,p_delivery_net)
        RETURNING * INTO bill;
    END IF;
    RETURN bill;
END;
$$;

CREATE TABLE public.supplier_rebate_agreements (
    supplier_id uuid PRIMARY KEY REFERENCES public.suppliers(id),
    eligible_from date NOT NULL,
    created_by uuid NOT NULL REFERENCES public.user_profiles(id),
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.supplier_rebate_receipts (
    id uuid PRIMARY KEY,
    supplier_id uuid NOT NULL REFERENCES public.supplier_rebate_agreements(supplier_id),
    period_start date NOT NULL CHECK (extract(day FROM period_start) = 1),
    currency text NOT NULL CHECK (currency IN ('CDF','USD')),
    amount numeric(18,2) NOT NULL CHECK (amount > 0),
    exchange_rate numeric NOT NULL CHECK (exchange_rate > 0),
    expected_at_receipt numeric NOT NULL CHECK (expected_at_receipt > 0),
    proof_path text NOT NULL UNIQUE,
    received_at timestamptz NOT NULL DEFAULT now(),
    received_by uuid NOT NULL REFERENCES public.user_profiles(id)
);
CREATE INDEX supplier_rebate_receipts_period_idx
ON public.supplier_rebate_receipts (supplier_id, period_start, currency);
CREATE INDEX supplier_rebate_receipts_received_idx ON public.supplier_rebate_receipts(received_at);
ALTER TABLE public.supplier_rebate_agreements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.supplier_rebate_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.supplier_rebate_agreements, public.supplier_rebate_receipts
FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.supplier_rebate_receipts TO authenticated;
CREATE POLICY rebate_receipt_read ON public.supplier_rebate_receipts FOR SELECT TO authenticated
USING ((SELECT public.can_read_finance()));

INSERT INTO storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
VALUES ('supplier-rebate-proofs','supplier-rebate-proofs',false,5242880,
        ARRAY['application/pdf','image/jpeg','image/png','image/webp']);

CREATE POLICY rebate_proof_insert ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id = 'supplier-rebate-proofs' AND (SELECT public.can_read_finance())
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
CREATE POLICY rebate_proof_read ON storage.objects FOR SELECT TO authenticated
USING (bucket_id = 'supplier-rebate-proofs' AND (SELECT public.can_read_finance())
    AND ((storage.foldername(name))[1] = (SELECT auth.uid())::text
         OR EXISTS (SELECT 1 FROM public.supplier_rebate_receipts r WHERE r.proof_path = objects.name)));
CREATE POLICY rebate_proof_remove_unused ON storage.objects FOR DELETE TO authenticated
USING (bucket_id = 'supplier-rebate-proofs' AND (SELECT public.can_read_finance())
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND NOT EXISTS (SELECT 1 FROM public.supplier_rebate_receipts r WHERE r.proof_path = objects.name));

CREATE FUNCTION public.activate_supplier_rebate(p_supplier_id uuid,p_eligible_from date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT coalesce(public.is_admin(),false) THEN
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

CREATE FUNCTION public.supplier_rebate_amount(merchandise_ht numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE STRICT SET search_path = ''
AS $$ SELECT round(merchandise_ht * 0.05, 2) $$;

CREATE FUNCTION public.supplier_rebate_monthly_due(p_period date)
RETURNS TABLE (supplier_id uuid, currency text, invoice_count bigint, net_basis numeric, expected numeric)
LANGUAGE sql STABLE SET search_path = ''
AS $$
    SELECT b.supplier_id, b.currency, count(*), sum(b.merchandise_net),
           public.supplier_rebate_amount(sum(b.merchandise_net))
    FROM public.supplier_bills b
    JOIN public.supplier_rebate_agreements a ON a.supplier_id = b.supplier_id
    WHERE b.invoice_date >= p_period AND b.invoice_date < (p_period + interval '1 month')
      AND b.invoice_date >= a.eligible_from
    GROUP BY b.supplier_id,b.currency
$$;

CREATE FUNCTION public.get_supplier_rebates(p_period date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF NOT coalesce(public.can_read_finance(),false) THEN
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

CREATE FUNCTION public.receive_supplier_rebate(
    p_request_id uuid,p_supplier_id uuid,p_period date,p_currency text,
    p_amount numeric,p_proof_path text,p_account_kind text,p_account_id uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE existing public.supplier_rebate_receipts%ROWTYPE;
        expected_amount numeric;
        rate numeric := 1;
BEGIN
    IF NOT coalesce(public.can_read_finance(),false) OR auth.uid() IS NULL THEN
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

REVOKE ALL ON FUNCTION public.supplier_rebate_amount(numeric), public.supplier_rebate_monthly_due(date),
    public.activate_supplier_rebate(uuid,date),public.get_supplier_rebates(date),
    public.receive_supplier_rebate(uuid,uuid,date,text,numeric,text,text,uuid),
    public.register_supplier_bill_with_tax_details(uuid,text,date,numeric,date,numeric,numeric)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.activate_supplier_rebate(uuid,date),public.get_supplier_rebates(date),
    public.receive_supplier_rebate(uuid,uuid,date,text,numeric,text,text,uuid),
    public.register_supplier_bill_with_tax_details(uuid,text,date,numeric,date,numeric,numeric)
TO authenticated;

CREATE OR REPLACE FUNCTION public.get_admin_total_report(p_start timestamptz,p_end timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT coalesce(public.is_admin(),false) THEN
        RAISE EXCEPTION 'admin only' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object(
        'period',jsonb_build_object('start',p_start,'end',p_end),
        'sales',public.get_admin_sales_report(p_start,p_end),
        'finance',public.get_admin_finance_report(p_start,p_end) || jsonb_build_object(
            'supplier_rebates_received_cdf',(SELECT coalesce(round(sum(amount*exchange_rate),2),0)
                FROM public.supplier_rebate_receipts WHERE received_at BETWEEN p_start AND p_end)
        ),
        'gross_margin',public.get_admin_gross_margin(p_start,p_end),
        'operations',public.get_admin_operations_report(p_start,p_end) || public.admin_inventory_valuation()
    );
END;
$$;

COMMIT;
