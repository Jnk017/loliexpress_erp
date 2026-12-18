CREATE OR REPLACE FUNCTION public.get_decision_report(p_start timestamptz,p_end timestamptz,p_currency text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_rbac_permission('finance.reports') THEN
   RAISE EXCEPTION 'Report access denied' USING ERRCODE='42501';
 END IF;
 IF p_start IS NULL OR p_end IS NULL OR p_start>=p_end OR coalesce(p_currency,'') NOT IN ('CDF','USD') THEN
   RAISE EXCEPTION 'Invalid report filters' USING ERRCODE='22023';
 END IF;
 RETURN (
 WITH cutoff AS (
   SELECT date_trunc('month',least(p_end,now()) AT TIME ZONE 'Africa/Kinshasa') AS month
 ), orders AS (
   SELECT o.id,o.order_number AS reference,o.order_date AS date,o.total_amount AS amount,
          o.customer_id,coalesce(c.company_name,'Client non renseigné') AS customer,
          o.sales_rep_id,coalesce(u.full_name,'Non attribué') AS representative
   FROM public.sales_orders o LEFT JOIN public.customers c ON c.id=o.customer_id
     LEFT JOIN public.user_profiles u ON u.id=o.sales_rep_id
   WHERE public.can_access_warehouse(o.warehouse_id) AND o.currency=p_currency
     AND o.order_status IS DISTINCT FROM 'cancelled' AND o.order_date>=p_start AND o.order_date<p_end
 ), lines AS (
   SELECT o.reference,o.date,i.line_total AS amount,i.quantity,p.id AS product_id,p.name AS product,
          coalesce(c.name,'Sans catégorie') AS category,c.id AS category_id
   FROM orders o JOIN public.order_items i ON i.order_id=o.id
     LEFT JOIN public.products p ON p.id=i.product_id LEFT JOIN public.product_categories c ON c.id=p.category_id
 ), history AS (
   SELECT to_char(date_trunc('month',o.order_date AT TIME ZONE 'Africa/Kinshasa'),'YYYY-MM') AS month,
          o.order_number AS reference,o.order_date AS date,o.total_amount AS amount
   FROM public.sales_orders o CROSS JOIN cutoff d
   WHERE o.currency=p_currency AND public.can_access_warehouse(o.warehouse_id)
     AND o.order_status IS DISTINCT FROM 'cancelled'
     AND o.order_date>=(d.month-interval '3 months') AT TIME ZONE 'Africa/Kinshasa'
     AND o.order_date<d.month AT TIME ZONE 'Africa/Kinshasa'
 ), lifetime AS (
   SELECT o.customer_id,count(*) AS orders,sum(o.total_amount) AS amount
   FROM public.sales_orders o
   WHERE o.currency=p_currency AND o.customer_id IS NOT NULL AND public.can_access_warehouse(o.warehouse_id)
     AND o.order_status IS DISTINCT FROM 'cancelled' AND o.order_date<least(p_end,now())
   GROUP BY o.customer_id
 ), purchases AS (
   SELECT p.purchase_number AS reference,p.purchase_date AS date,p.total_amount AS amount,
          p.supplier_id,coalesce(s.company_name,'Fournisseur non renseigné') AS supplier,p.status,
          extract(epoch FROM (r.first_receipt-p.purchase_date))/86400 AS lead_days
   FROM public.purchases p LEFT JOIN public.suppliers s ON s.id=p.supplier_id
   LEFT JOIN LATERAL (
     SELECT min(pr.created_at) AS first_receipt
     FROM public.purchase_items i JOIN public.purchase_receipts pr ON pr.purchase_item_id=i.id
     WHERE i.purchase_id=p.id AND public.can_access_warehouse(pr.warehouse_id)
       AND pr.created_at>=p.purchase_date AND pr.created_at<p_end
   ) r ON true
   WHERE p.purchase_date>=p_start AND p.purchase_date<p_end AND p.currency=p_currency
     AND p.status IS DISTINCT FROM 'cancelled' AND public.can_access_warehouse(p.warehouse_id)
 ), expenses AS (
   SELECT l.reference,l.occurred_at AS date,l.amount,e.category,
          coalesce(w.name,'Site non renseigné') AS warehouse
   FROM public.report_accounting_lines(p_start,p_end,p_currency) l
   JOIN public.expenses e ON e.id=l.id LEFT JOIN public.warehouse_locations w ON w.id=e.warehouse_id
   WHERE l.kind='expense'
 ), receivables AS (
   SELECT b.invoice_id,i.invoice_number AS reference,b.due_date,b.outstanding_amount,
          coalesce(c.company_name,'Client non renseigné') AS customer,c.email,c.phone
   FROM public.invoice_open_balances b JOIN public.invoices i ON i.id=b.invoice_id
     LEFT JOIN public.customers c ON c.id=b.customer_id
   WHERE b.currency=p_currency AND public.can_access_invoice_site(i.order_id,i.customer_id)
 ), stock AS (
   SELECT s.id,s.product_id,p.name AS product,p.sku,w.name AS warehouse,s.quantity,s.reorder_level,
          CASE WHEN s.quantity=0 THEN 0 WHEN v.quantity=s.quantity THEN v.value_cdf END AS value_cdf
   FROM public.inventory_stock s JOIN public.products p ON p.id=s.product_id
     JOIN public.warehouse_locations w ON w.id=s.warehouse_id
     LEFT JOIN public.inventory_valuations v ON v.stock_id=s.id
   WHERE public.can_access_warehouse(s.warehouse_id)
 ), activity AS (
   SELECT w.name AS warehouse,m.created_at AS date,m.quantity,m.movement_type::text AS reference,
          p.name AS product
   FROM public.stock_movements m JOIN public.warehouse_locations w ON w.id=m.warehouse_id
     JOIN public.products p ON p.id=m.product_id
   WHERE m.created_at>=p_start AND m.created_at<p_end AND public.can_access_warehouse(m.warehouse_id)
 ), rotation AS (
   SELECT w.name AS warehouse,
     round((sum(r.issued_cdf)/nullif(sum(r.average_stock_cdf),0)),2) AS turns
   FROM public.inventory_stock s JOIN public.warehouse_locations w ON w.id=s.warehouse_id
   LEFT JOIN public.inventory_valuations v ON v.stock_id=s.id
   CROSS JOIN LATERAL (
     SELECT CASE WHEN count(*) FILTER(WHERE m.created_at>=least(p_end,now()))=0
         THEN coalesce(v.value_cdf,CASE WHEN s.quantity=0 THEN 0 END)
         ELSE v.value_cdf-coalesce(sum(c.value_delta_cdf) FILTER(WHERE m.created_at>=least(p_end,now())),0) END AS end_value,
       sum(c.value_delta_cdf) AS delta,
       coalesce(sum(-c.value_delta_cdf) FILTER(WHERE m.created_at<least(p_end,now())
         AND m.reference_type='customer_handover'),0) AS issued_cdf,
       count(*) FILTER(WHERE c.value_delta_cdf IS NULL) AS missing
     FROM public.stock_movements m LEFT JOIN public.inventory_movement_costs c ON c.movement_id=m.id
     WHERE m.product_id=s.product_id AND m.warehouse_id=s.warehouse_id AND m.created_at>=p_start
   ) a
   CROSS JOIN LATERAL (
     SELECT a.issued_cdf, (
       (coalesce(v.value_cdf,CASE WHEN s.quantity=0 THEN 0 END)-coalesce(a.delta,0))+a.end_value
     )/2 AS average_stock_cdf
   ) r
   WHERE public.can_access_warehouse(s.warehouse_id)
   GROUP BY w.id,w.name
   HAVING bool_and(a.missing=0 AND r.average_stock_cdf>=0 AND r.average_stock_cdf IS NOT NULL)
     AND sum(r.average_stock_cdf)>0 AND p_start<now()
     AND NOT bool_or(EXISTS (SELECT FROM public.inventory_opening_costs op WHERE op.stock_id=s.id AND op.entered_at>=p_start))
 )
 SELECT jsonb_build_object(
   'restaurant_sales',(
     SELECT coalesce(jsonb_agg(jsonb_build_object(
       'reference',l.reference,'date',l.occurred_at,'amount',l.amount,
       'cost',l.cost,'product',r.dish_name,'quantity',t.quantity,'warehouse',w.name
     ) ORDER BY l.occurred_at DESC,l.id),'[]')
     FROM public.report_accounting_lines(p_start,p_end,p_currency) l
     JOIN public.restaurant_tickets t ON t.invoice_id=l.id
     JOIN public.restaurant_recipes r ON r.id=t.recipe_id
     JOIN public.warehouse_locations w ON w.id=t.warehouse_id
     WHERE l.kind='sale'
   ),
   'orders',(SELECT coalesce(jsonb_agg(to_jsonb(o) ORDER BY date DESC, id),'[]') FROM orders o),
   'lines',(SELECT coalesce(jsonb_agg(to_jsonb(l) ORDER BY date DESC, reference, product),'[]') FROM lines l),
   'history',(SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY month,date DESC),'[]') FROM history h),
   'customers',(SELECT count(*) FROM public.customers c WHERE public.can_access_warehouse(c.warehouse_id)),
   'lifetime',(SELECT coalesce(jsonb_agg(to_jsonb(l)),'[]') FROM lifetime l),
   'expenses',(SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY date DESC),'[]') FROM expenses e),
   'purchases',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY date DESC),'[]') FROM purchases p),
   'receivables',(SELECT coalesce(jsonb_agg(to_jsonb(b) ORDER BY due_date,invoice_id),'[]') FROM receivables b),
   'stock',(SELECT coalesce(jsonb_agg(to_jsonb(s) ORDER BY warehouse,product),'[]') FROM stock s),
   'activity',(SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY date DESC),'[]') FROM activity a),
   'rotation',(SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY warehouse),'[]') FROM rotation r)
 ));
