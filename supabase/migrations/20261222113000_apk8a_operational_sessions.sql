BEGIN;

-- Operational selectors return labels and denominations only. The private
-- treasury balances and the existing cash-register write policies stay intact.
CREATE FUNCTION public.list_operational_site_cash(p_site uuid)
RETURNS TABLE(id uuid,name text,currency text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT c.id,c.name::text,c.currency::text
 FROM public.cash_registers c
 JOIN public.warehouse_locations w ON w.id=c.warehouse_id AND w.is_active
 WHERE public.daily_control_has_role('cashier','site_manager')
   AND EXISTS (SELECT FROM public.user_warehouses a
     WHERE a.user_id=auth.uid() AND a.warehouse_id=p_site)
   AND c.warehouse_id=p_site AND c.is_active AND c.delivery_driver_id IS NULL
   AND c.currency IN ('CDF','USD')
 ORDER BY c.currency,c.name,c.id
$$;

CREATE FUNCTION public.is_daily_cash_open(p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT public.daily_control_has_role('cashier')
   AND EXISTS(SELECT FROM public.user_warehouses a
      WHERE a.user_id=auth.uid() AND a.warehouse_id=p_site)
   AND EXISTS(SELECT FROM public.daily_control_sessions s
      WHERE s.warehouse_id=p_site AND s.kind='cash' AND s.status='open'
        AND s.session_date=public.daily_control_day());
$$;
REVOKE ALL ON FUNCTION public.is_daily_cash_open(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.is_daily_cash_open(uuid) TO authenticated;

CREATE FUNCTION public.list_daily_stock_count(p_site uuid)
RETURNS TABLE(id uuid,product_id uuid,quantity integer,products jsonb,unit_cost_cdf numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT s.id,s.product_id,s.quantity,
   jsonb_build_object('name',p.name,'unit_of_measure',p.unit_of_measure),
   CASE WHEN v.quantity=s.quantity AND v.quantity>0 THEN v.value_cdf/v.quantity END
 FROM public.inventory_stock s
 JOIN public.products p ON p.id=s.product_id
 JOIN public.warehouse_locations w ON w.id=s.warehouse_id AND w.is_active
 LEFT JOIN public.inventory_valuations v ON v.stock_id=s.id
 WHERE s.warehouse_id=p_site
   AND public.daily_control_has_role('warehouse_staff')
   AND EXISTS(SELECT FROM public.user_warehouses a
     WHERE a.user_id=auth.uid() AND a.warehouse_id=p_site)
 ORDER BY s.id
$$;

REVOKE ALL ON FUNCTION public.list_operational_site_cash(uuid),
 public.list_daily_stock_count(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_operational_site_cash(uuid),
 public.list_daily_stock_count(uuid) TO authenticated;

CREATE FUNCTION public.list_daily_stock_review(p_session uuid)
RETURNS TABLE(product_id uuid,opening_theoretical integer,opening_quantity integer,
 closing_theoretical integer,closing_quantity integer,products jsonb,unit_cost_cdf numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT l.product_id,l.opening_theoretical,l.opening_quantity,l.closing_theoretical,l.closing_quantity,
   jsonb_build_object('name',p.name,'unit_of_measure',p.unit_of_measure),
   CASE WHEN s.status='pending_opening_approval' THEN l.opening_unit_cost_cdf ELSE l.closing_unit_cost_cdf END
 FROM public.daily_control_stock_lines l JOIN public.daily_control_sessions s ON s.id=l.session_id
 JOIN public.products p ON p.id=l.product_id
 WHERE l.session_id=p_session AND s.kind='stock' AND public.daily_control_has_role('comptable')
 ORDER BY l.product_id
$$;
REVOKE ALL ON FUNCTION public.list_daily_stock_review(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_daily_stock_review(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_daily_control_z(p_session uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions;
BEGIN
 SELECT * INTO s FROM public.daily_control_sessions WHERE id=p_session;
 IF s.id IS NULL OR NOT public.can_read_daily_control_session(s.kind,s.warehouse_id,s.initiated_by) THEN
  RAISE EXCEPTION 'Rapport Z hors périmètre' USING ERRCODE='42501';
 END IF;
 IF s.status<>'closed' THEN RAISE EXCEPTION 'Le rapport Z est disponible après approbation' USING ERRCODE='55000'; END IF;
 RETURN jsonb_build_object(
   'session',to_jsonb(s),
   'warehouse',(SELECT w.name FROM public.warehouse_locations w WHERE w.id=s.warehouse_id),
   'lines',CASE s.kind WHEN 'cash' THEN (
     SELECT coalesce(jsonb_agg(to_jsonb(l)||jsonb_build_object(
       'name',c.name,'received',coalesce(x.received,0),'paid',coalesce(x.paid,0),
       'transfer_in',coalesce(x.transfer_in,0),'transfer_out',coalesce(x.transfer_out,0),
       'loss',greatest(-l.variance,0))
      ORDER BY l.currency,c.name,c.id),'[]')
     FROM public.daily_control_cash_lines l JOIN public.cash_registers c ON c.id=l.cash_register_id
     LEFT JOIN LATERAL (
       SELECT sum(m.amount) FILTER(WHERE m.movement_type='in' AND coalesce(m.related_entity_type,'') NOT LIKE 'transfer_cash_%') AS received,
              sum(m.amount) FILTER(WHERE m.movement_type='out' AND coalesce(m.related_entity_type,'') NOT LIKE 'transfer_cash_%') AS paid,
              sum(m.amount) FILTER(WHERE m.movement_type='in' AND m.related_entity_type LIKE 'transfer_cash_%') AS transfer_in,
              sum(m.amount) FILTER(WHERE m.movement_type='out' AND m.related_entity_type LIKE 'transfer_cash_%') AS transfer_out
       FROM public.cash_movements m WHERE m.cash_register_id=l.cash_register_id
        AND m.created_at>=s.opened_at AND m.created_at<s.closing_requested_at
     ) x ON true WHERE l.session_id=s.id
   ) ELSE (
     SELECT coalesce(jsonb_agg(to_jsonb(l)-'closing_unit_cost_cdf'-'opening_unit_cost_cdf'||jsonb_build_object(
       'product_name',p.name,'unit',p.unit_of_measure,'stock_in',coalesce(x.quantity_in,0),
       'stock_out',coalesce(x.quantity_out,0),'adjustments',coalesce(x.adjustment,0),
       'missing_quantity',greatest(-l.variance,0),
       'opening_variance',l.opening_quantity-l.opening_theoretical)
       || CASE WHEN public.daily_control_has_role('admin','manager','comptable')
           OR (public.daily_control_has_role('warehouse_staff') AND s.initiated_by=auth.uid()
               AND public.can_access_warehouse(s.warehouse_id)) THEN
         jsonb_build_object('opening_variance_value_cdf',
           CASE WHEN l.opening_quantity=l.opening_theoretical THEN 0
             ELSE round((l.opening_quantity-l.opening_theoretical)*l.opening_unit_cost_cdf,2) END,
           'variance_value_cdf',
           CASE WHEN l.variance=0 THEN 0 ELSE round(l.variance*l.closing_unit_cost_cdf,2) END)
         ELSE '{}'::jsonb END
      ORDER BY p.name,p.id),'[]')
     FROM public.daily_control_stock_lines l JOIN public.products p ON p.id=l.product_id
     LEFT JOIN LATERAL (
      SELECT sum(m.quantity) FILTER(WHERE m.movement_type IN ('in','return')) AS quantity_in,
       sum(m.quantity) FILTER(WHERE m.movement_type='out') AS quantity_out,
       sum(m.quantity) FILTER(WHERE m.movement_type='adjustment') AS adjustment
      FROM public.stock_movements m WHERE m.product_id=p.id AND m.warehouse_id=s.warehouse_id
         AND m.created_at>=s.opened_at AND m.created_at<s.closing_requested_at
     ) x ON true WHERE l.session_id=s.id
   ) END
 );
END
$$;

COMMIT;
