CREATE TABLE public.operation_journal (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_date timestamptz NOT NULL,
  operation_type text NOT NULL,
  reference_document text NOT NULL,
  amount numeric,
  currency text,
  direction text NOT NULL CHECK (direction IN ('in','out','internal')),
  warehouse_id uuid,
  warehouse_name text,
  actor_user_id uuid,
  actor_name text,
  customer_id uuid,
  source_table text NOT NULL,
  source_id uuid NOT NULL,
  event text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  impact_summary text NOT NULL,
  metadata jsonb NOT NULL DEFAULT '{}',
  UNIQUE(source_table,source_id,event)
);
CREATE INDEX operation_journal_date ON public.operation_journal(operation_date DESC,id DESC);
CREATE INDEX operation_journal_site ON public.operation_journal(warehouse_id,operation_date DESC);
CREATE INDEX operation_journal_actor ON public.operation_journal(actor_user_id,operation_date DESC);
CREATE INDEX operation_journal_customer ON public.operation_journal(customer_id,operation_date DESC);
ALTER TABLE public.operation_journal ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.operation_journal FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.operation_journal TO authenticated;

CREATE FUNCTION public.operation_journal_visible(p_site uuid,p_actor uuid,p_customer uuid,p_type text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT auth.uid() IS NOT NULL AND EXISTS (
  SELECT FROM public.user_profiles u WHERE u.id=auth.uid() AND u.is_active
       AND NOT coalesce(u.must_change_password,false)
 ) AND (
   EXISTS(SELECT FROM public.user_roles r WHERE r.user_id=auth.uid()
     AND r.role_code IN ('admin','manager','comptable'))
   OR (p_site IS NOT NULL AND public.can_access_warehouse(p_site) AND (
     p_actor=auth.uid() OR EXISTS(SELECT FROM public.user_roles r
       WHERE r.user_id=auth.uid() AND r.role_code='site_manager')))
   OR (p_type IN ('vente','facture','livraison','encaissement') AND
       public.has_rbac_permission('customer.portal') AND EXISTS(
         SELECT FROM public.customers c WHERE c.id=p_customer AND c.user_id=auth.uid() AND c.is_active))
 )
$$;
REVOKE ALL ON FUNCTION public.operation_journal_visible(uuid,uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.operation_journal_visible(uuid,uuid,uuid,text) TO authenticated;
CREATE POLICY operation_journal_scope ON public.operation_journal FOR SELECT TO authenticated
USING (public.operation_journal_visible(warehouse_id,actor_user_id,customer_id,operation_type));

CREATE FUNCTION public.get_operation_journal(
 p_start timestamptz DEFAULT NULL,p_end timestamptz DEFAULT NULL,p_type text DEFAULT NULL,
 p_site uuid DEFAULT NULL,p_actor uuid DEFAULT NULL,p_currency text DEFAULT NULL,
 p_before timestamptz DEFAULT NULL,p_before_id uuid DEFAULT NULL
) RETURNS SETOF public.operation_journal
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $$
 SELECT j.* FROM public.operation_journal j
 WHERE (p_start IS NULL OR j.operation_date>=p_start)
   AND (p_end IS NULL OR j.operation_date<p_end)
   AND (p_type IS NULL OR j.operation_type=p_type)
   AND (p_site IS NULL OR j.warehouse_id=p_site)
   AND (p_actor IS NULL OR j.actor_user_id=p_actor)
   AND (p_currency IS NULL OR j.currency=p_currency)
   AND (p_before IS NULL OR (j.operation_date,j.id)<(p_before,p_before_id))
 ORDER BY j.operation_date DESC,j.id DESC LIMIT 50
$$;
REVOKE ALL ON FUNCTION public.get_operation_journal(timestamptz,timestamptz,text,uuid,uuid,text,timestamptz,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_operation_journal(timestamptz,timestamptz,text,uuid,uuid,text,timestamptz,uuid) TO authenticated;

CREATE FUNCTION public.record_business_operation(p_source text,r jsonb,prior jsonb DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE
 source_id uuid := coalesce((r->>'id')::uuid,(r->>'expense_id')::uuid);
 site uuid := (r->>'warehouse_id')::uuid;
 actor uuid := coalesce(auth.uid(),(r->>'created_by')::uuid,(r->>'recorded_by')::uuid);
 customer uuid := (r->>'customer_id')::uuid;
 stamp timestamptz := coalesce((r->>'created_at')::timestamptz,(r->>'recorded_at')::timestamptz,now());
 category text;
 ref text;
 state text;
 movement text;
 money numeric;
 unit text := r->>'currency';
 way text := 'internal';
 impact text;
 details jsonb := '{}';
 linked uuid;
BEGIN
 CASE p_source
 WHEN 'sales_orders' THEN
   category:='vente'; ref:=r->>'order_number'; state:=r->>'order_status';
   money:=(r->>'total_amount')::numeric;
   IF prior IS NOT NULL AND state IS NOT DISTINCT FROM prior->>'order_status' THEN RETURN; END IF;
   IF prior IS NULL THEN actor:=coalesce(actor,(r->>'sales_rep_id')::uuid); END IF;
   impact:='Commande · '||state;
 WHEN 'purchases' THEN
   category:='achat'; ref:=r->>'purchase_number'; state:=r->>'status';
   money:=(r->>'total_amount')::numeric;
   IF prior IS NOT NULL AND state IS NOT DISTINCT FROM prior->>'status' THEN RETURN; END IF;
   impact:='Achat · '||state;
 WHEN 'invoices' THEN
   category:='facture'; ref:=r->>'invoice_number';
   money:=(r->>'total_amount')::numeric;
   SELECT coalesce(o.warehouse_id,c.warehouse_id) INTO site FROM public.customers c
     LEFT JOIN public.sales_orders o ON o.id=(r->>'order_id')::uuid WHERE c.id=customer;
   impact:='Facture émise';
 WHEN 'deliveries' THEN
   state:=r->>'status';
   IF prior IS NOT NULL AND state IS NOT DISTINCT FROM prior->>'status' THEN RETURN; END IF;
   category:='livraison'; impact:='Livraison · '||state;
   SELECT coalesce(site,o.warehouse_id),o.customer_id,o.order_number
    INTO site,customer,ref FROM public.sales_orders o WHERE o.id=(r->>'order_id')::uuid;
 WHEN 'expenses' THEN
   state:=r->>'status';
   IF state IN ('paid','executed') THEN RETURN; END IF;
   IF prior IS NOT NULL AND state IS NOT DISTINCT FROM prior->>'status' THEN RETURN; END IF;
   category:=CASE WHEN r->>'category'='Personnel' THEN 'rh' ELSE 'decaissement' END;
   impact:='Demande de dépense · '||state;
   money:=(r->>'amount')::numeric;
 WHEN 'accounting_entries' THEN
   IF r->>'related_entity_id' IS NOT NULL THEN RETURN; END IF;
   category:='comptabilite'; impact:='Écriture comptable manuelle';
   money:=abs(coalesce((r->>'debit')::numeric,0)-coalesce((r->>'credit')::numeric,0));
   details:=jsonb_build_object('debit',r->>'debit','credit',r->>'credit');
 WHEN 'personnel_payments' THEN
   category:='rh'; impact:='Demande de paiement du personnel';
   SELECT e.warehouse_id,e.amount,e.currency INTO site,money,unit FROM public.expenses e WHERE e.id=source_id;
   IF site IS NULL THEN SELECT e.warehouse_id INTO site FROM public.personnel_employees e WHERE e.id=(r->>'employee_id')::uuid; END IF;
 WHEN 'restaurant_tickets' THEN
   state:=r->>'status';
   IF prior IS NOT NULL AND state IS NOT DISTINCT FROM prior->>'status' THEN RETURN; END IF;
   category:='restaurant'; impact:='Ticket cuisine · '||state;
   details:=jsonb_build_object('plats',(r->>'quantity')::integer);
 WHEN 'stock_movements' THEN
   movement:=r->>'reference_type';
   category:=CASE WHEN movement LIKE '%transfer%' THEN 'transfert'
      WHEN r->>'movement_type'='adjustment' THEN 'ajustement' ELSE 'stock' END;
   way:=CASE WHEN category='transfert' THEN 'internal' WHEN r->>'movement_type'='out' THEN 'out'
     WHEN r->>'movement_type'='adjustment' AND (r->>'quantity')::numeric<0 THEN 'out' ELSE 'in' END;
   impact:='Stock · '||(r->>'movement_type');
   ref:=r->>'reference_id';
   IF movement='purchase_receipt' THEN
     SELECT p.purchase_number INTO ref FROM public.purchase_receipts pr
      JOIN public.purchase_items pi ON pi.id=pr.purchase_item_id JOIN public.purchases p ON p.id=pi.purchase_id
      WHERE pr.id=(r->>'reference_id')::uuid;
   END IF;
   details:=jsonb_build_object('quantite',(r->>'quantity')::numeric,'produit',(r->>'product_id'));
 WHEN 'cash_movements','bank_transactions' THEN
   movement:=CASE WHEN p_source='cash_movements' THEN coalesce(r->>'related_entity_type',r->>'reason') ELSE r->>'description' END;
   ref:=CASE WHEN p_source='cash_movements' THEN r->>'related_entity_id' ELSE r->>'reference' END;
   IF ref ~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' THEN linked:=ref::uuid; END IF;
   money:=(r->>'amount')::numeric;
   way:=CASE WHEN coalesce(r->>'movement_type',r->>'transaction_type') IN ('in','credit') THEN 'in' ELSE 'out' END;
   category:=CASE WHEN movement='supplier_rebate' THEN 'ristourne' WHEN movement IN ('forex_cdf','forex_usd') THEN 'change'
      WHEN movement='expense' AND EXISTS(SELECT FROM public.personnel_payments p WHERE p.expense_id=linked) THEN 'rh'
      WHEN way='in' THEN 'encaissement' ELSE 'decaissement' END;
   impact:=CASE way WHEN 'in' THEN 'Crédit de trésorerie' ELSE 'Débit de trésorerie' END;
   IF p_source='cash_movements' THEN
     SELECT c.warehouse_id,c.name INTO site,movement FROM public.cash_registers c WHERE c.id=(r->>'cash_register_id')::uuid;
   ELSE
     SELECT b.warehouse_id,b.account_name INTO site,movement FROM public.bank_accounts b WHERE b.id=(r->>'bank_account_id')::uuid;
   END IF;
   details:=jsonb_build_object('compte',movement);
   IF category='encaissement' AND linked IS NOT NULL THEN
     SELECT i.customer_id,i.invoice_number INTO customer,movement
      FROM public.payments p JOIN public.invoices i ON i.id=p.invoice_id WHERE p.id=linked;
     ref:=coalesce(movement,ref);
   END IF;
   IF category='ristourne' THEN
     SELECT jsonb_strip_nulls(details||jsonb_build_object('fournisseur',s.company_name,'mois_accord',rr.period_start))
        INTO details FROM public.supplier_rebate_receipts rr JOIN public.suppliers s ON s.id=rr.supplier_id WHERE rr.id=linked;
   END IF;
 ELSE
   RETURN;
 END CASE;

 IF prior IS NOT NULL THEN stamp:=now(); END IF;
 INSERT INTO public.operation_journal(
   operation_date,operation_type,reference_document,amount,currency,direction,
   warehouse_id,warehouse_name,actor_user_id,actor_name,customer_id,source_table,source_id,event,impact_summary,metadata)
 VALUES(stamp,category,coalesce(nullif(ref,''),source_id::text),money,unit,way,site,
   (SELECT w.name FROM public.warehouse_locations w WHERE w.id=site),actor,
   (SELECT u.full_name FROM public.user_profiles u WHERE u.id=actor),customer,p_source,source_id,
   coalesce(state,'recorded'),impact,coalesce(details,'{}'))
 ON CONFLICT DO NOTHING;
END
$$;

CREATE FUNCTION public.capture_business_operation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 PERFORM public.record_business_operation(TG_TABLE_NAME,to_jsonb(NEW),
   CASE WHEN TG_OP='UPDATE' THEN to_jsonb(OLD) END);
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.record_business_operation(text,jsonb,jsonb), public.capture_business_operation()
FROM PUBLIC,anon,authenticated;

DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['sales_orders','purchases','invoices','deliveries','personnel_payments','expenses','restaurant_tickets','stock_movements','cash_movements','bank_transactions','accounting_entries']
 LOOP
   EXECUTE format('CREATE TRIGGER capture_business_operation AFTER %s ON public.%I FOR EACH ROW EXECUTE FUNCTION public.capture_business_operation()',
      CASE WHEN t IN ('sales_orders','purchases','deliveries','restaurant_tickets','expenses') THEN 'INSERT OR UPDATE' ELSE 'INSERT' END,t);
   EXECUTE format('SELECT public.record_business_operation(%L,to_jsonb(row)) FROM public.%I row',t,t);
 END LOOP;
END
$$;

CREATE FUNCTION public.get_operation_journal_filter_options()
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $$
 SELECT jsonb_build_object(
  'sites',coalesce((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.name,s.id)
    FROM (SELECT warehouse_id AS id,max(warehouse_name) AS name FROM public.operation_journal
          WHERE warehouse_id IS NOT NULL GROUP BY warehouse_id) s),'[]'),
  'actors',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.name,a.id)
    FROM (SELECT actor_user_id AS id,max(actor_name) AS name FROM public.operation_journal
          WHERE actor_user_id IS NOT NULL AND actor_name IS NOT NULL GROUP BY actor_user_id) a),'[]'))
$$;
REVOKE ALL ON FUNCTION public.get_operation_journal_filter_options() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_operation_journal_filter_options() TO authenticated;

CREATE FUNCTION public.list_personnel_expense_beneficiaries(p_expense_ids uuid[])
RETURNS TABLE(expense_id uuid,full_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT p.expense_id,e.full_name
 FROM public.personnel_payments p JOIN public.personnel_employees e ON e.id=p.employee_id
 WHERE auth.uid() IS NOT NULL AND cardinality(p_expense_ids)<=250
   AND p.expense_id=ANY(p_expense_ids) AND
   (public.has_rbac_permission('personnel.manage') OR public.can_cashier_pay_expense(p.expense_id))
$$;
REVOKE ALL ON FUNCTION public.list_personnel_expense_beneficiaries(uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_personnel_expense_beneficiaries(uuid[]) TO authenticated;
