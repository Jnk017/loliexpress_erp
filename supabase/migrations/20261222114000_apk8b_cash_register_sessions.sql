BEGIN;

-- Existing sessions keep their original IDs, cash lines and historical Z reports.
-- A NULL register identifies stock sessions or historical grouped cash sessions.
ALTER TABLE public.daily_control_sessions
 ADD COLUMN cash_register_id uuid REFERENCES public.cash_registers(id),
 ADD COLUMN opening_responsible_id uuid REFERENCES public.user_profiles(id),
 ADD COLUMN opening_variance_comment text,
 ADD COLUMN variance_responsible_id uuid REFERENCES public.user_profiles(id),
 ADD COLUMN variance_comment text,
 ADD CONSTRAINT daily_control_register_kind CHECK (cash_register_id IS NULL OR kind='cash');

DROP INDEX public.daily_control_one_session_per_day;
DROP INDEX public.daily_control_one_unfinished_session;
CREATE UNIQUE INDEX daily_control_one_session_per_day
 ON public.daily_control_sessions(kind,warehouse_id,session_date)
 WHERE status<>'rejected' AND cash_register_id IS NULL;
CREATE UNIQUE INDEX daily_control_one_unfinished_session
 ON public.daily_control_sessions(kind,warehouse_id)
 WHERE status NOT IN ('closed','rejected') AND cash_register_id IS NULL;
CREATE UNIQUE INDEX daily_control_register_per_day
 ON public.daily_control_sessions(cash_register_id,session_date)
 WHERE cash_register_id IS NOT NULL AND status<>'rejected';
CREATE UNIQUE INDEX daily_control_register_unfinished
 ON public.daily_control_sessions(cash_register_id)
 WHERE cash_register_id IS NOT NULL AND status NOT IN ('closed','rejected');

