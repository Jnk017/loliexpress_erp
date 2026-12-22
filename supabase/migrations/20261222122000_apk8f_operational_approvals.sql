BEGIN;

CREATE OR REPLACE FUNCTION public.review_daily_control_opening(p_id uuid,p_approve boolean,p_rejection text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; l record; ref uuid; delta numeric;
BEGIN
 IF NOT public.daily_control_has_role('comptable','manager','admin') THEN
   RAISE EXCEPTION 'Approbation réservée aux responsables habilités' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.initiated_by=auth.uid() THEN
   RAISE EXCEPTION 'Un autre responsable doit décider de cette session' USING ERRCODE='42501';
 END IF;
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

CREATE OR REPLACE FUNCTION public.review_daily_control_closing(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.daily_control_sessions; l record; adjustment_id uuid; loss numeric;
BEGIN
 IF NOT public.daily_control_has_role('comptable','manager','admin') THEN
   RAISE EXCEPTION 'Approbation réservée aux responsables habilités' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT s FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
 IF s.initiated_by=auth.uid() THEN
   RAISE EXCEPTION 'Un autre responsable doit décider de cette session' USING ERRCODE='42501';
 END IF;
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

CREATE OR REPLACE FUNCTION public.review_cash_register_opening(p_id uuid,p_approve boolean,
 p_rejection text DEFAULT NULL,p_motive text DEFAULT NULL,p_responsible uuid DEFAULT NULL,p_comment text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.daily_control_has_role('comptable','manager','admin') THEN
   RAISE EXCEPTION 'Approbation réservée aux responsables habilités' USING ERRCODE='42501';
 END IF;
 IF p_approve THEN
   UPDATE public.daily_control_sessions
     SET opening_variance_reason=coalesce(opening_variance_reason,p_motive),
         opening_responsible_id=coalesce(p_responsible,opening_responsible_id),
         opening_variance_comment=coalesce(opening_variance_comment,nullif(btrim(p_comment),''))
   WHERE id=p_id AND cash_register_id IS NOT NULL AND status='pending_opening_approval'
     AND EXISTS (SELECT FROM public.daily_control_cash_lines l
                 WHERE l.session_id=p_id AND l.opening_amount<>l.opening_theoretical);
 END IF;
 PERFORM public.review_daily_control_opening(p_id,p_approve,p_rejection);
END
$$;

CREATE OR REPLACE FUNCTION public.review_daily_cash_transfer(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers;
 usd_source public.treasury_usd_cost_basis;
 usd_dest public.treasury_usd_cost_basis;
 dest_kind text; dest_id uuid; dest_before numeric; source_before numeric; carried_cost numeric;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR NOT public.daily_control_has_role('comptable','manager','admin') THEN
   RAISE EXCEPTION 'Approbation hors périmètre' USING ERRCODE='42501';
 END IF;
 IF t.initiated_by=auth.uid() THEN
   RAISE EXCEPTION 'Un autre responsable doit décider de ce transfert' USING ERRCODE='42501';
 END IF;
 IF p_approve IS NULL THEN RAISE EXCEPTION 'Décision obligatoire' USING ERRCODE='22023'; END IF;
 IF t.status=(CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END) THEN RETURN; END IF;
 IF t.status<>'pending_approval' THEN RAISE EXCEPTION 'Demande déjà traitée' USING ERRCODE='22023'; END IF;
 IF NOT p_approve THEN
   IF NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Motif obligatoire' USING ERRCODE='22023'; END IF;
   UPDATE public.daily_cash_transfers SET status='rejected',approved_by=auth.uid(),reason=btrim(p_reason) WHERE id=p_id;
   RETURN;
 END IF;
 PERFORM FROM public.cash_registers c
   WHERE c.id IN (t.source_id,t.destination_cash_id) ORDER BY c.id FOR UPDATE;
 IF NOT EXISTS(SELECT FROM public.cash_registers c WHERE c.id=t.source_id AND c.warehouse_id=t.source_site)
  OR (t.kind='inter_sites' AND NOT EXISTS(
     SELECT FROM public.cash_registers c WHERE c.id=t.destination_cash_id AND c.warehouse_id=t.destination_site))
  THEN RAISE EXCEPTION 'Site de caisse modifié' USING ERRCODE='22023'; END IF;
 BEGIN
   PERFORM public.require_cash_available(t.source_id,t.amount);
 EXCEPTION WHEN object_not_in_prerequisite_state THEN
   RAISE EXCEPTION 'Caisse source · %', SQLERRM USING ERRCODE='55000';
 END;
 IF t.kind='inter_sites' THEN
   BEGIN
     PERFORM public.require_cash_available(t.destination_cash_id,0);
   EXCEPTION WHEN object_not_in_prerequisite_state THEN
     RAISE EXCEPTION 'Caisse destinataire · %', SQLERRM USING ERRCODE='55000';
   END;
 END IF;
 IF t.currency='USD' THEN
   SELECT current_balance INTO source_before FROM public.cash_registers WHERE id=t.source_id;
   SELECT * INTO usd_source FROM public.treasury_usd_cost_basis
     WHERE account_kind='cash' AND account_id=t.source_id FOR UPDATE;
   IF source_before<t.amount OR usd_source.needs_reconciliation IS DISTINCT FROM false
      OR usd_source.usd_balance IS DISTINCT FROM source_before THEN
     RAISE EXCEPTION 'Le coût moyen USD de la caisse source doit être rapproché' USING ERRCODE='22023';
   END IF;
   carried_cost:=usd_source.cost_cdf*t.amount/source_before;
   IF t.kind<>'coffre' THEN
     dest_kind:=CASE WHEN t.kind='inter_sites' THEN 'cash' ELSE 'bank' END;
     dest_id:=coalesce(t.destination_cash_id,t.destination_bank_id);
     IF dest_kind='cash' THEN
       SELECT current_balance INTO STRICT dest_before FROM public.cash_registers WHERE id=dest_id;
     ELSE
       SELECT current_balance INTO STRICT dest_before FROM public.bank_accounts WHERE id=dest_id FOR UPDATE;
     END IF;
     SELECT * INTO usd_dest FROM public.treasury_usd_cost_basis
       WHERE account_kind=dest_kind AND account_id=dest_id FOR UPDATE;
     IF dest_before<>0 AND (usd_dest.needs_reconciliation IS DISTINCT FROM false
           OR usd_dest.usd_balance IS DISTINCT FROM dest_before) THEN
       RAISE EXCEPTION 'Le coût moyen USD de la destination doit être rapproché' USING ERRCODE='22023';
     END IF;
   END IF;
 END IF;
 PERFORM public.post_operational_treasury('transfer_cash_out',t.source_posting_id,t.id,'cash',t.source_id,t.currency,-t.amount);
 IF t.kind='inter_sites' THEN
   PERFORM public.post_operational_treasury('transfer_cash_in',t.destination_posting_id,t.id,'cash',t.destination_cash_id,t.currency,t.amount);
 ELSIF t.kind='banque' THEN
   PERFORM public.post_operational_treasury('transfer_cash_bank',t.destination_posting_id,t.id,'bank',t.destination_bank_id,t.currency,t.amount);
 ELSE
   INSERT INTO public.central_vault_postings(transfer_id,currency,amount,cost_cdf,created_by)
     VALUES(t.id,t.currency,t.amount,carried_cost,auth.uid());
   INSERT INTO public.central_vault_balances(currency,balance) VALUES(t.currency,t.amount)
     ON CONFLICT(singleton,currency) DO UPDATE SET balance=public.central_vault_balances.balance+excluded.balance;
 END IF;
 IF carried_cost IS NOT NULL AND t.kind<>'coffre' THEN
   INSERT INTO public.treasury_usd_cost_basis(account_kind,account_id,usd_balance,cost_cdf)
   VALUES(dest_kind,dest_id,dest_before+t.amount,
      carried_cost+CASE WHEN dest_before=0 THEN 0 ELSE usd_dest.cost_cdf END)
   ON CONFLICT(account_kind,account_id) DO UPDATE SET usd_balance=excluded.usd_balance,
     cost_cdf=excluded.cost_cdf,needs_reconciliation=false;
 END IF;
 UPDATE public.daily_cash_transfers SET status='approved',approved_by=auth.uid(),approved_at=now() WHERE id=p_id;
END
$$;

CREATE TABLE public.inter_site_stock_requests (
  id uuid PRIMARY KEY,
  product_id uuid NOT NULL REFERENCES public.products(id),
  source_id uuid NOT NULL REFERENCES public.warehouse_locations(id),
  destination_id uuid NOT NULL REFERENCES public.warehouse_locations(id),
  quantity integer NOT NULL CHECK (quantity>0),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
  revision integer NOT NULL DEFAULT 1 CHECK (revision>0),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','shipped','received','disputed')),
  requested_by uuid NOT NULL REFERENCES public.user_profiles(id),
  requested_at timestamptz NOT NULL DEFAULT now(),
  decided_by uuid REFERENCES public.user_profiles(id),
  decided_at timestamptz,
  shipped_by uuid REFERENCES public.user_profiles(id),
  shipped_at timestamptz,
  received_by uuid REFERENCES public.user_profiles(id),
  received_at timestamptz,
  decision_reason text,
  receipt_reason text,
  received_quantity integer CHECK (received_quantity>=0),
  CHECK (source_id<>destination_id),
  CHECK (decided_by IS NULL OR requested_by<>decided_by),
  CHECK (shipped_by IS NULL OR requested_by<>shipped_by)
);

CREATE INDEX inter_site_stock_requests_queue ON public.inter_site_stock_requests(status, requested_at DESC);
ALTER TABLE public.inter_site_stock_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.inter_site_stock_requests FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.inter_site_stock_requests TO authenticated;

CREATE FUNCTION public.is_stock_site_operator(p_actor uuid,p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
  SELECT EXISTS (
    SELECT FROM public.user_profiles p
    JOIN public.user_roles r ON r.user_id=p.id AND r.role_code IN ('site_manager','warehouse_staff')
    JOIN public.user_warehouses a ON a.user_id=p.id
    JOIN public.warehouse_locations w ON w.id=p_site AND w.is_active
    JOIN public.warehouse_locations assigned ON assigned.id=a.warehouse_id AND assigned.is_active
    WHERE p.id=p_actor AND p.is_active AND NOT coalesce(p.must_change_password,false)
      AND a.warehouse_id IN (w.id,w.kitchen_site_warehouse_id)
  );
$$;
REVOKE ALL ON FUNCTION public.is_stock_site_operator(uuid,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.can_read_inter_site_stock(p_source uuid,p_destination uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT public.daily_control_has_role('admin','manager','comptable')
     OR public.is_stock_site_operator(auth.uid(),p_source)
     OR public.is_stock_site_operator(auth.uid(),p_destination);
$$;
REVOKE ALL ON FUNCTION public.can_read_inter_site_stock(uuid,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.can_read_inter_site_stock(uuid,uuid) TO authenticated;
CREATE POLICY read_inter_site_stock_requests ON public.inter_site_stock_requests
 FOR SELECT TO authenticated USING(public.can_read_inter_site_stock(source_id,destination_id));

CREATE FUNCTION public.inter_site_stock_distinct_sites(p_source uuid,p_destination uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $$
 SELECT coalesce(s.kitchen_site_warehouse_id,s.id)<>coalesce(d.kitchen_site_warehouse_id,d.id)
 FROM public.warehouse_locations s CROSS JOIN public.warehouse_locations d
 WHERE s.id=p_source AND d.id=p_destination AND s.is_active AND d.is_active;
$$;
REVOKE ALL ON FUNCTION public.inter_site_stock_distinct_sites(uuid,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.record_inter_site_stock_event(r public.inter_site_stock_requests,p_event text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE event_site uuid:=CASE WHEN p_event='shipped' THEN r.source_id ELSE r.destination_id END;
BEGIN
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,
   direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 SELECT now(),'transfert_stock_inter_sites',r.id::text,'internal',event_site,w.name,auth.uid(),p.full_name,
    'inter_site_stock_requests',r.id,CASE WHEN r.revision=1 THEN p_event ELSE p_event||':'||r.revision END,
    CASE p_event WHEN 'pending' THEN 'Stock demandé' WHEN 'approved' THEN 'Transfert approuvé'
    WHEN 'rejected' THEN 'Transfert rejeté' WHEN 'shipped' THEN 'Stock expédié'
    WHEN 'received' THEN 'Réception de stock confirmée' ELSE 'Écart déclaré à la réception' END,
    jsonb_strip_nulls(jsonb_build_object('requested_by',r.requested_by,'decided_by',r.decided_by,
     'shipped_by',r.shipped_by,'received_by',r.received_by,'source',r.source_id,'destination',r.destination_id,
     'product_id',r.product_id,'revision',r.revision,'quantity',r.quantity,'received_quantity',r.received_quantity,
     'decision_reason',r.decision_reason,'receipt_reason',r.receipt_reason))
 FROM public.warehouse_locations w LEFT JOIN public.user_profiles p ON p.id=auth.uid()
 WHERE w.id=event_site;

 INSERT INTO public.notification_queue(notification_type,recipient_id,recipient_email,channel,subject,
    message,related_entity_type,related_entity_id)
 SELECT 'change_request',u.id,coalesce(u.email,''),'push','Transfert inter-sites de stock',
    CASE p_event WHEN 'pending' THEN 'Une demande attend votre décision.'
    WHEN 'approved' THEN 'Un transfert approuvé attend son expédition.'
    WHEN 'rejected' THEN 'Votre demande a été rejetée.'
    WHEN 'shipped' THEN 'Le stock est expédié et attend sa confirmation de réception.'
    WHEN 'received' THEN 'La réception du stock est confirmée.'
    ELSE 'Un écart a été déclaré à la réception.' END,
    'inter_site_stock_requests',r.id
 FROM auth.users u JOIN public.user_profiles p ON p.id=u.id
 WHERE p.is_active AND NOT coalesce(p.must_change_password,false) AND u.id<>auth.uid()
   AND CASE p_event
     WHEN 'pending' THEN EXISTS (SELECT FROM public.user_roles ur WHERE ur.user_id=u.id AND ur.role_code IN ('admin','manager','comptable'))
     WHEN 'approved' THEN u.id=r.requested_by OR public.is_stock_site_operator(u.id,r.source_id)
     WHEN 'rejected' THEN u.id=r.requested_by
     WHEN 'shipped' THEN public.is_stock_site_operator(u.id,r.destination_id)
     ELSE u.id IN (r.requested_by,r.decided_by,r.shipped_by) END;
END;
$$;
REVOKE ALL ON FUNCTION public.record_inter_site_stock_event(public.inter_site_stock_requests,text) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.request_inter_site_stock(p_id uuid,p_product uuid,p_source uuid,p_destination uuid,p_quantity integer,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE r public.inter_site_stock_requests;
BEGIN
 IF NOT public.is_stock_site_operator(auth.uid(),p_destination) THEN
   RAISE EXCEPTION 'Demande réservée au site destinataire' USING ERRCODE='42501';
 END IF;
 IF public.inter_site_stock_distinct_sites(p_source,p_destination) IS DISTINCT FROM true
    OR NOT EXISTS (SELECT FROM public.products WHERE id=p_product AND is_active) THEN
   RAISE EXCEPTION 'Produit actif et deux sites distincts requis' USING ERRCODE='22023';
 END IF;
 INSERT INTO public.inter_site_stock_requests(id,product_id,source_id,destination_id,quantity,reason,requested_by)
 VALUES(p_id,p_product,p_source,p_destination,p_quantity,btrim(p_reason),auth.uid())
 ON CONFLICT(id) DO NOTHING RETURNING * INTO r;
 IF NOT FOUND THEN
   IF EXISTS (SELECT FROM public.inter_site_stock_requests x WHERE x.id=p_id
     AND ROW(x.product_id,x.source_id,x.destination_id,x.quantity,x.reason,x.requested_by)
        IS NOT DISTINCT FROM ROW(p_product,p_source,p_destination,p_quantity,btrim(p_reason),auth.uid()))
   THEN RETURN p_id; END IF;
   RAISE EXCEPTION 'Référence de demande déjà utilisée' USING ERRCODE='22023';
 END IF;
 PERFORM public.record_inter_site_stock_event(r,'pending');
 RETURN r.id;
END;
$$;

CREATE FUNCTION public.decide_inter_site_stock(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE r public.inter_site_stock_requests;
BEGIN
 IF p_approve IS NULL THEN RAISE EXCEPTION 'Décision obligatoire' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM public.inter_site_stock_requests WHERE id=p_id FOR UPDATE;
 IF r.id IS NULL OR NOT public.daily_control_has_role('admin','manager','comptable')
    OR r.requested_by=auth.uid() THEN
   RAISE EXCEPTION 'Décision hors périmètre ou auto-approbation' USING ERRCODE='42501';
 END IF;
 IF r.status<>'pending' THEN RAISE EXCEPTION 'Demande déjà décidée' USING ERRCODE='55000'; END IF;
 IF NOT p_approve AND coalesce(length(btrim(p_reason)),0) NOT BETWEEN 1 AND 500 THEN
   RAISE EXCEPTION 'Motif de rejet obligatoire' USING ERRCODE='22023';
 END IF;
 UPDATE public.inter_site_stock_requests SET status=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
   decided_by=auth.uid(),decided_at=now(),decision_reason=nullif(btrim(p_reason),'')
 WHERE id=p_id RETURNING * INTO r;
 PERFORM public.record_inter_site_stock_event(r,r.status);
END;
$$;

CREATE FUNCTION public.execute_stock_transfer_internal(p_product_id uuid, p_source_id uuid, p_destination_id uuid, p_quantity integer, p_reason text,p_reference uuid DEFAULT gen_random_uuid())
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_reference uuid := p_reference;
BEGIN
    IF NOT public.can_access_warehouse(p_source_id) THEN
        RAISE EXCEPTION 'Warehouse access denied' USING ERRCODE='42501';
    END IF;
  IF p_source_id IS NULL OR p_destination_id IS NULL OR p_source_id = p_destination_id
    OR p_quantity IS NULL OR p_quantity <= 0 OR nullif(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Distinct warehouses, positive quantity and reason required'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT FROM public.products WHERE id = p_product_id AND is_active)
    OR (SELECT count(*) FROM public.warehouse_locations
        WHERE id IN (p_source_id, p_destination_id) AND is_active) <> 2 THEN
    RAISE EXCEPTION 'Product or warehouse unavailable' USING ERRCODE = '23503';
  END IF;
  INSERT INTO public.stock_transfer_write_context
    VALUES (pg_current_xact_id(), auth.uid(), p_product_id, p_destination_id);
  INSERT INTO public.inventory_stock(product_id, warehouse_id, quantity)
    SELECT p_product_id, id, 0 FROM public.warehouse_locations
    WHERE id IN (p_source_id, p_destination_id) ORDER BY id
    ON CONFLICT (product_id, warehouse_id) DO NOTHING;
  PERFORM 1 FROM public.inventory_stock
    WHERE product_id = p_product_id AND warehouse_id IN (p_source_id, p_destination_id)
    ORDER BY warehouse_id FOR UPDATE;

  PERFORM public.apply_inventory_delta(p_product_id, p_source_id, -p_quantity, p_reason,
    v_reference, 'warehouse_transfer');
  PERFORM public.apply_inventory_delta(p_product_id, p_destination_id, p_quantity, p_reason,
    v_reference, 'warehouse_transfer');
  DELETE FROM public.stock_transfer_write_context WHERE transaction_id=pg_current_xact_id();
  RETURN v_reference;
END;
$function$;
REVOKE ALL ON FUNCTION public.execute_stock_transfer_internal(uuid,uuid,uuid,integer,text,uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.transfer_stock(p_product_id uuid,p_source_id uuid,p_destination_id uuid,p_quantity integer,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.has_rbac_permission('stock.manage') OR NOT public.can_access_warehouse(p_source_id) THEN
   RAISE EXCEPTION 'Transfert de stock hors périmètre' USING ERRCODE='42501';
 END IF;
 IF public.inter_site_stock_distinct_sites(p_source_id,p_destination_id) THEN
   RAISE EXCEPTION 'Utilisez la demande de stock inter-sites depuis le site destinataire' USING ERRCODE='55000';
 END IF;
 RETURN public.execute_stock_transfer_internal(p_product_id,p_source_id,p_destination_id,p_quantity,p_reason);
END;
$$;

CREATE FUNCTION public.ship_inter_site_stock(p_id uuid,p_quantity integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE r public.inter_site_stock_requests;
BEGIN
 SELECT * INTO r FROM public.inter_site_stock_requests WHERE id=p_id FOR UPDATE;
 IF r.id IS NULL OR r.requested_by=auth.uid() OR NOT public.is_stock_site_operator(auth.uid(),r.source_id) THEN
   RAISE EXCEPTION 'Expédition réservée à un autre opérateur du site source' USING ERRCODE='42501';
 END IF;
 IF p_quantity IS DISTINCT FROM r.quantity THEN
   RAISE EXCEPTION 'Une autre quantité nécessite une demande révisée et une nouvelle approbation' USING ERRCODE='22023';
 END IF;
 IF r.shipped_at IS NOT NULL AND r.shipped_by=auth.uid() THEN RETURN; END IF;
 IF r.status<>'approved' THEN RAISE EXCEPTION 'Demande approuvée requise' USING ERRCODE='55000'; END IF;
 PERFORM public.execute_stock_transfer_internal(r.product_id,r.source_id,r.destination_id,r.quantity,r.reason,r.id);
 UPDATE public.inter_site_stock_requests SET status='shipped',shipped_by=auth.uid(),shipped_at=now()
 WHERE id=p_id RETURNING * INTO r;
 PERFORM public.record_inter_site_stock_event(r,'shipped');
END;
$$;

CREATE FUNCTION public.receive_inter_site_stock(p_id uuid,p_quantity integer,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE r public.inter_site_stock_requests; final_status text;
BEGIN
 SELECT * INTO r FROM public.inter_site_stock_requests WHERE id=p_id FOR UPDATE;
 IF r.id IS NULL OR NOT public.is_stock_site_operator(auth.uid(),r.destination_id) THEN
   RAISE EXCEPTION 'Réception réservée au site destinataire' USING ERRCODE='42501';
 END IF;
 IF p_quantity IS NULL OR p_quantity<0 OR
    (p_quantity<>r.quantity AND coalesce(length(btrim(p_reason)),0) NOT BETWEEN 1 AND 500) THEN
   RAISE EXCEPTION 'Quantité reçue et motif de l’écart requis' USING ERRCODE='22023';
 END IF;
 IF r.status<>'shipped' THEN RAISE EXCEPTION 'Expédition préalable requise' USING ERRCODE='55000'; END IF;
 final_status:=CASE WHEN p_quantity=r.quantity THEN 'received' ELSE 'disputed' END;
 UPDATE public.inter_site_stock_requests SET status=final_status,received_quantity=p_quantity,
   received_by=auth.uid(),received_at=now(),receipt_reason=nullif(btrim(p_reason),'')
 WHERE id=p_id RETURNING * INTO r;
 PERFORM public.record_inter_site_stock_event(r,r.status);
END;
$$;

CREATE FUNCTION public.revise_inter_site_stock(p_id uuid,p_quantity integer,p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE r public.inter_site_stock_requests;
BEGIN
 SELECT * INTO r FROM public.inter_site_stock_requests WHERE id=p_id FOR UPDATE;
 IF r.id IS NULL OR r.requested_by<>auth.uid()
    OR NOT public.is_stock_site_operator(auth.uid(),r.destination_id) THEN
   RAISE EXCEPTION 'Révision réservée au demandeur habilité' USING ERRCODE='42501';
 END IF;
 IF r.status<>'approved' THEN RAISE EXCEPTION 'Demande approuvée et non expédiée requise' USING ERRCODE='55000'; END IF;
 IF p_quantity IS NULL OR p_quantity<=0 OR p_quantity=r.quantity
    OR coalesce(length(btrim(p_reason)),0) NOT BETWEEN 1 AND 500 THEN
   RAISE EXCEPTION 'Nouvelle quantité et motif de révision requis' USING ERRCODE='22023';
 END IF;
 UPDATE public.inter_site_stock_requests SET revision=revision+1,quantity=p_quantity,
    reason=btrim(p_reason),status='pending',decided_by=NULL,decided_at=NULL,decision_reason=NULL
 WHERE id=p_id RETURNING * INTO r;
 PERFORM public.record_inter_site_stock_event(r,'pending');
END;
$$;
REVOKE ALL ON FUNCTION public.revise_inter_site_stock(uuid,integer,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.revise_inter_site_stock(uuid,integer,text) TO authenticated;

CREATE FUNCTION public.list_inter_site_stock_requests()
RETURNS TABLE(request jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT to_jsonb(r)||jsonb_build_object(
   'product',p.name,'unit',p.unit_of_measure,'source',s.name,'destination',d.name,
   'can_decide',r.status='pending' AND r.requested_by<>auth.uid() AND public.daily_control_has_role('admin','manager','comptable'),
   'can_revise',r.status='approved' AND r.requested_by=auth.uid()
      AND public.is_stock_site_operator(auth.uid(),r.destination_id),
   'can_ship',r.status='approved' AND r.requested_by<>auth.uid() AND public.is_stock_site_operator(auth.uid(),r.source_id),
   'can_receive',r.status='shipped' AND public.is_stock_site_operator(auth.uid(),r.destination_id),
   'missing_shipper',r.status='approved' AND NOT EXISTS (
      SELECT FROM public.user_warehouses a
      WHERE a.warehouse_id IN(s.id,s.kitchen_site_warehouse_id) AND a.user_id<>r.requested_by
      AND public.is_stock_site_operator(a.user_id,r.source_id)
   ))
 FROM public.inter_site_stock_requests r
 JOIN public.products p ON p.id=r.product_id
 JOIN public.warehouse_locations s ON s.id=r.source_id
 JOIN public.warehouse_locations d ON d.id=r.destination_id
 WHERE public.can_read_inter_site_stock(r.source_id,r.destination_id)
 ORDER BY r.requested_at DESC,r.id DESC;
$$;

REVOKE ALL ON FUNCTION public.request_inter_site_stock(uuid,uuid,uuid,uuid,integer,text),
 public.decide_inter_site_stock(uuid,boolean,text),public.ship_inter_site_stock(uuid,integer),
 public.receive_inter_site_stock(uuid,integer,text),public.list_inter_site_stock_requests()
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.request_inter_site_stock(uuid,uuid,uuid,uuid,integer,text),
 public.decide_inter_site_stock(uuid,boolean,text),public.ship_inter_site_stock(uuid,integer),
 public.receive_inter_site_stock(uuid,integer,text),public.list_inter_site_stock_requests() TO authenticated;

CREATE FUNCTION public.list_inter_site_stock_sites()
RETURNS TABLE(id uuid,name text,is_destination boolean,site_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT w.id,w.name,public.is_stock_site_operator(auth.uid(),w.id),coalesce(w.kitchen_site_warehouse_id,w.id)
 FROM public.warehouse_locations w
 WHERE w.is_active AND EXISTS(SELECT FROM public.warehouse_locations a
   WHERE a.is_active AND public.is_stock_site_operator(auth.uid(),a.id))
 ORDER BY w.name,w.id;
$$;
REVOKE ALL ON FUNCTION public.list_inter_site_stock_sites() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_inter_site_stock_sites() TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