END;
$$;
REVOKE ALL ON FUNCTION public.get_decision_report(timestamptz,timestamptz,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_decision_report(timestamptz,timestamptz,text) TO authenticated;

CREATE FUNCTION public.get_restaurant_invoice_document(p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT jsonb_build_object(
   'id',i.id,'invoice_number',i.invoice_number,'invoice_date',i.invoice_date,
   'amount',i.total_amount,'currency',i.currency,'table',t.table_label,
   'quantity',t.quantity,'dish',r.dish_name,'customer',c.company_name,'email',c.email,
   'company',public.get_document_defaults()
 )
 FROM public.restaurant_tickets t
 JOIN public.invoices i ON i.id=t.invoice_id
 JOIN public.restaurant_recipes r ON r.id=t.recipe_id
 JOIN public.customers c ON c.id=i.customer_id
 WHERE i.id=p_id AND t.status='sold' AND auth.uid() IS NOT NULL
   AND public.can_access_warehouse(t.warehouse_id)
   AND (public.has_rbac_permission('invoices.accounting.read')
        OR public.has_rbac_permission('invoices.manage')
        OR public.has_rbac_permission('restaurant.manage')
        OR (public.has_rbac_permission('restaurant.pos') AND t.created_by=auth.uid()))
$$;
REVOKE ALL ON FUNCTION public.get_restaurant_invoice_document(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_restaurant_invoice_document(uuid) TO authenticated;

CREATE FUNCTION public.capture_finance_operation_detail()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE
 site uuid;
 actor uuid;
 source uuid;
 reference text;
 category text;
 value numeric;
 event_label text;
 summary text;
 details jsonb;
BEGIN
 CASE TG_TABLE_NAME
 WHEN 'supplier_rebate_agreements' THEN
   source:=NEW.supplier_id;
   actor:=NEW.created_by;
   SELECT s.company_name INTO reference FROM public.suppliers s WHERE s.id=source;
   category:='ristourne';
   event_label:='accord';
   summary:='Accord de ristourne enregistré';
   details:=jsonb_build_object('date_eligibilite',NEW.eligible_from);
 WHEN 'forex_cash_requests' THEN
   IF TG_OP='INSERT' THEN
     actor:=NEW.requested_by;
     event_label:='demande';
     summary:='Demande de change';
   ELSIF OLD.rejected_at IS NULL AND NEW.rejected_at IS NOT NULL THEN
     actor:=auth.uid();
     event_label:='rejet';
     summary:='Demande de change rejetée';
   ELSE
     RETURN NEW;
   END IF;
   source:=NEW.id;
   SELECT p.warehouse_id INTO site FROM public.user_profiles p WHERE p.id=NEW.requested_by;
   category:='change';
   value:=NEW.cdf_amount;
   details:=jsonb_build_object('achat_usd',NEW.buy_usd,'montant_usd',NEW.usd_amount,'taux',NEW.rate);
 WHEN 'treasury_fx_results' THEN
   source:=NEW.source_id;
   reference:=source::text;
   actor:=auth.uid();
   SELECT coalesce(c.warehouse_id,b.warehouse_id) INTO site
   FROM public.operational_treasury_postings p
   LEFT JOIN public.cash_registers c ON p.account_kind='cash' AND c.id=p.account_id
   LEFT JOIN public.bank_accounts b ON p.account_kind='bank' AND b.id=p.account_id
   WHERE p.source_type=NEW.source_type AND p.source_id=source;
   category:='change';
   event_label:=NEW.source_type;
   summary:='Résultat de change constaté';
   value:=NEW.result_cdf;
   details:=jsonb_build_object('valeur_reference',NEW.reference_value_cdf,'valeur_reglement',NEW.settlement_value_cdf);
 ELSE
   RETURN NEW;
 END CASE;
 INSERT INTO public.operation_journal(
   operation_date,operation_type,reference_document,amount,currency,direction,warehouse_id,
   warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(now(),category,coalesce(reference,source::text),value,CASE WHEN value IS NOT NULL THEN 'CDF' END,
   'internal',site,(SELECT w.name FROM public.warehouse_locations w WHERE w.id=site),
   actor,(SELECT p.full_name FROM public.user_profiles p WHERE p.id=actor),TG_TABLE_NAME,
   source,event_label,summary,details)
 ON CONFLICT DO NOTHING;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_finance_operation_detail() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_finance_operation_detail AFTER INSERT ON public.supplier_rebate_agreements
FOR EACH ROW EXECUTE FUNCTION public.capture_finance_operation_detail();
CREATE TRIGGER capture_finance_operation_detail AFTER INSERT OR UPDATE OF rejected_at ON public.forex_cash_requests
FOR EACH ROW EXECUTE FUNCTION public.capture_finance_operation_detail();
CREATE TRIGGER capture_finance_operation_detail AFTER INSERT ON public.treasury_fx_results
FOR EACH ROW EXECUTE FUNCTION public.capture_finance_operation_detail();
