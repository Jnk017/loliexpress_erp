BEGIN;

CREATE FUNCTION public.cash_denominations_total(p_notes jsonb)
RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $$
DECLARE
    line record;
    total numeric := 0;
BEGIN
    IF jsonb_typeof(p_notes) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Billetage obligatoire' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_notes) NOT BETWEEN 1 AND 24 THEN
        RAISE EXCEPTION 'Billetage invalide' USING ERRCODE = '22023';
    END IF;
    FOR line IN SELECT * FROM jsonb_to_recordset(p_notes) AS n(denomination numeric, quantity integer)
    LOOP
        IF line.denomination IS NULL OR line.denomination NOT BETWEEN 0.01 AND 1000000
            OR line.denomination <> round(line.denomination, 2)
            OR line.quantity IS NULL OR line.quantity NOT BETWEEN 1 AND 100000 THEN
            RAISE EXCEPTION 'Coupure ou quantité invalide' USING ERRCODE = '22023';
        END IF;
        total := total + line.denomination * line.quantity;
    END LOOP;
    RETURN total;
END;
$$;
REVOKE ALL ON FUNCTION public.cash_denominations_total(jsonb) FROM PUBLIC, anon, authenticated;

CREATE TABLE public.forex_cash_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    requested_by uuid NOT NULL REFERENCES public.user_profiles(id),
    requested_at timestamptz NOT NULL DEFAULT now(),
    buy_usd boolean NOT NULL,
    rate numeric NOT NULL CHECK (rate > 0),
    usd_amount numeric(18,2) NOT NULL CHECK (usd_amount > 0),
    cdf_amount numeric(18,2) NOT NULL CHECK (cdf_amount > 0),
    received_notes jsonb NOT NULL,
    given_notes jsonb NOT NULL,
    approved_by uuid REFERENCES public.user_profiles(id),
    executed_at timestamptz,
    usd_register_id uuid REFERENCES public.cash_registers(id),
    cdf_register_id uuid REFERENCES public.cash_registers(id)
);
ALTER TABLE public.forex_cash_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.forex_cash_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.forex_cash_requests TO authenticated;
CREATE POLICY forex_cash_requests_read ON public.forex_cash_requests FOR SELECT TO authenticated
USING (requested_by = (SELECT auth.uid()) OR (SELECT public.has_rbac_permission('fx.rates.manage')));

