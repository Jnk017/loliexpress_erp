BEGIN;
CREATE TABLE public.invoice_cash_denominations (
    payment_id uuid PRIMARY KEY REFERENCES public.payments(id) ON DELETE RESTRICT,
    received_notes jsonb NOT NULL
);
ALTER TABLE public.invoice_cash_denominations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.invoice_cash_denominations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.invoice_cash_denominations TO authenticated;
CREATE POLICY invoice_cash_denominations_finance_read ON public.invoice_cash_denominations
FOR SELECT TO authenticated USING ((SELECT public.has_rbac_permission('finance.treasury')));

CREATE FUNCTION public.receive_invoice_payment_with_notes(
    p_invoice_id uuid, p_amount numeric, p_currency text, p_reference text,
    p_kind text, p_account_id uuid, p_request_id uuid, p_method text,
    p_received_notes jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    paid_id uuid;
BEGIN
    IF p_kind IS DISTINCT FROM 'cash'
       OR public.cash_denominations_total(p_received_notes) IS DISTINCT FROM p_amount THEN
        RAISE EXCEPTION 'Le billetage doit correspondre au montant encaissé' USING ERRCODE = '22023';
    END IF;

    paid_id := public.receive_invoice_payment(p_invoice_id,p_amount,p_currency,p_reference,
        p_kind,p_account_id,p_request_id,p_method);
    INSERT INTO public.invoice_cash_denominations(payment_id,received_notes)
    VALUES (paid_id,p_received_notes) ON CONFLICT (payment_id) DO NOTHING;
    IF NOT FOUND AND NOT EXISTS (
        SELECT 1 FROM public.invoice_cash_denominations
        WHERE payment_id=paid_id AND received_notes=p_received_notes
    ) THEN
        RAISE EXCEPTION 'Billetage différent du paiement existant' USING ERRCODE = '22023';
    END IF;
    RETURN paid_id;
END;
$$;
REVOKE ALL ON FUNCTION public.receive_invoice_payment_with_notes(uuid,numeric,text,text,text,uuid,uuid,text,jsonb)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.receive_invoice_payment_with_notes(uuid,numeric,text,text,text,uuid,uuid,text,jsonb)
TO authenticated;
COMMIT;
