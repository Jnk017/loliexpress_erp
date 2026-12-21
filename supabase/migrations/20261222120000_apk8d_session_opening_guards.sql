BEGIN;

CREATE FUNCTION public.check_cash_opening_count()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
 IF NEW.opening_theoretical > 0 AND NEW.opening_amount = 0 THEN
   RAISE EXCEPTION 'Une ouverture à zéro est interdite lorsque le solde théorique est positif.'
     USING ERRCODE = '22023';
 END IF;
 RETURN NEW;
END
$$;

CREATE TRIGGER check_cash_opening_count
BEFORE INSERT OR UPDATE OF opening_theoretical, opening_amount
ON public.daily_control_cash_lines
FOR EACH ROW EXECUTE FUNCTION public.check_cash_opening_count();

CREATE FUNCTION public.check_cash_opening_approval()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
 IF OLD.status = 'pending_opening_approval' AND NEW.status = 'open'
    AND NEW.kind = 'cash' AND EXISTS (
      SELECT FROM public.daily_control_cash_lines l
      WHERE l.session_id = NEW.id
        AND l.opening_theoretical > 0 AND l.opening_amount = 0
    ) THEN
   RAISE EXCEPTION 'Rejetez le comptage à zéro et demandez un nouveau comptage de la caisse.'
     USING ERRCODE = '22023';
 END IF;
 RETURN NEW;
END
$$;

CREATE TRIGGER check_cash_opening_approval
BEFORE UPDATE OF status ON public.daily_control_sessions
FOR EACH ROW EXECUTE FUNCTION public.check_cash_opening_approval();

REVOKE ALL ON FUNCTION public.check_cash_opening_count(),
 public.check_cash_opening_approval() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.list_daily_stock_count(p_site uuid)