CREATE FUNCTION public.daily_cash_variance_responsible(p_site uuid,p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT EXISTS (SELECT FROM public.user_profiles p JOIN public.user_warehouses w ON w.user_id=p.id
  WHERE p.id=p_user AND p.is_active AND w.warehouse_id=p_site);
$$;
REVOKE ALL ON FUNCTION public.daily_cash_variance_responsible(uuid,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.list_cash_variance_responsibles(p_site uuid)
RETURNS TABLE(id uuid,full_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT p.id,p.full_name::text
 FROM public.user_profiles p JOIN public.user_warehouses w ON w.user_id=p.id
 WHERE w.warehouse_id=p_site AND p.is_active
 AND (public.daily_control_has_role('comptable') OR
      (public.daily_control_has_role('cashier') AND EXISTS (
       SELECT FROM public.user_warehouses a WHERE a.user_id=auth.uid() AND a.warehouse_id=p_site)))
 ORDER BY p.full_name,p.id;
$$;
REVOKE ALL ON FUNCTION public.list_cash_variance_responsibles(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_cash_variance_responsibles(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.submit_daily_control_opening(p_id uuid,p_kind text,p_site uuid,p_counts jsonb,p_reason text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE existing public.daily_control_sessions; n integer; register_id uuid;
BEGIN
 IF p_kind NOT IN ('cash','stock') OR p_kind IS NULL
    OR NOT public.can_access_warehouse(p_site)
    OR NOT (CASE p_kind WHEN 'cash' THEN public.daily_control_has_role('cashier')
                                  ELSE public.daily_control_has_role('warehouse_staff') END)
 THEN RAISE EXCEPTION 'Ouverture hors périmètre' USING ERRCODE='42501'; END IF;
 IF p_id IS NULL OR jsonb_typeof(p_counts) IS DISTINCT FROM 'object' THEN
   RAISE EXCEPTION 'Comptage invalide' USING ERRCODE='22023';
 END IF;
 PERFORM FROM public.warehouse_locations w WHERE w.id=p_site AND w.is_active FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Entrepôt actif requis' USING ERRCODE='22023'; END IF;
 SELECT * INTO existing FROM public.daily_control_sessions WHERE id=p_id;
 IF FOUND THEN
   IF existing.initiated_by=auth.uid() AND existing.kind=p_kind AND existing.warehouse_id=p_site
     AND existing.opening_variance_reason IS NOT DISTINCT FROM p_reason
     AND p_counts = (CASE p_kind WHEN 'cash' THEN
       (SELECT coalesce(jsonb_object_agg(c.cash_register_id,c.opening_notes),'{}') FROM public.daily_control_cash_lines c WHERE c.session_id=p_id)
       ELSE (SELECT coalesce(jsonb_object_agg(s.product_id,s.opening_quantity),'{}') FROM public.daily_control_stock_lines s WHERE s.session_id=p_id) END)
   THEN RETURN p_id; END IF;
   RAISE EXCEPTION 'Référence déjà utilisée' USING ERRCODE='22023';
 END IF;
 IF p_kind='cash' THEN
   IF p_reason IS NOT NULL OR (SELECT count(*) FROM jsonb_each(p_counts))<>1 THEN
     RAISE EXCEPTION 'Un comptage par caisse, sans motif à l’ouverture' USING ERRCODE='22023';
   END IF;
   SELECT key::uuid INTO register_id FROM jsonb_each(p_counts);
   PERFORM FROM public.cash_registers c WHERE c.id=register_id AND c.warehouse_id=p_site
     AND c.is_active AND c.delivery_driver_id IS NULL AND c.currency IN ('CDF','USD') FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Caisse active hors périmètre' USING ERRCODE='42501'; END IF;
   IF EXISTS (SELECT FROM public.daily_control_sessions s JOIN public.daily_control_cash_lines l ON l.session_id=s.id
     WHERE s.kind='cash' AND s.cash_register_id IS NULL AND l.cash_register_id=register_id
       AND (s.status NOT IN ('closed','rejected') OR
            (s.status='closed' AND s.session_date=public.daily_control_day()))) THEN
     RAISE EXCEPTION 'Une session historique existe pour cette caisse' USING ERRCODE='55000';
   END IF;
 END IF;
 INSERT INTO public.daily_control_sessions(id,kind,warehouse_id,session_date,initiated_by,opening_variance_reason,cash_register_id)
 VALUES(p_id,p_kind,p_site,public.daily_control_day(),auth.uid(),p_reason,register_id);
 IF p_kind='cash' THEN
   INSERT INTO public.daily_control_cash_lines(session_id,cash_register_id,currency,opening_amount,opening_notes,opening_theoretical)
   SELECT p_id,c.id,c.currency,public.daily_control_counted_cash(x.value),x.value,c.current_balance-public.daily_cash_reserved(c.id)
   FROM jsonb_each(p_counts) x JOIN public.cash_registers c ON c.id=x.key::uuid
   WHERE c.warehouse_id=p_site AND c.is_active AND c.delivery_driver_id IS NULL AND c.currency IN ('CDF','USD');
   GET DIAGNOSTICS n=ROW_COUNT;

 ELSE
   INSERT INTO public.daily_control_stock_lines(session_id,product_id,opening_theoretical,opening_quantity,opening_unit_cost_cdf)
   SELECT p_id,s.product_id,s.quantity,x.value::text::integer,
     CASE WHEN v.quantity=s.quantity AND v.quantity>0 THEN v.value_cdf/v.quantity END
   FROM jsonb_each(p_counts) x JOIN public.inventory_stock s ON s.product_id=x.key::uuid
   LEFT JOIN public.inventory_valuations v ON v.stock_id=s.id
   WHERE s.warehouse_id=p_site;
   GET DIAGNOSTICS n=ROW_COUNT;
   IF EXISTS(SELECT FROM public.inventory_stock s WHERE s.warehouse_id=p_site AND s.quantity<>0
        AND NOT (p_counts ? s.product_id::text))
   THEN RAISE EXCEPTION 'Comptez tous les produits présents' USING ERRCODE='22023'; END IF;
 END IF;
 IF n<>(SELECT count(*) FROM jsonb_each(p_counts)) THEN
   RAISE EXCEPTION 'Comptage hors périmètre' USING ERRCODE='22023';
 END IF;
 IF p_reason IS NULL AND p_kind='stock' AND
   EXISTS(SELECT FROM public.daily_control_stock_lines WHERE session_id=p_id AND opening_quantity<>opening_theoretical) THEN RAISE EXCEPTION 'Motif obligatoire pour un écart d’ouverture' USING ERRCODE='22023'; END IF;
 RETURN p_id;
END
$$;

CREATE OR REPLACE FUNCTION public.review_daily_control_opening(p_id uuid,p_approve boolean,p_rejection text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; l record; ref uuid; delta numeric;
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
   RAISE EXCEPTION 'Approbation réservée au Comptable' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.status=(CASE WHEN p_approve THEN 'open' ELSE 'rejected' END) THEN RETURN; END IF;
 IF p_approve IS NULL OR s.status<>'pending_opening_approval' THEN
   RAISE EXCEPTION 'Ouverture déjà traitée' USING ERRCODE='22023';
 END IF;
 IF NOT p_approve AND NULLIF(btrim(p_rejection),'') IS NULL THEN
   RAISE EXCEPTION 'Motif du rejet obligatoire' USING ERRCODE='22023';
 END IF;
 IF p_approve THEN
   IF s.session_date<>public.daily_control_day() THEN
     RAISE EXCEPTION 'La journée de cette ouverture est passée' USING ERRCODE='22023';
   END IF;
   s.variance_reason:=s.opening_variance_reason;
   s.variance_responsible_id:=s.opening_responsible_id;
   s.variance_comment:=s.opening_variance_comment;
   IF s.kind='cash' THEN
     FOR l IN SELECT x.*,c.current_balance,c.is_active FROM public.daily_control_cash_lines x
      JOIN public.cash_registers c ON c.id=x.cash_register_id WHERE x.session_id=p_id ORDER BY c.id FOR UPDATE OF c LOOP
       IF l.opening_theoretical<>l.current_balance-public.daily_cash_reserved(l.cash_register_id) OR NOT l.is_active THEN
        RAISE EXCEPTION 'Solde initial modifié, recommencer le comptage' USING ERRCODE='55000';
       END IF;
       delta:=l.opening_amount-l.opening_theoretical;
       IF delta=0 THEN CONTINUE; END IF;
       IF s.cash_register_id IS NOT NULL AND (
          s.opening_variance_reason IS NULL OR
          NOT public.daily_cash_variance_responsible(s.warehouse_id,s.variance_responsible_id)) THEN
         RAISE EXCEPTION 'Motif et responsable du site obligatoires pour cet écart' USING ERRCODE='22023';
       END IF;
       ref:=gen_random_uuid();
       INSERT INTO public.daily_close_write_context VALUES(pg_current_xact_id(),auth.uid(),'cash',l.cash_register_id);
       PERFORM public.post_operational_treasury('daily_opening_cash_variance',ref,ref,'cash',l.cash_register_id,l.currency,delta);
       DELETE FROM public.daily_close_write_context WHERE transaction_id=pg_current_xact_id()
         AND actor_id=auth.uid() AND kind='cash' AND resource_id=l.cash_register_id;
       PERFORM public.journal_daily_control_variance(s,delta,l.currency,ref);
     END LOOP;
   ELSE
     PERFORM FROM public.warehouse_locations w WHERE w.id=s.warehouse_id FOR UPDATE;
     INSERT INTO public.daily_close_write_context VALUES(pg_current_xact_id(),auth.uid(),'stock',s.warehouse_id);
     FOR l IN SELECT * FROM public.daily_control_stock_lines WHERE session_id=p_id ORDER BY product_id LOOP
       IF NOT EXISTS(SELECT FROM public.inventory_stock z WHERE z.product_id=l.product_id
           AND z.warehouse_id=s.warehouse_id AND z.quantity=l.opening_theoretical) THEN
        RAISE EXCEPTION 'Stock initial modifié, recommencer le comptage' USING ERRCODE='55000';
       END IF;
       delta:=l.opening_quantity-l.opening_theoretical;
       IF delta=0 THEN CONTINUE; END IF;
       IF delta<0 AND l.opening_unit_cost_cdf IS NULL THEN
        RAISE EXCEPTION 'Rapprocher le coût des unités manquantes' USING ERRCODE='22023';
       END IF;
       ref:=gen_random_uuid();
       INSERT INTO public.stock_movements(id,product_id,warehouse_id,movement_type,quantity,reference_type,reference_id,created_by,notes)
       VALUES(ref,l.product_id,s.warehouse_id,'adjustment',delta::integer,'daily_stock_opening_variance',p_id,auth.uid(),s.variance_reason);
       PERFORM public.journal_daily_control_variance(s,round(delta*l.opening_unit_cost_cdf,2),'CDF',ref,delta::integer);
     END LOOP;
     DELETE FROM public.daily_close_write_context WHERE transaction_id=pg_current_xact_id()
       AND actor_id=auth.uid() AND kind='stock' AND resource_id=s.warehouse_id;
   END IF;
 END IF;
 UPDATE public.daily_control_sessions SET status=CASE WHEN p_approve THEN 'open' ELSE 'rejected' END,
  opening_approved_by=auth.uid(),opened_at=CASE WHEN p_approve THEN now() END,
  rejection_reason=CASE WHEN NOT p_approve THEN btrim(p_rejection) END WHERE id=p_id;
END
$$;

CREATE FUNCTION public.submit_daily_control_closing_internal(p_id uuid,p_counts jsonb,p_reason text)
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
 IF s.kind='cash' AND s.cash_register_id IS NOT NULL AND
   EXISTS(SELECT FROM public.daily_control_cash_lines l WHERE l.session_id=p_id AND l.variance<>0)
   AND NOT public.daily_cash_variance_responsible(s.warehouse_id,s.variance_responsible_id)
 THEN RAISE EXCEPTION 'Responsable du site obligatoire en cas d’écart' USING ERRCODE='22023'; END IF;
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

REVOKE ALL ON FUNCTION public.submit_daily_control_closing_internal(uuid,jsonb,text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.submit_daily_control_closing(p_id uuid,p_counts jsonb,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF EXISTS(SELECT FROM public.daily_control_sessions s WHERE s.id=p_id AND s.cash_register_id IS NOT NULL) THEN
   RAISE EXCEPTION 'Utilisez la clôture individuelle de caisse' USING ERRCODE='22023';
 END IF;
 PERFORM public.submit_daily_control_closing_internal(p_id,p_counts,p_reason);
END
$$;

CREATE OR REPLACE FUNCTION public.journal_daily_control_variance(
 s public.daily_control_sessions,p_value numeric,p_currency text,p_source uuid,p_quantity integer DEFAULT NULL
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE deficit boolean:=coalesce(p_quantity,p_value)<0;
BEGIN
 IF deficit AND p_value<0 THEN
   INSERT INTO public.expenses(id,category,description,amount,currency,status,requested_by,created_by,
    warehouse_id,expense_date,executed_at,approved_by,urgency)
   VALUES(p_source,CASE WHEN s.status='pending_opening_approval' THEN 'Perte d’ouverture' ELSE 'Perte de clôture' END,s.variance_reason,abs(p_value),p_currency,'executed',coalesce(s.variance_responsible_id,s.initiated_by),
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
   jsonb_strip_nulls(jsonb_build_object('responsable',coalesce(s.variance_responsible_id,s.initiated_by),'approbateur',auth.uid(),
      'commentaire',s.variance_comment,
      'motif',s.variance_reason,'delta_quantite',p_quantity)));
END
$$;

CREATE FUNCTION public.review_cash_register_opening(p_id uuid,p_approve boolean,
 p_rejection text DEFAULT NULL,p_motive text DEFAULT NULL,p_responsible uuid DEFAULT NULL,p_comment text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
   RAISE EXCEPTION 'Approbation réservée au Comptable' USING ERRCODE='42501';
 END IF;
 IF p_approve THEN
   UPDATE public.daily_control_sessions SET opening_variance_reason=p_motive,
     opening_responsible_id=p_responsible,opening_variance_comment=nullif(btrim(p_comment),'')
   WHERE id=p_id AND cash_register_id IS NOT NULL AND status='pending_opening_approval'
     AND EXISTS (SELECT FROM public.daily_control_cash_lines l
                 WHERE l.session_id=p_id AND l.opening_amount<>l.opening_theoretical);
 END IF;
 PERFORM public.review_daily_control_opening(p_id,p_approve,p_rejection);
END
$$;

CREATE FUNCTION public.submit_cash_register_closing(p_id uuid,p_counts jsonb,
 p_reason text DEFAULT NULL,p_responsible uuid DEFAULT NULL,p_comment text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; comment_text text:=nullif(btrim(p_comment),'');
BEGIN
 SELECT * INTO s FROM public.daily_control_sessions WHERE id=p_id;
 IF s.cash_register_id IS NULL OR s.initiated_by IS DISTINCT FROM auth.uid()
     OR NOT public.can_access_warehouse(s.warehouse_id)
     OR NOT public.daily_control_has_role('cashier') THEN
   RAISE EXCEPTION 'Clôture de caisse hors périmètre' USING ERRCODE='42501';
 END IF;
 -- Use the same lock order as the shared closing RPC.
 PERFORM FROM public.cash_registers WHERE id=s.cash_register_id FOR UPDATE;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.status='pending_closing_approval' AND
    (s.variance_responsible_id IS DISTINCT FROM p_responsible OR s.variance_comment IS DISTINCT FROM comment_text)
 THEN RAISE EXCEPTION 'La clôture a déjà été soumise' USING ERRCODE='55000'; END IF;
 IF s.status='open' THEN
   UPDATE public.daily_control_sessions SET variance_responsible_id=p_responsible,
     variance_comment=comment_text WHERE id=p_id;
 END IF;
 PERFORM public.submit_daily_control_closing_internal(p_id,p_counts,p_reason);
END
$$;

CREATE FUNCTION public.list_site_cash_register_sessions(p_site uuid)
RETURNS TABLE(id uuid,name text,currency text,theoretical numeric,reference_notes jsonb,
 session_id uuid,session_status text,opened_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT r.id,r.name,r.currency,c.current_balance-public.daily_cash_reserved(c.id),
   previous.closing_notes,current_session.id,current_session.status,current_session.opened_at
 FROM public.list_operational_site_cash(p_site) r
 JOIN public.cash_registers c ON c.id=r.id
 LEFT JOIN LATERAL (
   SELECT l.closing_notes FROM public.daily_control_cash_lines l
   JOIN public.daily_control_sessions s ON s.id=l.session_id
   WHERE l.cash_register_id=c.id AND s.status='closed'
   ORDER BY s.closed_at DESC NULLS LAST,s.id LIMIT 1
 ) previous ON true
 LEFT JOIN LATERAL (
   SELECT s.id,s.status,s.opened_at FROM public.daily_control_cash_lines l
   JOIN public.daily_control_sessions s ON s.id=l.session_id
   WHERE l.cash_register_id=c.id AND s.status<>'rejected' AND
    (s.session_date=public.daily_control_day() OR s.status<>'closed')
   ORDER BY s.session_date DESC,s.created_at DESC LIMIT 1
 ) current_session ON true
 WHERE public.daily_control_has_role('cashier')
 ORDER BY r.currency,r.name,r.id;
$$;

REVOKE ALL ON FUNCTION public.review_cash_register_opening(uuid,boolean,text,text,uuid,text),
 public.submit_cash_register_closing(uuid,jsonb,text,uuid,text),public.list_site_cash_register_sessions(uuid)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.review_cash_register_opening(uuid,boolean,text,text,uuid,text),
 public.submit_cash_register_closing(uuid,jsonb,text,uuid,text),public.list_site_cash_register_sessions(uuid)
 TO authenticated;

CREATE FUNCTION public.list_stock_approval_totals(p_ids uuid[])
RETURNS TABLE(session_id uuid,product_count bigint,theoretical_cdf numeric,
 counted_cdf numeric,variance_cdf numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 WITH counts AS (
   SELECT s.id,l.product_id,
     CASE WHEN s.status='pending_opening_approval' THEN l.opening_theoretical ELSE l.closing_theoretical END AS expected,
     CASE WHEN s.status='pending_opening_approval' THEN l.opening_quantity ELSE l.closing_quantity END AS actual,
     CASE WHEN s.status='pending_opening_approval' THEN l.opening_unit_cost_cdf ELSE l.closing_unit_cost_cdf END AS cmp
   FROM public.daily_control_sessions s
   LEFT JOIN public.daily_control_stock_lines l ON l.session_id=s.id
   WHERE s.kind='stock' AND s.status IN ('pending_opening_approval','pending_closing_approval')
    AND s.id=ANY(p_ids) AND public.daily_control_has_role('comptable')
 ), totals AS (
   SELECT id,count(product_id) AS products,
     CASE WHEN count(*) FILTER(WHERE cmp IS NULL AND expected<>0)=0
       THEN coalesce(sum(expected*cmp),0) END AS theoretical,
     CASE WHEN count(*) FILTER(WHERE cmp IS NULL AND actual<>0)=0
       THEN coalesce(sum(actual*cmp),0) END AS counted,
     CASE WHEN count(*) FILTER(WHERE cmp IS NULL AND actual<>expected)=0
       THEN coalesce(sum((actual-expected)*cmp),0) END AS variance
   FROM counts GROUP BY id
 )
 SELECT id,products,round(theoretical,2),round(counted,2),round(variance,2) FROM totals;
$$;
REVOKE ALL ON FUNCTION public.list_stock_approval_totals(uuid[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_stock_approval_totals(uuid[]) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_pending_customer_pricing_proposals()
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT to_jsonb(p)||jsonb_build_object('company_name',c.company_name,'requester_name',u.full_name,
   'proposed_lines', (SELECT jsonb_agg(l.value||jsonb_build_object(
     'current_negotiated_price', current_tariff.price) ORDER BY l.ordinality)
     FROM jsonb_array_elements(p.proposed_lines) WITH ORDINALITY l
     LEFT JOIN public.customer_packaged_prices current_tariff
      ON current_tariff.customer_id=p.customer_id
       AND current_tariff.product_id=(l.value->>'product_id')::uuid
       AND current_tariff.sale_unit=lower(btrim(l.value->>'sale_unit'))
       AND current_tariff.currency=l.value->>'currency'))
 FROM public.customer_pricing_proposals p JOIN public.customers c ON c.id=p.customer_id
 JOIN public.user_profiles u ON u.id=p.proposed_by
 WHERE public.pricing_proposal_has_role('admin','manager') AND p.status='pending_approval'
 ORDER BY p.created_at,p.id
$$;

ALTER TABLE public.cod_cash_sessions ADD COLUMN closing_rejection text;

CREATE FUNCTION public.reject_cod_cash_closing(p_id uuid,p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.cod_cash_sessions; reason text:=nullif(btrim(p_reason),'');
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
   RAISE EXCEPTION 'Décision réservée au Comptable' USING ERRCODE='42501';
 END IF;
 IF reason IS NULL OR length(reason)>500 THEN
   RAISE EXCEPTION 'Saisissez un motif de rejet (500 caractères au maximum)' USING ERRCODE='22023';
 END IF;
 SELECT * INTO STRICT s FROM public.cod_cash_sessions WHERE id=p_id FOR UPDATE;
 IF s.status='open' AND s.closing_rejection=reason THEN RETURN; END IF;
 IF s.status<>'pending_approval' THEN
   RAISE EXCEPTION 'Clôture COD non soumise' USING ERRCODE='55000';
 END IF;
 UPDATE public.cod_cash_sessions SET status='open',closing_rejection=reason
 WHERE id=p_id;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,
   amount,currency,direction,warehouse_id,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(clock_timestamp(),'remise_cash_cod_caissier',s.id::text,s.declared_amount,s.currency,
   'internal',s.warehouse_id,auth.uid(),(SELECT p.full_name FROM public.user_profiles p WHERE p.id=auth.uid()),
   'cod_cash_sessions',s.id,'closing_rejected_'||extract(epoch FROM s.declared_at)::text,
   'Clôture COD rejetée',jsonb_build_object('motif',reason,'livreur',s.driver_id));
END
$$;
REVOKE ALL ON FUNCTION public.reject_cod_cash_closing(uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.reject_cod_cash_closing(uuid,text) TO authenticated;

COMMIT;
