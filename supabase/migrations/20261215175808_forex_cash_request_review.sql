BEGIN;

ALTER TABLE public.forex_cash_requests
  ADD COLUMN rejected_at timestamptz,
  ADD COLUMN rejected_by uuid REFERENCES public.user_profiles(id),
  ADD COLUMN rejection_reason text,
  ADD CONSTRAINT forex_cash_request_decision_check CHECK (
    (rejected_at IS NULL AND rejected_by IS NULL AND rejection_reason IS NULL)
    OR (rejected_at IS NOT NULL AND rejected_by IS NOT NULL AND rejection_reason IS NOT NULL AND executed_at IS NULL)
  );

CREATE OR REPLACE FUNCTION public.capture_forex_warehouse()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF public.has_cross_site_visibility() THEN RETURN NEW; END IF;
  NEW.warehouse_id := public.assigned_warehouse();
  IF NEW.warehouse_id IS NULL THEN
    RAISE EXCEPTION 'Un site de rattachement est requis' USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END;
$$;

ALTER POLICY forex_cash_requests_read ON public.forex_cash_requests
USING (
  requested_by=(SELECT auth.uid())
  OR ((SELECT public.has_rbac_permission('fx.rates.manage'))
      AND ((warehouse_id IS NULL AND (SELECT public.has_global_warehouse_access()))
           OR (warehouse_id IS NOT NULL AND public.can_access_warehouse(warehouse_id))))
);

CREATE FUNCTION public.can_review_forex_request(p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL AND public.has_rbac_permission('fx.rates.manage')
    AND CASE WHEN p_site IS NULL THEN public.has_global_warehouse_access()
             ELSE public.can_access_warehouse(p_site) END
$$;

ALTER FUNCTION public.approve_forex_cash_request(uuid,uuid,uuid)
  RENAME TO execute_approved_forex_request;
REVOKE ALL ON FUNCTION public.execute_approved_forex_request(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.approve_forex_cash_request(p_id uuid,p_usd_register uuid,p_cdf_register uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE request public.forex_cash_requests;
BEGIN
  SELECT * INTO request FROM public.forex_cash_requests WHERE id=p_id FOR UPDATE;
  IF NOT FOUND OR NOT public.can_review_forex_request(request.warehouse_id) THEN
    RAISE EXCEPTION 'Approbation de change refusée' USING ERRCODE='42501';
  END IF;
  IF request.rejected_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cette demande a déjà été rejetée' USING ERRCODE='22023';
  END IF;
  IF request.warehouse_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.cash_registers u JOIN public.cash_registers c ON c.warehouse_id=u.warehouse_id
    WHERE u.id=p_usd_register AND c.id=p_cdf_register AND u.warehouse_id=request.warehouse_id
  ) THEN
    RAISE EXCEPTION 'Sélectionnez les caisses du site de la demande' USING ERRCODE='22023';
  END IF;
  PERFORM public.execute_approved_forex_request(p_id,p_usd_register,p_cdf_register);
END;
$$;

CREATE FUNCTION public.reject_forex_cash_request(p_id uuid,p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE request public.forex_cash_requests;
BEGIN
  SELECT * INTO request FROM public.forex_cash_requests WHERE id=p_id FOR UPDATE;
  IF NOT FOUND OR NOT public.can_review_forex_request(request.warehouse_id) THEN
    RAISE EXCEPTION 'Rejet de change refusé' USING ERRCODE='42501';
  END IF;
  IF request.executed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cette opération a déjà été exécutée' USING ERRCODE='22023';
  END IF;
  IF request.rejected_at IS NOT NULL THEN
    IF request.rejected_by=auth.uid() AND request.rejection_reason=btrim(p_reason) THEN RETURN; END IF;
    RAISE EXCEPTION 'Cette demande a déjà été rejetée' USING ERRCODE='22023';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Saisissez un motif de rejet' USING ERRCODE='22023';
  END IF;
  UPDATE public.forex_cash_requests SET rejected_at=now(),rejected_by=auth.uid(),
    rejection_reason=btrim(p_reason) WHERE id=p_id;
  INSERT INTO public.audit_logs(table_name,record_id,action_type,user_id,new_values)
  VALUES ('forex_cash_requests',p_id,'update',auth.uid(),jsonb_build_object('rejection_reason',btrim(p_reason)));
END;
$$;

ALTER FUNCTION public.get_accounting_dashboard(timestamptz,timestamptz,text,boolean)
  RENAME TO get_accounting_dashboard_without_forex;
REVOKE ALL ON FUNCTION public.get_accounting_dashboard_without_forex(timestamptz,timestamptz,text,boolean) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.get_accounting_dashboard(
  p_start timestamptz,p_end timestamptz,p_currency text,p_include_position boolean DEFAULT true
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE dashboard jsonb;
BEGIN
  dashboard := public.get_accounting_dashboard_without_forex(p_start,p_end,p_currency,p_include_position);
  RETURN dashboard || jsonb_build_object('counterForexSpreadCdf', (
    SELECT coalesce(sum(f.result_cdf),0)
    FROM public.treasury_fx_results f
    JOIN public.forex_cash_requests r ON r.id=f.source_id
    JOIN public.cash_registers c ON c.id=r.usd_register_id
    WHERE f.source_type='forex_usd' AND f.recognized_at>=p_start AND f.recognized_at<p_end
      AND public.can_access_warehouse(c.warehouse_id)
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.capture_forex_warehouse(),public.can_review_forex_request(uuid),
 public.approve_forex_cash_request(uuid,uuid,uuid),public.reject_forex_cash_request(uuid,text),
 public.get_accounting_dashboard(timestamptz,timestamptz,text,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.approve_forex_cash_request(uuid,uuid,uuid),
 public.reject_forex_cash_request(uuid,text),public.get_accounting_dashboard(timestamptz,timestamptz,text,boolean)
 TO authenticated;

COMMIT;
