CREATE OR REPLACE FUNCTION public.record_business_operation(p_source text,r jsonb,prior jsonb DEFAULT NULL)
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
   category:='restaurant';
   site:=coalesce((SELECT w.kitchen_site_warehouse_id FROM public.warehouse_locations w WHERE w.id=site),site);
   SELECT i.invoice_number INTO ref FROM public.invoices i WHERE i.id=(r->>'invoice_id')::uuid;
   SELECT rr.price*(r->>'quantity')::integer,rr.currency INTO money,unit
     FROM public.restaurant_recipes rr WHERE rr.id=(r->>'recipe_id')::uuid;
   impact:=CASE state
     WHEN 'ordered' THEN 'Ticket créé' WHEN 'preparing' THEN 'Préparation · intrants consommés'
     WHEN 'prepared' THEN 'Prêt' WHEN 'served' THEN 'Servi · à encaisser' WHEN 'sold' THEN 'Encaissé · facture liée'
     WHEN 'cancelled' THEN 'Annulé' WHEN 'lost' THEN 'Perte · intrants consommés' ELSE 'Ticket cuisine' END;
   details:=jsonb_strip_nulls(jsonb_build_object('plats',(r->>'quantity')::integer,'facture',ref,'motif',r->>'loss_reason'));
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
   category:=CASE WHEN movement='opening_balance' THEN 'ouverture_caisse'
      WHEN movement IN ('cash_transfer','treasury_transfer') THEN 'transfert_caisse'
      WHEN movement='restaurant_sale' THEN 'encaissement_restaurant'
      WHEN movement='supplier_rebate' THEN 'ristourne' WHEN movement IN ('forex_cdf','forex_usd') THEN 'change'
      WHEN movement='expense' AND EXISTS(SELECT FROM public.personnel_payments p WHERE p.expense_id=linked) THEN 'rh'
      WHEN way='in' THEN 'encaissement' ELSE 'decaissement' END;
   impact:=CASE way WHEN 'in' THEN 'Crédit de trésorerie' ELSE 'Débit de trésorerie' END;
   IF p_source='cash_movements' THEN
     SELECT c.warehouse_id,c.name INTO site,movement FROM public.cash_registers c WHERE c.id=(r->>'cash_register_id')::uuid;
   ELSE
     SELECT b.warehouse_id,b.account_name INTO site,movement FROM public.bank_accounts b WHERE b.id=(r->>'bank_account_id')::uuid;
   END IF;
   details:=jsonb_build_object('compte',movement);
   IF category='encaissement_restaurant' THEN
     SELECT i.invoice_number INTO movement FROM public.restaurant_tickets t JOIN public.invoices i ON i.id=t.invoice_id WHERE t.id=linked;
     ref:=coalesce(movement,ref);
     details:=details||jsonb_build_object('ticket',linked);
   END IF;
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

CREATE FUNCTION public.capture_cash_register_lifecycle()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE action text;
BEGIN
 IF TG_OP='INSERT' THEN action:='ouverture_caisse';
 ELSIF OLD.is_active IS DISTINCT FROM NEW.is_active THEN
   action:=CASE WHEN NEW.is_active THEN 'ouverture_caisse' ELSE 'fermeture_caisse' END;
 ELSE RETURN NEW;
 END IF;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
   direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(now(),action,NEW.name,NEW.current_balance,NEW.currency,'internal',NEW.warehouse_id,
   (SELECT w.name FROM public.warehouse_locations w WHERE w.id=NEW.warehouse_id),auth.uid(),
   (SELECT u.full_name FROM public.user_profiles u WHERE u.id=auth.uid()),'cash_registers',NEW.id,gen_random_uuid()::text,
   CASE action WHEN 'ouverture_caisse' THEN 'Caisse ouverte' ELSE 'Caisse fermée' END,
   jsonb_build_object('compte',NEW.name))
 ON CONFLICT DO NOTHING;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_cash_register_lifecycle() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_cash_register_lifecycle AFTER INSERT OR UPDATE OF is_active ON public.cash_registers
FOR EACH ROW EXECUTE FUNCTION public.capture_cash_register_lifecycle();

CREATE FUNCTION public.capture_unmatched_treasury_posting()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE site uuid; label text; action text;
BEGIN
 IF NEW.account_kind='cash' THEN
   IF EXISTS(SELECT FROM public.cash_movements m WHERE m.cash_register_id=NEW.account_id
     AND m.related_entity_id=NEW.source_id AND m.related_entity_type=NEW.source_type) THEN RETURN NEW; END IF;
   SELECT c.warehouse_id,c.name INTO site,label FROM public.cash_registers c WHERE c.id=NEW.account_id;
 ELSE
   IF EXISTS(SELECT FROM public.bank_transactions b WHERE b.bank_account_id=NEW.account_id
     AND b.reference=NEW.source_id::text AND b.description=NEW.source_type) THEN RETURN NEW; END IF;
   SELECT b.warehouse_id,b.account_name INTO site,label FROM public.bank_accounts b WHERE b.id=NEW.account_id;
 END IF;
 action:=CASE NEW.source_type
  WHEN 'restaurant_sale' THEN 'encaissement_restaurant' WHEN 'supplier_rebate' THEN 'ristourne'
  WHEN 'forex_cdf' THEN 'change' WHEN 'forex_usd' THEN 'change'
  WHEN 'opening_balance' THEN 'ouverture_caisse'
  ELSE CASE WHEN NEW.signed_amount>0 THEN 'encaissement' ELSE 'decaissement' END END;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
   direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(now(),action,NEW.operation_id::text,abs(NEW.signed_amount),NEW.currency,
   CASE WHEN NEW.signed_amount>0 THEN 'in' ELSE 'out' END,site,
   (SELECT w.name FROM public.warehouse_locations w WHERE w.id=site),auth.uid(),
   (SELECT u.full_name FROM public.user_profiles u WHERE u.id=auth.uid()),'operational_treasury_postings',
   NEW.source_id,NEW.source_type,'Écriture de trésorerie',jsonb_build_object('compte',label,'nature',NEW.source_type))
 ON CONFLICT DO NOTHING;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_unmatched_treasury_posting() FROM PUBLIC,anon,authenticated;
CREATE CONSTRAINT TRIGGER capture_unmatched_treasury_posting AFTER INSERT ON public.operational_treasury_postings
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.capture_unmatched_treasury_posting();
