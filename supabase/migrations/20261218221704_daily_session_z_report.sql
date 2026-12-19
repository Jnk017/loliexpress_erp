-- Keep weighted costing for a counted surplus when a reconciled cost exists.
DO $$
DECLARE source text;
BEGIN
 source:=pg_get_functiondef('public.record_inventory_movement_cost()'::regprocedure);
 IF strpos(source,'NEW.reference_type = ''purchase_receipt''')=0 THEN
   RAISE EXCEPTION 'Structure de valorisation non reconnue';
 END IF;
 EXECUTE replace(source,
 'ELSIF delta > 0 AND NEW.reference_type = ''purchase_receipt'' THEN',
 'ELSIF delta > 0 AND NEW.reference_type IN (''daily_stock_variance'',''daily_stock_opening_variance'') THEN
    SELECT round((CASE WHEN NEW.reference_type=''daily_stock_opening_variance'' THEN l.opening_unit_cost_cdf
      ELSE l.closing_unit_cost_cdf END)*delta,12) INTO movement_value
    FROM public.daily_control_stock_lines l JOIN public.daily_control_sessions s ON s.id=l.session_id
    WHERE l.session_id=NEW.reference_id AND l.product_id=NEW.product_id
      AND s.warehouse_id=NEW.warehouse_id AND (
        (NEW.reference_type=''daily_stock_variance'' AND s.status=''pending_closing_approval'' AND l.variance=delta)
         OR (NEW.reference_type=''daily_stock_opening_variance'' AND s.status=''pending_opening_approval''
             AND l.opening_quantity-l.opening_theoretical=delta));
  ELSIF delta > 0 AND NEW.reference_type = ''purchase_receipt'' THEN');
END $$;

CREATE FUNCTION public.get_daily_control_z(p_session uuid)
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
       'missing_quantity',greatest(-l.variance,0))
       || CASE WHEN public.daily_control_has_role('admin','manager','comptable') THEN
         jsonb_build_object('variance_value_cdf',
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
REVOKE ALL ON FUNCTION public.get_daily_control_z(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_daily_control_z(uuid) TO authenticated;
