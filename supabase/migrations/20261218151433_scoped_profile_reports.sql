INSERT INTO public.permissions(code) VALUES ('reports.site')
ON CONFLICT(code) DO NOTHING;
INSERT INTO public.role_permissions(role_code,permission_code) VALUES ('site_manager','reports.site')
ON CONFLICT DO NOTHING;

CREATE FUNCTION public.can_read_management_reports()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT public.has_rbac_permission('finance.reports')
     OR public.has_rbac_permission('reports.site');
$$;
REVOKE ALL ON FUNCTION public.can_read_management_reports() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_read_management_reports() TO authenticated;

DO $$
DECLARE target regprocedure; original text; updated text;
BEGIN
 FOREACH target IN ARRAY ARRAY[
   'public.get_report_profit(timestamptz,timestamptz,text)'::regprocedure,
   'public.get_decision_report(timestamptz,timestamptz,text)'::regprocedure,
   'public.list_report_transactions(timestamptz,timestamptz,text,text,integer)'::regprocedure,
   'public.get_accounting_dashboard_without_forex(timestamptz,timestamptz,text,boolean)'::regprocedure
 ] LOOP
   original:=pg_catalog.pg_get_functiondef(target);
   updated:=replace(original, 'public.has_rbac_permission(''finance.reports'')',
      'public.can_read_management_reports()');
   IF target::text LIKE '%get_accounting_dashboard_without_forex%' THEN
     updated:=replace(updated, 'OR NOT public.has_rbac_permission(''finance.treasury'')',
       'OR NOT (public.has_rbac_permission(''finance.treasury'') OR public.has_rbac_permission(''reports.site''))');
   END IF;
   IF original=updated THEN RAISE EXCEPTION 'Missing report guard on %', target; END IF;
   EXECUTE updated;
 END LOOP;
END $$;

CREATE FUNCTION public.get_individual_report_tabs()
RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT coalesce(array_agg(DISTINCT t.tab ORDER BY t.tab),'{}')
 FROM public.user_roles r
 JOIN public.user_profiles p ON p.id=r.user_id
 JOIN (VALUES
   ('cashier','financier'),('warehouse_staff','inventaire'),
   ('sales_rep','ventes'),('sales_rep','clients'),
   ('acheteur','achats'),('delivery_agent','livraisons'),
   ('waiter','restaurant'),('chef','restaurant'),
   ('b2b_customer','commandes'),('b2b_customer','documents'),('b2b_customer','paiements')
 ) t(role,tab) ON t.role=r.role_code
 WHERE p.id=auth.uid() AND p.is_active AND NOT coalesce(p.must_change_password,false)
$$;
REVOKE ALL ON FUNCTION public.get_individual_report_tabs() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_individual_report_tabs() TO authenticated;