CREATE FUNCTION public.submit_forex_cash_request(
    p_buy_usd boolean, p_received_notes jsonb, p_given_notes jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    quoted_rate numeric;
    received numeric;
    given numeric;
    amount_usd numeric;
    amount_cdf numeric;
    request_id uuid;
BEGIN
    IF actor IS NULL OR NOT public.has_rbac_permission('finance.expenses.request') THEN
        RAISE EXCEPTION 'Demande de change refusée' USING ERRCODE = '42501';
    END IF;
    IF p_buy_usd IS NULL THEN
        RAISE EXCEPTION 'Sens du change obligatoire' USING ERRCODE = '22023';
    END IF;
    SELECT CASE WHEN p_buy_usd THEN e.buyer_rate ELSE e.seller_rate END INTO quoted_rate
    FROM public.exchange_rates e WHERE e.currency_pair='USD/CDF' AND e.effective_at <= now();
    IF quoted_rate IS NULL OR quoted_rate <= 0 OR quoted_rate >= 'Infinity'::numeric THEN
        RAISE EXCEPTION 'Taux de change indisponible' USING ERRCODE = '22023';
    END IF;
    received := public.cash_denominations_total(p_received_notes);
    given := public.cash_denominations_total(p_given_notes);
    amount_usd := CASE WHEN p_buy_usd THEN received ELSE given END;
    amount_cdf := CASE WHEN p_buy_usd THEN given ELSE received END;
    IF amount_cdf <> round(amount_usd * quoted_rate, 2) THEN
        RAISE EXCEPTION 'Le billetage ne correspond pas au taux actuel' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.forex_cash_requests(requested_by,buy_usd,rate,usd_amount,cdf_amount,received_notes,given_notes)
    VALUES (actor,p_buy_usd,quoted_rate,amount_usd,amount_cdf,p_received_notes,p_given_notes)
    RETURNING id INTO request_id;
    RETURN request_id;
END;
$$;

CREATE FUNCTION public.approve_forex_cash_request(
    p_id uuid, p_usd_register uuid, p_cdf_register uuid
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    pending public.forex_cash_requests%ROWTYPE;
    balance_before numeric;
    basis public.treasury_usd_cost_basis%ROWTYPE;
    v_usd_cost numeric;
BEGIN
    IF actor IS NULL OR NOT public.has_rbac_permission('fx.rates.manage') THEN
        RAISE EXCEPTION 'Approbation de change refusée' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO STRICT pending FROM public.forex_cash_requests WHERE id=p_id FOR UPDATE;
    IF pending.executed_at IS NOT NULL THEN
        IF pending.usd_register_id IS DISTINCT FROM p_usd_register
           OR pending.cdf_register_id IS DISTINCT FROM p_cdf_register THEN
            RAISE EXCEPTION 'Cette opération a déjà été exécutée' USING ERRCODE = '22023';
        END IF;
        RETURN;
    END IF;
    -- Always lock the USD register first to follow the other USD settlement paths.
    SELECT current_balance INTO STRICT balance_before FROM public.cash_registers
    WHERE id=p_usd_register AND currency='USD' AND is_active FOR UPDATE;
    PERFORM 1 FROM public.cash_registers
    WHERE id=p_cdf_register AND currency='CDF' AND is_active FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Caisse CDF indisponible' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO basis FROM public.treasury_usd_cost_basis
    WHERE account_kind='cash' AND account_id=p_usd_register FOR UPDATE;
    IF balance_before > 0 AND (NOT FOUND OR basis.needs_reconciliation
      OR basis.usd_balance IS DISTINCT FROM balance_before) THEN
        RAISE EXCEPTION 'Le coût moyen USD de la caisse doit être rapproché' USING ERRCODE = '22023';
    END IF;
    IF NOT pending.buy_usd THEN
        IF balance_before < pending.usd_amount THEN
            RAISE EXCEPTION 'Solde USD insuffisant' USING ERRCODE = '22023';
        END IF;
        v_usd_cost := basis.cost_cdf * pending.usd_amount / balance_before;
    END IF;

    PERFORM public.post_operational_treasury(
        'forex_usd',pending.id,pending.id,'cash',p_usd_register,'USD',
        CASE WHEN pending.buy_usd THEN pending.usd_amount ELSE -pending.usd_amount END);
    PERFORM public.post_operational_treasury(
        'forex_cdf',pending.id,pending.id,'cash',p_cdf_register,'CDF',
        CASE WHEN pending.buy_usd THEN -pending.cdf_amount ELSE pending.cdf_amount END);
    IF pending.buy_usd THEN
        INSERT INTO public.treasury_usd_cost_basis(account_kind,account_id,usd_balance,cost_cdf)
        VALUES ('cash',p_usd_register,balance_before + pending.usd_amount,
            (CASE WHEN balance_before = 0 THEN 0 ELSE basis.cost_cdf END) + pending.cdf_amount)
        ON CONFLICT (account_kind,account_id) DO UPDATE SET
            usd_balance=excluded.usd_balance, cost_cdf=excluded.cost_cdf, needs_reconciliation=false;
    ELSE
        INSERT INTO public.treasury_fx_results(source_type,source_id,reference_value_cdf,settlement_value_cdf)
        VALUES ('forex_usd',pending.id,pending.cdf_amount,v_usd_cost);
    END IF;

    UPDATE public.forex_cash_requests SET approved_by=actor, executed_at=now(),
      usd_register_id=p_usd_register,cdf_register_id=p_cdf_register WHERE id=pending.id;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_forex_cash_request(boolean,jsonb,jsonb),
    public.approve_forex_cash_request(uuid,uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_forex_cash_request(boolean,jsonb,jsonb),
    public.approve_forex_cash_request(uuid,uuid,uuid) TO authenticated;

COMMIT;
