BEGIN;

CREATE OR REPLACE FUNCTION public.list_cash_reconciliation()
RETURNS TABLE (id uuid,name text,currency text,recorded_balance numeric,
    ledger_balance numeric,difference numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT c.id,c.name::text,c.currency::text,c.current_balance,
     balance.amount,c.current_balance-balance.amount
 FROM public.cash_registers c
 CROSS JOIN LATERAL (
   SELECT coalesce(sum(CASE WHEN x.movement_type='in' THEN x.amount ELSE -x.amount END),0) AS net,
          coalesce(bool_or(x.related_entity_type='opening_balance'),false) AS has_opening_movement
   FROM public.cash_movements x
   WHERE x.cash_register_id=c.id AND x.currency=c.currency
 ) movements
 CROSS JOIN LATERAL (
   SELECT movements.net + CASE WHEN movements.has_opening_movement THEN 0
        ELSE coalesce(c.opening_balance,0) END AS amount
 ) balance
 WHERE auth.uid() IS NOT NULL AND public.has_rbac_permission('finance.treasury')
   AND c.is_active AND public.can_access_warehouse(c.warehouse_id)
 ORDER BY c.currency,c.name,c.id
$$;

COMMIT;