RETURNS TABLE(id uuid,product_id uuid,quantity integer,products jsonb,unit_cost_cdf numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.daily_control_has_role('warehouse_staff')
    OR NOT public.can_access_warehouse(p_site)
    OR NOT EXISTS (
      SELECT FROM public.warehouse_locations w WHERE w.id=p_site AND w.is_active
    ) THEN
   RAISE EXCEPTION 'Comptage hors périmètre' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT s.id,s.product_id,s.quantity,
   jsonb_build_object('name',p.name,'unit_of_measure',p.unit_of_measure),
   CASE WHEN v.quantity=s.quantity AND v.quantity>0 THEN v.value_cdf/v.quantity END
 FROM public.inventory_stock s
 JOIN public.products p ON p.id=s.product_id
 LEFT JOIN public.inventory_valuations v ON v.stock_id=s.id
 WHERE s.warehouse_id=p_site
 ORDER BY s.id;
END
$$;

CREATE FUNCTION public.check_cashier_sales_order_session()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.sales_rep_id = auth.uid() AND public.daily_control_has_role('cashier')
    AND NOT EXISTS (
      SELECT FROM public.cash_registers c
      JOIN public.daily_control_cash_lines l ON l.cash_register_id=c.id
      JOIN public.daily_control_sessions s ON s.id=l.session_id
      WHERE c.warehouse_id=NEW.warehouse_id AND c.currency=NEW.currency
        AND c.is_active AND c.delivery_driver_id IS NULL
        AND s.kind='cash' AND s.warehouse_id=NEW.warehouse_id
        AND s.session_date=public.daily_control_day() AND s.status='open'
    ) THEN
   RAISE EXCEPTION 'Ouvrez et faites approuver une caisse % pour ce site avant de créer la vente.',
     NEW.currency USING ERRCODE='55000';
 END IF;
 RETURN NULL;
END
$$;

CREATE TRIGGER check_cashier_sales_order_session
AFTER INSERT ON public.sales_orders
FOR EACH ROW EXECUTE FUNCTION public.check_cashier_sales_order_session();

REVOKE ALL ON FUNCTION public.check_cashier_sales_order_session()
 FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.require_daily_control_open(p_kind text,p_site uuid,p_cash uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE context_resource uuid:=coalesce(p_cash,p_site);
        drawer_label text;
        drawer_status text;
BEGIN
 IF EXISTS(SELECT FROM public.daily_close_write_context x
    WHERE x.transaction_id=pg_current_xact_id() AND x.actor_id=auth.uid()
      AND x.kind=p_kind AND x.resource_id=context_resource) THEN RETURN; END IF;
 IF p_kind='cash' AND EXISTS(SELECT FROM public.cash_registers c WHERE c.id=p_cash AND c.delivery_driver_id IS NOT NULL) THEN
   IF EXISTS(SELECT FROM public.cod_cash_sessions s WHERE s.cash_register_id=p_cash AND s.warehouse_id=p_site
       AND s.driver_id=auth.uid() AND s.status='open' AND s.session_date=public.daily_control_day())
   THEN RETURN; END IF;
   RAISE EXCEPTION 'Session COD ouverte requise pour le livreur' USING ERRCODE='55000';
 END IF;
 IF NOT EXISTS (
   SELECT FROM public.daily_control_sessions s WHERE s.kind=p_kind AND s.warehouse_id=p_site
      AND s.session_date=public.daily_control_day() AND s.status='open'
      AND (p_kind<>'cash' OR EXISTS(SELECT FROM public.daily_control_cash_lines l
          WHERE l.session_id=s.id AND l.cash_register_id=p_cash))
 ) THEN
   IF p_kind='cash' THEN
     SELECT concat_ws(' · ', w.name, nullif(c.name,w.name), c.currency)
     INTO drawer_label
     FROM public.cash_registers c
     LEFT JOIN public.warehouse_locations w ON w.id=c.warehouse_id
     WHERE c.id=p_cash;
     SELECT s.status INTO drawer_status
     FROM public.daily_control_sessions s
     JOIN public.daily_control_cash_lines l ON l.session_id=s.id
     WHERE l.cash_register_id=p_cash AND s.session_date=public.daily_control_day()
     ORDER BY s.created_at DESC LIMIT 1;
     RAISE EXCEPTION '% : %', coalesce(drawer_label,'Caisse introuvable'),
       CASE drawer_status
         WHEN 'pending_opening_approval' THEN 'ouverture en attente d’approbation'
         WHEN 'pending_closing_approval' THEN 'clôture en attente d’approbation'
         WHEN 'closed' THEN 'clôturée aujourd’hui'
         WHEN 'rejected' THEN 'ouverture rejetée'
         ELSE 'aucune ouverture approuvée aujourd’hui'
       END USING ERRCODE='55000';
   END IF;
   RAISE EXCEPTION 'Ouverture journalière approuvée requise' USING ERRCODE='55000';
 END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.list_stock_count_responsibles(p_site uuid)
RETURNS TABLE(id uuid,full_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT p.id,p.full_name::text
 FROM public.user_profiles p
 JOIN public.warehouse_locations target ON target.id=p_site AND target.is_active
 WHERE p.is_active
   AND public.has_rbac_permission('stock.manage') AND public.can_access_warehouse(p_site)
   AND EXISTS (
     SELECT FROM public.user_warehouses a WHERE a.user_id=p.id AND
       (a.warehouse_id=target.id OR
        (target.stock_purpose='kitchen' AND a.warehouse_id=target.kitchen_site_warehouse_id))
   )
 ORDER BY p.full_name,p.id;
$$;

CREATE FUNCTION public.submit_stock_session_count(
 p_id uuid,p_site uuid,p_opening boolean,p_counts jsonb,p_reason text,p_responsible uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE current_session public.daily_control_sessions;
BEGIN
 IF p_opening IS NULL OR NOT public.daily_control_has_role('warehouse_staff')
    OR NOT public.can_access_warehouse(p_site) THEN
   RAISE EXCEPTION 'Comptage hors périmètre' USING ERRCODE='42501';
 END IF;
 PERFORM FROM public.warehouse_locations w WHERE w.id=p_site AND w.is_active FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Entrepôt actif requis' USING ERRCODE='22023'; END IF;
 IF p_responsible IS NOT NULL AND NOT EXISTS (
   SELECT FROM public.list_stock_count_responsibles(p_site) r WHERE r.id=p_responsible
 ) THEN RAISE EXCEPTION 'Sélectionnez un responsable du site' USING ERRCODE='22023'; END IF;
 IF p_opening THEN
   PERFORM public.submit_daily_control_opening(p_id,'stock',p_site,p_counts,p_reason);
   SELECT * INTO STRICT current_session FROM public.daily_control_sessions WHERE id=p_id;
   IF EXISTS (SELECT FROM public.daily_control_stock_lines l
      WHERE l.session_id=p_id AND l.opening_quantity<>l.opening_theoretical)
      AND p_responsible IS NULL THEN
     RAISE EXCEPTION 'Responsable du site obligatoire en cas d’écart' USING ERRCODE='22023';
   END IF;
   IF current_session.opening_responsible_id IS NOT NULL
      AND current_session.opening_responsible_id IS DISTINCT FROM p_responsible THEN
     RAISE EXCEPTION 'Référence déjà utilisée' USING ERRCODE='22023';
   END IF;
   IF current_session.status='pending_opening_approval' AND p_responsible IS NOT NULL THEN
     UPDATE public.daily_control_sessions SET opening_responsible_id=p_responsible WHERE id=p_id;
   END IF;
 ELSE
   SELECT * INTO current_session FROM public.daily_control_sessions WHERE id=p_id FOR UPDATE;
   IF current_session.id IS NULL OR current_session.kind<>'stock'
      OR current_session.warehouse_id<>p_site OR current_session.initiated_by<>auth.uid() THEN
     RAISE EXCEPTION 'Clôture hors périmètre' USING ERRCODE='42501';
   END IF;
   IF current_session.status='open' THEN
     UPDATE public.daily_control_sessions SET variance_responsible_id=p_responsible WHERE id=p_id;
   ELSIF current_session.status='pending_closing_approval'
      AND current_session.variance_responsible_id IS DISTINCT FROM p_responsible THEN
     RAISE EXCEPTION 'Clôture déjà soumise' USING ERRCODE='22023';
   END IF;
   PERFORM public.submit_daily_control_closing_internal(p_id,p_counts,p_reason);
 END IF;
END
$$;
REVOKE ALL ON FUNCTION public.submit_stock_session_count(uuid,uuid,boolean,jsonb,text,uuid)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.submit_stock_session_count(uuid,uuid,boolean,jsonb,text,uuid)
 TO authenticated;

CREATE FUNCTION public.check_stock_session_responsible()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF NEW.kind='stock' AND (
   (OLD.status='pending_opening_approval' AND NEW.status='open'
    AND NEW.opening_responsible_id IS NULL AND EXISTS (
     SELECT FROM public.daily_control_stock_lines l
     WHERE l.session_id=NEW.id AND l.opening_theoretical<>l.opening_quantity
   )) OR
   (OLD.status='open' AND NEW.status='pending_closing_approval'
    AND NEW.variance_responsible_id IS NULL AND EXISTS (
     SELECT FROM public.daily_control_stock_lines l
     WHERE l.session_id=NEW.id AND l.variance<>0
   ))
 ) THEN
   RAISE EXCEPTION 'Responsable du site obligatoire en cas d’écart' USING ERRCODE='22023';
 END IF;
 RETURN NEW;
END
$$;
CREATE TRIGGER check_stock_session_responsible
BEFORE UPDATE OF status ON public.daily_control_sessions
FOR EACH ROW EXECUTE FUNCTION public.check_stock_session_responsible();
REVOKE ALL ON FUNCTION public.check_stock_session_responsible() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.require_cash_available(p_register uuid,p_amount numeric)
RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE c public.cash_registers; register_label text;
BEGIN
 SELECT * INTO c FROM public.cash_registers WHERE id=p_register;
 SELECT concat_ws(' · ',w.name,nullif(c.name,w.name),c.currency)
 INTO register_label FROM public.warehouse_locations w WHERE w.id=c.warehouse_id;
 IF c.id IS NULL OR NOT c.is_active THEN
   RAISE EXCEPTION '% : caisse inactive ou introuvable',
     coalesce(register_label,'Caisse') USING ERRCODE='55000';
 END IF;
 PERFORM public.require_daily_control_open('cash',c.warehouse_id,c.id);
 IF c.current_balance-public.daily_cash_reserved(c.id)<p_amount THEN
   RAISE EXCEPTION '% : solde disponible insuffisant',register_label USING ERRCODE='55000';
 END IF;
END
$$;
REVOKE ALL ON FUNCTION public.require_cash_available(uuid,numeric) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.approve_forex_cash_request(p_id uuid,p_usd_register uuid,p_cdf_register uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE request public.forex_cash_requests;
BEGIN
  SELECT * INTO request FROM public.forex_cash_requests WHERE id=p_id FOR UPDATE;
  IF NOT FOUND OR NOT public.can_review_forex_request(request.warehouse_id) THEN
    RAISE EXCEPTION 'Approbation de change refusée' USING ERRCODE='42501';
  END IF;
  IF request.rejected_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cette demande a déjà été rejetée' USING ERRCODE='22023';
  END IF;
  IF request.warehouse_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.cash_registers u JOIN public.cash_registers c ON c.warehouse_id=u.warehouse_id
    WHERE u.id=p_usd_register AND c.id=p_cdf_register AND u.warehouse_id=request.warehouse_id
  ) THEN
    RAISE EXCEPTION 'Sélectionnez les caisses du site de la demande' USING ERRCODE='22023';
  END IF;
  IF request.executed_at IS NULL THEN
    -- Match the write RPC lock order, USD before CDF.
    PERFORM FROM public.cash_registers WHERE id=p_usd_register FOR UPDATE;
    PERFORM FROM public.cash_registers WHERE id=p_cdf_register FOR UPDATE;
    PERFORM public.require_cash_available(p_usd_register,
      CASE WHEN request.buy_usd THEN 0 ELSE request.usd_amount END);
    PERFORM public.require_cash_available(p_cdf_register,
      CASE WHEN request.buy_usd THEN request.cdf_amount ELSE 0 END);
  END IF;
  PERFORM public.execute_approved_forex_request(p_id,p_usd_register,p_cdf_register);
END;
$$;

CREATE OR REPLACE FUNCTION public.review_daily_cash_transfer(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers;
 usd_source public.treasury_usd_cost_basis;
 usd_dest public.treasury_usd_cost_basis;
 dest_kind text; dest_id uuid; dest_before numeric; source_before numeric; carried_cost numeric;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR NOT (CASE WHEN t.kind='inter_sites' THEN public.daily_control_has_role('manager','admin')
            ELSE public.daily_control_has_role('comptable') END) THEN
   RAISE EXCEPTION 'Approbation hors périmètre' USING ERRCODE='42501';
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
 PERFORM public.require_cash_available(t.source_id,t.amount);
 IF t.kind='inter_sites' THEN
   PERFORM public.require_cash_available(t.destination_cash_id,0);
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
