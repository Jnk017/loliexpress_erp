BEGIN;

-- A cash-exchange request needs an approved drawer for both legs at its site.
-- The existing posting trigger still checks the exact drawers at execution.
CREATE FUNCTION public.can_submit_site_forex()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT auth.uid() IS NOT NULL
   AND public.has_rbac_permission('finance.expenses.request')
   AND EXISTS (
     SELECT 1
     FROM public.daily_control_sessions s
     JOIN public.daily_control_cash_lines l ON l.session_id=s.id
     JOIN public.cash_registers c ON c.id=l.cash_register_id
     WHERE s.warehouse_id=public.assigned_warehouse() AND c.warehouse_id=s.warehouse_id
       AND s.kind='cash' AND s.status='open' AND s.session_date=public.daily_control_day()
       AND c.is_active AND c.delivery_driver_id IS NULL AND c.currency IN ('CDF','USD')
     HAVING count(DISTINCT c.currency)=2
   );
$$;

REVOKE ALL ON FUNCTION public.can_submit_site_forex() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.can_submit_site_forex() TO authenticated;

CREATE FUNCTION public.require_open_drawers_for_forex_request()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.can_submit_site_forex() THEN
   RAISE EXCEPTION 'Une caisse CDF et une caisse USD approuvées sont nécessaires pour demander un change'
     USING ERRCODE='55000';
 END IF;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.require_open_drawers_for_forex_request() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER require_open_drawers_for_forex_request BEFORE INSERT ON public.forex_cash_requests
 FOR EACH ROW EXECUTE FUNCTION public.require_open_drawers_for_forex_request();


CREATE FUNCTION public.list_stock_count_responsibles(p_site uuid)
RETURNS TABLE(id uuid,full_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT p.id,p.full_name::text
 FROM public.user_profiles p JOIN public.user_warehouses w ON w.user_id=p.id
 WHERE w.warehouse_id=p_site AND p.is_active
   AND public.has_rbac_permission('stock.manage') AND public.can_access_warehouse(p_site)
 ORDER BY p.full_name,p.id;
$$;
REVOKE ALL ON FUNCTION public.list_stock_count_responsibles(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_stock_count_responsibles(uuid) TO authenticated;

CREATE FUNCTION public.record_physical_stock_count(p_product_id uuid, p_warehouse_id uuid, p_expected_quantity integer, p_counted_quantity integer, p_reason text, p_responsible uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_stock public.inventory_stock%ROWTYPE;
  v_reference uuid := gen_random_uuid();
BEGIN
    IF NOT public.can_access_warehouse(p_warehouse_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
  IF NOT public.has_rbac_permission('stock.manage') THEN
    RAISE EXCEPTION 'Physical stock count denied' USING ERRCODE = '42501';
  END IF;
  IF p_expected_quantity IS NULL OR p_counted_quantity IS NULL OR p_counted_quantity < 0
    OR (p_expected_quantity<>p_counted_quantity AND nullif(btrim(p_reason), '') IS NULL) THEN
    RAISE EXCEPTION 'Nonnegative count and reason required' USING ERRCODE = '22023';
  END IF;
  PERFORM public.require_daily_control_open('stock',p_warehouse_id);
  IF p_expected_quantity<>p_counted_quantity AND
    NOT public.daily_cash_variance_responsible(p_warehouse_id,p_responsible) THEN
    RAISE EXCEPTION 'Responsable actif du site obligatoire en cas d’écart' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (SELECT FROM public.products WHERE id = p_product_id AND is_active)
    OR NOT EXISTS (SELECT FROM public.warehouse_locations WHERE id = p_warehouse_id AND is_active) THEN
    RAISE EXCEPTION 'Product or warehouse unavailable' USING ERRCODE = '23503';
  END IF;
  SELECT * INTO v_stock FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id = p_warehouse_id FOR UPDATE;
  IF NOT FOUND OR v_stock.quantity IS DISTINCT FROM p_expected_quantity THEN
    RAISE EXCEPTION 'Stock changed; reload before recording the count' USING ERRCODE = '40001';
  END IF;
  IF p_counted_quantity <> p_expected_quantity THEN
    PERFORM public.adjust_stock(p_product_id, p_warehouse_id,
      p_counted_quantity - p_expected_quantity, p_reason, v_reference, 'physical_count');
  END IF;
  INSERT INTO public.audit_logs(table_name, record_id, action_type, new_values, user_id)
    VALUES ('inventory_stock', v_stock.id, 'update', jsonb_build_object(
      'physical_count_id', v_reference, 'expected_quantity', p_expected_quantity,
      'counted_quantity', p_counted_quantity, 'reason', btrim(p_reason), 'responsible_user_id', p_responsible), auth.uid());
  RETURN v_reference;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.record_physical_stock_count(uuid,uuid,integer,integer,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.record_physical_stock_count(uuid,uuid,integer,integer,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.record_physical_stock_count(uuid,uuid,integer,integer,text,uuid) TO authenticated;

COMMIT;
