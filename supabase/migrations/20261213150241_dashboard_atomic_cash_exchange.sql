BEGIN;
CREATE OR REPLACE FUNCTION public.approve_forex_cash_request(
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
    IF NOT EXISTS (
      SELECT FROM public.cash_registers usd JOIN public.cash_registers cdf
        ON cdf.warehouse_id=usd.warehouse_id
      JOIN public.warehouse_locations w ON w.id=usd.warehouse_id AND w.is_active
      WHERE usd.id=p_usd_register AND cdf.id=p_cdf_register
        AND usd.currency='USD' AND cdf.currency='CDF' AND usd.is_active AND cdf.is_active
        AND usd.delivery_driver_id IS NULL AND cdf.delivery_driver_id IS NULL
        AND public.can_access_warehouse(usd.warehouse_id)
      FOR SHARE OF w
    ) THEN RAISE EXCEPTION 'Sélectionnez deux caisses actives du même site' USING ERRCODE='22023'; END IF;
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


CREATE FUNCTION public.execute_dashboard_cash_exchange(
 p_request_id uuid,p_buy_usd boolean,p_expected_rate numeric,p_usd_amount numeric,
 p_received_notes jsonb,p_given_notes jsonb,p_usd_register uuid,p_cdf_register uuid
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
 existing public.forex_cash_requests;
 request_id uuid;
 usd_notes jsonb := CASE WHEN p_buy_usd THEN p_received_notes ELSE p_given_notes END;
 cdf_notes jsonb := CASE WHEN p_buy_usd THEN p_given_notes ELSE p_received_notes END;
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_rbac_permission('fx.rates.manage') THEN
   RAISE EXCEPTION 'Exécution de change refusée' USING ERRCODE='42501';
 END IF;
 IF p_request_id IS NULL OR p_buy_usd IS NULL OR p_expected_rate IS NULL
    OR p_usd_amount IS DISTINCT FROM public.cash_denominations_total(usd_notes)
    OR public.cash_denominations_total(cdf_notes) <> round(p_usd_amount*p_expected_rate,2)
    OR EXISTS (SELECT FROM jsonb_to_recordset(usd_notes) AS n(denomination numeric)
               WHERE n.denomination NOT IN (100,50,20,10,5,2,1,0.50,0.25,0.10,0.05,0.01))
    OR EXISTS (SELECT FROM jsonb_to_recordset(cdf_notes) AS n(denomination numeric)
               WHERE n.denomination NOT IN (20000,10000,5000,1000,500,200,100,50))
 THEN RAISE EXCEPTION 'Billetage différent du montant attendu' USING ERRCODE='22023'; END IF;

 PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text,721));
 SELECT * INTO existing FROM public.forex_cash_requests WHERE id=p_request_id FOR UPDATE;
 IF FOUND THEN
    IF existing.executed_at IS NULL OR
       ROW(existing.requested_by,existing.buy_usd,existing.rate,existing.usd_amount,
           existing.received_notes,existing.given_notes,existing.usd_register_id,existing.cdf_register_id)
       IS DISTINCT FROM ROW(auth.uid(),p_buy_usd,p_expected_rate,p_usd_amount,
           p_received_notes,p_given_notes,p_usd_register,p_cdf_register)
    THEN RAISE EXCEPTION 'Référence de change déjà utilisée' USING ERRCODE='22023'; END IF;
    RETURN p_request_id;
 END IF;

 request_id := public.submit_forex_cash_request(p_buy_usd,p_received_notes,p_given_notes);
 UPDATE public.forex_cash_requests SET id=p_request_id
 WHERE id=request_id AND rate=p_expected_rate;
 IF NOT FOUND THEN RAISE EXCEPTION 'Taux modifié. Actualisez la cotation.' USING ERRCODE='22023'; END IF;
 PERFORM public.approve_forex_cash_request(p_request_id,p_usd_register,p_cdf_register);
 RETURN p_request_id;
END;
$$;

REVOKE ALL ON FUNCTION public.execute_dashboard_cash_exchange(uuid,boolean,numeric,numeric,jsonb,jsonb,uuid,uuid)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.execute_dashboard_cash_exchange(uuid,boolean,numeric,numeric,jsonb,jsonb,uuid,uuid)
 TO authenticated;

COMMIT;
