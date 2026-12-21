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

COMMIT;
