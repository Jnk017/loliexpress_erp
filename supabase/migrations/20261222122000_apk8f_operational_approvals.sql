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

NOTIFY pgrst, 'reload schema';
COMMIT;