CREATE FUNCTION public.get_individual_report(
 p_tab text,p_start timestamptz,p_end timestamptz,p_currency text,p_offset integer DEFAULT 0
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
DECLARE actor uuid:=auth.uid();
BEGIN
 IF actor IS NULL OR p_tab IS NULL OR NOT (p_tab=ANY(public.get_individual_report_tabs())) THEN
   RAISE EXCEPTION 'Rapport hors périmètre' USING ERRCODE='42501';
 END IF;
 IF p_start IS NULL OR p_end IS NULL OR p_start>=p_end
  OR coalesce(p_currency,'') NOT IN ('CDF','USD') OR p_offset IS NULL OR p_offset<0 THEN
   RAISE EXCEPTION 'Filtres de rapport invalides' USING ERRCODE='22023';
 END IF;
 RETURN (
   WITH events AS (
     SELECT j.id,j.operation_date,j.reference_document AS reference,j.amount,j.currency,
       j.direction,j.impact_summary AS detail
     FROM public.operation_journal j
     WHERE j.operation_date>=p_start AND j.operation_date<p_end
       AND (j.currency IS NULL OR j.currency=p_currency)
       AND CASE p_tab
         WHEN 'financier' THEN j.source_table IN ('cash_movements','cash_registers','forex_cash_requests')
         WHEN 'inventaire' THEN j.source_table='stock_movements'
         WHEN 'livraisons' THEN j.source_table='cash_movements' AND j.operation_type='encaissement'
           AND EXISTS (SELECT FROM public.cash_movements m JOIN public.cash_registers c ON c.id=m.cash_register_id
                       WHERE m.id=j.source_id AND c.delivery_driver_id=actor)
         WHEN 'restaurant' THEN j.source_table='restaurant_tickets' OR j.operation_type='encaissement_restaurant'
         WHEN 'commandes' THEN j.operation_type='vente'
         WHEN 'documents' THEN j.operation_type IN ('facture','livraison')
         WHEN 'paiements' THEN j.operation_type='encaissement'
         ELSE false END
       AND (
         (p_tab IN ('commandes','documents','paiements') AND EXISTS (
           SELECT FROM public.customers c WHERE c.id=j.customer_id AND c.user_id=actor AND c.is_active
         ))
         OR (p_tab NOT IN ('commandes','documents','paiements') AND j.actor_user_id=actor
          AND j.warehouse_id IS NOT NULL AND public.can_access_warehouse(j.warehouse_id))
       )
     UNION ALL
     SELECT o.id,o.order_date,o.order_number,o.total_amount,o.currency,'internal',
       concat_ws(' · ',c.company_name,o.order_status)
     FROM public.sales_orders o JOIN public.customers c ON c.id=o.customer_id
     WHERE p_tab='ventes' AND o.sales_rep_id=actor AND c.commercial_id=actor
       AND o.warehouse_id IS NOT NULL AND public.can_access_warehouse(o.warehouse_id)
       AND o.order_date>=p_start AND o.order_date<p_end AND o.currency=p_currency
     UNION ALL
     SELECT o.id,o.purchase_date,o.purchase_number,o.total_amount,o.currency,'internal',
       concat_ws(' · ',s.company_name,o.status)
     FROM public.purchases o LEFT JOIN public.suppliers s ON s.id=o.supplier_id
     WHERE p_tab='achats' AND o.created_by=actor
       AND o.warehouse_id IS NOT NULL AND public.can_access_warehouse(o.warehouse_id)
       AND o.purchase_date>=p_start AND o.purchase_date<p_end AND o.currency=p_currency
     UNION ALL
     SELECT d.id,d.created_at,o.order_number,NULL,NULL,'internal',
       concat_ws(' · ',c.company_name,d.status)
     FROM public.deliveries d JOIN public.delivery_routes r ON r.id=d.route_id
     JOIN public.sales_orders o ON o.id=d.order_id LEFT JOIN public.customers c ON c.id=o.customer_id
     WHERE p_tab='livraisons' AND r.driver_id=actor
       AND coalesce(d.warehouse_id,o.warehouse_id) IS NOT NULL
       AND public.can_access_warehouse(coalesce(d.warehouse_id,o.warehouse_id))
       AND d.created_at>=p_start AND d.created_at<p_end
     UNION ALL
     SELECT c.id,c.created_at,c.company_name,NULL,NULL,'internal','Client du portefeuille'
     FROM public.customers c WHERE p_tab='clients' AND c.is_active AND c.commercial_id=actor
       AND c.warehouse_id IS NOT NULL AND public.can_access_warehouse(c.warehouse_id)
   ), page AS (
     SELECT * FROM events ORDER BY operation_date DESC,id DESC LIMIT 50 OFFSET p_offset
   )
   SELECT jsonb_build_object(
     'count',(SELECT count(*) FROM events),
     'incoming',(SELECT coalesce(sum(amount),0) FROM events WHERE direction='in'),
     'outgoing',(SELECT coalesce(sum(amount),0) FROM events WHERE direction='out'),
     'total',(SELECT coalesce(sum(amount),0) FROM events WHERE p_tab IN ('ventes','achats')),
     'rows',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY operation_date DESC,id DESC),'[]') FROM page p)
   )
 );
END;
$$;
REVOKE ALL ON FUNCTION public.get_individual_report(text,timestamptz,timestamptz,text,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_individual_report(text,timestamptz,timestamptz,text,integer) TO authenticated;
