CREATE TABLE public.daily_close_write_context(
 transaction_id xid8 NOT NULL,
 actor_id uuid NOT NULL,
 kind text NOT NULL,
 resource_id uuid NOT NULL,
 PRIMARY KEY(transaction_id,actor_id,kind,resource_id)
);
ALTER TABLE public.daily_close_write_context ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.daily_close_write_context FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.require_daily_control_open(p_kind text,p_site uuid,p_cash uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE context_resource uuid:=coalesce(p_cash,p_site);
BEGIN
 IF EXISTS(SELECT FROM public.daily_close_write_context x
    WHERE x.transaction_id=pg_current_xact_id() AND x.actor_id=auth.uid()
      AND x.kind=p_kind AND x.resource_id=context_resource) THEN RETURN; END IF;
 IF NOT EXISTS (
   SELECT FROM public.daily_control_sessions s
   WHERE s.kind=p_kind AND s.warehouse_id=p_site AND s.session_date=public.daily_control_day()
    AND s.status='open' AND (p_kind<>'cash' OR EXISTS(
        SELECT FROM public.daily_control_cash_lines l WHERE l.session_id=s.id AND l.cash_register_id=p_cash))
 ) THEN RAISE EXCEPTION 'Ouverture journalière approuvée requise' USING ERRCODE='55000'; END IF;
END
$$;

CREATE FUNCTION public.guard_daily_control_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE value jsonb; site uuid; register_id uuid;
BEGIN
 value:=CASE WHEN TG_OP='DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
 IF TG_TABLE_NAME='cash_movements' THEN
   IF value->>'related_entity_type'='opening_balance' AND TG_OP='INSERT'
      AND auth.uid() IS NOT NULL
      AND public.daily_control_has_role('admin','comptable','manager')
      AND EXISTS(SELECT FROM public.operational_treasury_postings p
       WHERE p.source_type='opening_balance' AND p.source_id=(value->>'related_entity_id')::uuid
         AND p.account_kind='cash' AND p.account_id=(value->>'cash_register_id')::uuid)
   THEN RETURN NEW; END IF;
   register_id:=(value->>'cash_register_id')::uuid;
   SELECT c.warehouse_id INTO site FROM public.cash_registers c WHERE c.id=register_id;
   PERFORM public.require_daily_control_open('cash',site,register_id);
 ELSIF TG_TABLE_NAME='cash_registers' THEN
   IF NEW.current_balance IS NOT DISTINCT FROM OLD.current_balance THEN RETURN NEW; END IF;
   -- The initial treasury funding RPC records its posting before updating the new account.
   IF OLD.current_balance=0 AND NEW.current_balance=OLD.opening_balance
      AND public.daily_control_has_role('admin','comptable','manager')
      AND EXISTS(SELECT FROM public.operational_treasury_postings p
        WHERE p.account_kind='cash' AND p.account_id=OLD.id AND p.source_type='opening_balance'
          AND p.signed_amount=NEW.current_balance)
      AND NOT EXISTS(SELECT FROM public.cash_movements m
        WHERE m.cash_register_id=OLD.id AND m.related_entity_type='opening_balance') THEN RETURN NEW; END IF;
   PERFORM public.require_daily_control_open('cash',OLD.warehouse_id,OLD.id);
 ELSE
   site:=(value->>'warehouse_id')::uuid;
   IF TG_TABLE_NAME='inventory_stock' AND (
     (TG_OP='INSERT' AND NEW.quantity=0) OR
     (TG_OP='UPDATE' AND NEW.quantity IS NOT DISTINCT FROM OLD.quantity
                    AND NEW.warehouse_id IS NOT DISTINCT FROM OLD.warehouse_id)
   ) THEN RETURN NEW; END IF;
   PERFORM FROM public.warehouse_locations w WHERE w.id=site FOR UPDATE;
   PERFORM public.require_daily_control_open('stock',site);
   IF TG_OP='UPDATE' AND OLD.warehouse_id IS DISTINCT FROM NEW.warehouse_id THEN
     PERFORM public.require_daily_control_open('stock',OLD.warehouse_id);
   END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END
$$;

CREATE TRIGGER z_require_daily_cash_account BEFORE UPDATE OF current_balance ON public.cash_registers
 FOR EACH ROW EXECUTE FUNCTION public.guard_daily_control_write();
CREATE TRIGGER z_require_daily_cash_movement BEFORE INSERT OR UPDATE OR DELETE ON public.cash_movements
 FOR EACH ROW EXECUTE FUNCTION public.guard_daily_control_write();
CREATE TRIGGER z_require_daily_stock_movement BEFORE INSERT OR UPDATE OR DELETE ON public.stock_movements
 FOR EACH ROW EXECUTE FUNCTION public.guard_daily_control_write();
CREATE TRIGGER z_require_daily_stock_balance BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_stock
 FOR EACH ROW EXECUTE FUNCTION public.guard_daily_control_write();

CREATE FUNCTION public.submit_daily_control_closing(p_id uuid,p_counts jsonb,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; n integer;
BEGIN
 SELECT * INTO s FROM public.daily_control_sessions WHERE id=p_id;
 IF s.id IS NULL OR s.initiated_by<>auth.uid() OR NOT public.can_access_warehouse(s.warehouse_id)
    OR NOT (CASE s.kind WHEN 'cash' THEN public.daily_control_has_role('cashier')
                        ELSE public.daily_control_has_role('warehouse_staff') END)
 THEN RAISE EXCEPTION 'Clôture hors périmètre' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_counts) IS DISTINCT FROM 'object' THEN
   RAISE EXCEPTION 'Comptage invalide' USING ERRCODE='22023';
 END IF;
 IF s.kind='cash' THEN
   PERFORM FROM public.cash_registers c JOIN public.daily_control_cash_lines l ON l.cash_register_id=c.id
    WHERE l.session_id=p_id ORDER BY c.id FOR UPDATE OF c;
 ELSE
   PERFORM FROM public.warehouse_locations w WHERE w.id=s.warehouse_id FOR UPDATE;
 END IF;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.status='pending_closing_approval' AND s.variance_reason IS NOT DISTINCT FROM p_reason
    AND p_counts=(CASE s.kind WHEN 'cash' THEN
     (SELECT coalesce(jsonb_object_agg(l.cash_register_id,l.closing_notes),'{}') FROM public.daily_control_cash_lines l WHERE l.session_id=p_id)
     ELSE (SELECT coalesce(jsonb_object_agg(l.product_id,l.closing_quantity),'{}') FROM public.daily_control_stock_lines l WHERE l.session_id=p_id) END)
 THEN RETURN; END IF;
 IF s.status<>'open' THEN RAISE EXCEPTION 'Session non ouverte' USING ERRCODE='55000'; END IF;
 IF s.kind='cash' THEN
   UPDATE public.daily_control_cash_lines l SET theoretical_amount=c.current_balance-public.daily_cash_reserved(c.id),
     funds_in_transit=public.daily_cash_reserved(c.id),
     closing_amount=public.daily_control_counted_cash(x.value),closing_notes=x.value
   FROM jsonb_each(p_counts) x JOIN public.cash_registers c ON c.id=x.key::uuid
   WHERE l.session_id=p_id AND l.cash_register_id=c.id;
   GET DIAGNOSTICS n=ROW_COUNT;
   IF n<>(SELECT count(*) FROM public.daily_control_cash_lines WHERE session_id=p_id)
     OR n<>(SELECT count(*) FROM jsonb_each(p_counts)) THEN
     RAISE EXCEPTION 'Comptage de toutes les caisses requis' USING ERRCODE='22023';
   END IF;
 ELSE
   INSERT INTO public.daily_control_stock_lines(session_id,product_id,opening_theoretical,opening_quantity,
     closing_theoretical,closing_quantity,closing_unit_cost_cdf)
   SELECT p_id,st.product_id,0,0,st.quantity,x.value::text::integer,
     CASE WHEN v.quantity=st.quantity AND v.quantity>0 THEN v.value_cdf/v.quantity END
   FROM jsonb_each(p_counts) x JOIN public.inventory_stock st ON st.product_id=x.key::uuid
   LEFT JOIN public.inventory_valuations v ON v.stock_id=st.id
   WHERE st.warehouse_id=s.warehouse_id
   ON CONFLICT(session_id,product_id) DO UPDATE SET closing_theoretical=excluded.closing_theoretical,
     closing_quantity=excluded.closing_quantity,closing_unit_cost_cdf=excluded.closing_unit_cost_cdf;
   GET DIAGNOSTICS n=ROW_COUNT;
   IF n<>(SELECT count(*) FROM jsonb_each(p_counts)) OR EXISTS(
      SELECT FROM public.inventory_stock st WHERE st.warehouse_id=s.warehouse_id AND st.quantity<>0
        AND NOT (p_counts ? st.product_id::text))
     OR EXISTS(SELECT FROM public.daily_control_stock_lines l WHERE l.session_id=p_id AND l.closing_quantity IS NULL)
   THEN RAISE EXCEPTION 'Comptage complet du stock requis' USING ERRCODE='22023'; END IF;
 END IF;
 IF p_reason IS NULL AND (EXISTS(SELECT FROM public.daily_control_cash_lines l WHERE l.session_id=p_id AND l.variance<>0)
                         OR EXISTS(SELECT FROM public.daily_control_stock_lines l WHERE l.session_id=p_id AND l.variance<>0))
 THEN RAISE EXCEPTION 'Motif obligatoire en cas d’écart' USING ERRCODE='22023'; END IF;
 IF s.kind='stock' AND EXISTS(SELECT FROM public.daily_control_stock_lines l WHERE l.session_id=p_id
    AND l.variance<0 AND l.closing_unit_cost_cdf IS NULL)
 THEN RAISE EXCEPTION 'Le coût des unités manquantes doit être rapproché' USING ERRCODE='22023'; END IF;
 UPDATE public.daily_control_sessions SET status='pending_closing_approval',variance_reason=p_reason,
    closing_requested_at=now(),rejection_reason=NULL WHERE id=p_id;
END
$$;

CREATE FUNCTION public.review_daily_control_closing(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; l record; adjustment_id uuid; loss numeric;
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
   RAISE EXCEPTION 'Approbation réservée au Comptable' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.status='closed' AND p_approve THEN RETURN; END IF;
 IF p_approve IS NULL OR s.status<>'pending_closing_approval' THEN
   RAISE EXCEPTION 'Clôture non soumise' USING ERRCODE='55000';
 END IF;
 IF NOT p_approve THEN
   IF NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Motif obligatoire' USING ERRCODE='22023'; END IF;
   UPDATE public.daily_control_sessions SET status='open',closing_approved_by=auth.uid(),rejection_reason=btrim(p_reason)
    WHERE id=p_id;
   RETURN;
 END IF;
 IF s.kind='cash' THEN
   FOR l IN SELECT * FROM public.daily_control_cash_lines WHERE session_id=p_id AND variance<>0 ORDER BY cash_register_id LOOP
     adjustment_id:=gen_random_uuid();
     INSERT INTO public.daily_close_write_context VALUES(pg_current_xact_id(),auth.uid(),'cash',l.cash_register_id);
     PERFORM public.post_operational_treasury('daily_cash_variance',adjustment_id,adjustment_id,
       'cash',l.cash_register_id,l.currency,l.variance);
     DELETE FROM public.daily_close_write_context WHERE transaction_id=pg_current_xact_id()
      AND actor_id=auth.uid() AND kind='cash' AND resource_id=l.cash_register_id;
     PERFORM public.journal_daily_control_variance(s,l.variance,l.currency,adjustment_id);
   END LOOP;
 ELSE
   INSERT INTO public.daily_close_write_context VALUES(pg_current_xact_id(),auth.uid(),'stock',s.warehouse_id);
   FOR l IN SELECT * FROM public.daily_control_stock_lines WHERE session_id=p_id AND variance<>0 ORDER BY product_id LOOP
     adjustment_id:=gen_random_uuid();
     INSERT INTO public.stock_movements(id,product_id,warehouse_id,movement_type,quantity,reference_type,reference_id,created_by,notes)
     VALUES(adjustment_id,l.product_id,s.warehouse_id,'adjustment',l.variance,'daily_stock_variance',p_id,auth.uid(),s.variance_reason);
     loss:=CASE WHEN l.closing_unit_cost_cdf IS NOT NULL THEN round(l.variance*l.closing_unit_cost_cdf,2) END;
     PERFORM public.journal_daily_control_variance(s,loss,'CDF',adjustment_id,l.variance);
   END LOOP;
   DELETE FROM public.daily_close_write_context WHERE transaction_id=pg_current_xact_id()
    AND actor_id=auth.uid() AND kind='stock' AND resource_id=s.warehouse_id;
 END IF;
 UPDATE public.daily_control_sessions SET status='closed',closing_approved_by=auth.uid(),closed_at=now() WHERE id=p_id;
END
$$;

CREATE FUNCTION public.journal_daily_control_variance(
 s public.daily_control_sessions,p_value numeric,p_currency text,p_source uuid,p_quantity integer DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE deficit boolean:=coalesce(p_quantity,p_value)<0;
BEGIN
 IF deficit AND p_value<0 THEN
   INSERT INTO public.expenses(id,category,description,amount,currency,status,requested_by,created_by,
    warehouse_id,expense_date,executed_at,approved_by,urgency)
   VALUES(p_source,CASE WHEN s.status='pending_opening_approval' THEN 'Perte d’ouverture' ELSE 'Perte de clôture' END,s.variance_reason,abs(p_value),p_currency,'executed',s.initiated_by,
    auth.uid(),s.warehouse_id,s.session_date,now(),auth.uid(),'normal');
 END IF;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
   direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(now(),CASE WHEN deficit THEN 'perte_' ELSE 'ajustement_' END||CASE s.kind WHEN 'cash' THEN 'caisse' ELSE 'stock' END,
   s.id::text,abs(p_value),CASE WHEN p_value IS NOT NULL THEN p_currency END,
   CASE WHEN deficit THEN 'out' ELSE 'in' END,s.warehouse_id,
   (SELECT w.name FROM public.warehouse_locations w WHERE w.id=s.warehouse_id),
   s.initiated_by,(SELECT p.full_name FROM public.user_profiles p WHERE p.id=s.initiated_by),
   'daily_control_sessions',p_source,'variance',CASE WHEN s.status='pending_opening_approval' THEN 'Écart d’ouverture' ELSE 'Écart de clôture' END,
   jsonb_strip_nulls(jsonb_build_object('responsable',s.initiated_by,'approbateur',auth.uid(),
      'motif',s.variance_reason,'delta_quantite',p_quantity)));
END
$$;

CREATE FUNCTION public.journal_daily_control_transition()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE category text; event_key text;
BEGIN
 IF TG_OP='UPDATE' AND NEW.status=OLD.status THEN RETURN NEW; END IF;
 category:=CASE WHEN NEW.closing_requested_at IS NOT NULL THEN 'fermeture_' ELSE 'ouverture_' END
  ||CASE NEW.kind WHEN 'cash' THEN 'caisse' ELSE 'stock' END;
 event_key:=NEW.status||':'||gen_random_uuid()::text;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,
   direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(now(),category,NEW.id::text,'internal',NEW.warehouse_id,
   (SELECT w.name FROM public.warehouse_locations w WHERE w.id=NEW.warehouse_id),
   NEW.initiated_by,(SELECT p.full_name FROM public.user_profiles p WHERE p.id=NEW.initiated_by),
   'daily_control_sessions',NEW.id,event_key,'Session journalière · '||NEW.status,
   jsonb_strip_nulls(jsonb_build_object('action_par',auth.uid(),'responsable',NEW.initiated_by,'statut',NEW.status,
      'motif',NEW.rejection_reason)));
 RETURN NEW;
END
$$;
CREATE TRIGGER journal_daily_control_transition AFTER INSERT OR UPDATE OF status ON public.daily_control_sessions
FOR EACH ROW EXECUTE FUNCTION public.journal_daily_control_transition();

REVOKE ALL ON FUNCTION public.require_daily_control_open(text,uuid,uuid),public.guard_daily_control_write(),
 public.submit_daily_control_closing(uuid,jsonb,text),public.review_daily_control_closing(uuid,boolean,text),
 public.journal_daily_control_variance(public.daily_control_sessions,numeric,text,uuid,integer),
 public.journal_daily_control_transition() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.submit_daily_control_closing(uuid,jsonb,text),
 public.review_daily_control_closing(uuid,boolean,text) TO authenticated;
