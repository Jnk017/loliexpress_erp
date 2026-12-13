BEGIN;
CREATE FUNCTION public.list_cash_reconciliation()
RETURNS TABLE (id uuid,name text,currency text,recorded_balance numeric,
    ledger_balance numeric,difference numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT c.id,c.name::text,c.currency::text,c.current_balance,
     c.opening_balance+m.net,
     c.current_balance-c.opening_balance-m.net
 FROM public.cash_registers c
 CROSS JOIN LATERAL (
   SELECT coalesce(sum(CASE WHEN x.movement_type='in' THEN x.amount ELSE -x.amount END),0) AS net
   FROM public.cash_movements x WHERE x.cash_register_id=c.id AND x.currency=c.currency
 ) m
 WHERE auth.uid() IS NOT NULL AND public.has_rbac_permission('finance.treasury')
   AND c.is_active AND public.can_access_warehouse(c.warehouse_id)
 ORDER BY c.currency,c.name,c.id
$$;
REVOKE ALL ON FUNCTION public.list_cash_reconciliation() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_cash_reconciliation() TO authenticated;
COMMIT;
