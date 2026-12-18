CREATE TABLE public.cod_cash_sessions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 cash_register_id uuid NOT NULL REFERENCES public.cash_registers(id),
 warehouse_id uuid NOT NULL REFERENCES public.warehouse_locations(id),
 driver_id uuid NOT NULL REFERENCES public.user_profiles(id),
 currency text NOT NULL CHECK (currency IN ('CDF','USD')),
 session_date date NOT NULL DEFAULT public.daily_control_day(),
 status text NOT NULL DEFAULT 'open' CHECK(status IN ('open','pending_approval','awaiting_handoff','handed_over','disputed')),
 opening_amount numeric(18,2) NOT NULL DEFAULT 0,
 declared_amount numeric(18,2),
 declared_notes jsonb,
 declared_at timestamptz,
 approved_by uuid REFERENCES public.user_profiles(id),
 approved_at timestamptz,
 destination_register_id uuid REFERENCES public.cash_registers(id),
 received_amount numeric(18,2),
 received_notes jsonb,
 received_by uuid REFERENCES public.user_profiles(id),
 received_at timestamptz,
 dispute_reason text,
 source_posting_id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 destination_posting_id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 UNIQUE(cash_register_id,session_date)
);
CREATE UNIQUE INDEX cod_cash_one_unfinished_session ON public.cod_cash_sessions(cash_register_id)
 WHERE status<>'handed_over';
ALTER TABLE public.cod_cash_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.cod_cash_sessions FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.cod_cash_sessions TO authenticated;
CREATE POLICY cod_cash_sessions_read ON public.cod_cash_sessions FOR SELECT TO authenticated USING(
 public.daily_control_has_role('admin','manager','comptable')
 OR (driver_id=auth.uid() AND public.daily_control_has_role('delivery_agent'))
 OR (public.daily_control_has_role('cashier') AND status IN ('awaiting_handoff','handed_over','disputed')
   AND EXISTS(SELECT FROM public.user_warehouses w WHERE w.user_id=auth.uid() AND w.warehouse_id=cod_cash_sessions.warehouse_id)));

CREATE FUNCTION public.accept_cod_delivery(p_delivery_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE mission public.deliveries; route public.delivery_routes; invoice public.invoices;
 depot uuid; register_id uuid; session_id uuid;
BEGIN
 IF NOT public.daily_control_has_role('delivery_agent') THEN
   RAISE EXCEPTION 'Acceptation COD réservée au livreur affecté' USING ERRCODE='42501';
 END IF;
 SELECT * INTO mission FROM public.deliveries WHERE id=p_delivery_id FOR UPDATE;
 SELECT * INTO route FROM public.delivery_routes WHERE id=mission.route_id;
 SELECT coalesce(mission.warehouse_id,o.warehouse_id) INTO depot FROM public.sales_orders o WHERE o.id=mission.order_id;
 IF mission.id IS NULL OR route.driver_id IS DISTINCT FROM auth.uid() OR depot IS NULL
   OR NOT public.can_access_warehouse(depot) OR mission.status NOT IN ('pending','in_transit') THEN
   RAISE EXCEPTION 'Mission COD hors périmètre' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT invoice FROM public.invoices WHERE order_id=mission.order_id;
 IF public.delivery_cash_due(invoice)<=0 THEN RAISE EXCEPTION 'Aucun encaissement COD attendu' USING ERRCODE='22023'; END IF;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id,delivery_driver_id)
 VALUES('Caisse livraison '||left(auth.uid()::text,8)||' · '||invoice.currency,
  invoice.currency,0,0,true,depot,auth.uid())
 ON CONFLICT(delivery_driver_id,warehouse_id,currency) DO NOTHING;
 SELECT id INTO STRICT register_id FROM public.cash_registers
 WHERE delivery_driver_id=auth.uid() AND warehouse_id=depot AND currency=invoice.currency AND is_active FOR UPDATE;
 SELECT id INTO session_id FROM public.cod_cash_sessions
 WHERE cash_register_id=register_id AND session_date=public.daily_control_day() AND status='open';
 IF session_id IS NULL THEN
   IF EXISTS(SELECT FROM public.cod_cash_sessions WHERE cash_register_id=register_id AND
      (status<>'handed_over' OR session_date=public.daily_control_day())) THEN
    RAISE EXCEPTION 'Terminez la remise COD en cours avant de démarrer une nouvelle tournée' USING ERRCODE='55000';
   END IF;
   IF EXISTS(SELECT FROM public.cash_registers WHERE id=register_id AND current_balance<>0) THEN
    RAISE EXCEPTION 'La caisse COD doit être rapprochée avant ouverture' USING ERRCODE='55000';
   END IF;
   INSERT INTO public.cod_cash_sessions(cash_register_id,warehouse_id,driver_id,currency)
   VALUES(register_id,depot,auth.uid(),invoice.currency) RETURNING id INTO session_id;
 END IF;
 UPDATE public.deliveries SET status='in_transit' WHERE id=p_delivery_id AND status='pending';
 RETURN session_id;
END
$$;

-- Ordinary POS sessions and COD sessions use the same low level cash guards.
CREATE OR REPLACE FUNCTION public.require_daily_control_open(p_kind text,p_site uuid,p_cash uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE context_resource uuid:=coalesce(p_cash,p_site);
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
 ) THEN RAISE EXCEPTION 'Ouverture journalière approuvée requise' USING ERRCODE='55000'; END IF;
END
$$;

CREATE FUNCTION public.submit_cod_cash_closing(p_id uuid,p_notes jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.cod_cash_sessions; amount numeric;
BEGIN
 SELECT * INTO s FROM public.cod_cash_sessions WHERE id=p_id;
 IF s.id IS NULL OR s.driver_id<>auth.uid() OR NOT public.daily_control_has_role('delivery_agent') THEN
   RAISE EXCEPTION 'Clôture COD hors périmètre' USING ERRCODE='42501';
 END IF;
 PERFORM FROM public.cash_registers c WHERE c.id=s.cash_register_id FOR UPDATE;
 SELECT * INTO STRICT s FROM public.cod_cash_sessions WHERE id=p_id FOR UPDATE;
 amount:=public.daily_control_counted_cash(p_notes);
 IF s.status='pending_approval' AND s.declared_notes=p_notes THEN RETURN; END IF;
 IF s.status<>'open' THEN RAISE EXCEPTION 'Session COD non ouverte' USING ERRCODE='55000'; END IF;
 UPDATE public.cod_cash_sessions SET status='pending_approval',declared_amount=amount,
   declared_notes=p_notes,declared_at=clock_timestamp() WHERE id=p_id;
END
$$;

CREATE FUNCTION public.approve_cod_cash_closing(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.cod_cash_sessions;
BEGIN
 IF NOT public.daily_control_has_role('comptable') THEN
  RAISE EXCEPTION 'Approbation COD réservée au Comptable' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT s FROM public.cod_cash_sessions WHERE id=p_id FOR UPDATE;
 IF s.status='awaiting_handoff' THEN RETURN; END IF;
 IF s.status<>'pending_approval' THEN RAISE EXCEPTION 'Clôture COD non soumise' USING ERRCODE='55000'; END IF;
 UPDATE public.cod_cash_sessions SET status='awaiting_handoff',approved_by=auth.uid(),approved_at=clock_timestamp() WHERE id=p_id;
END
$$;

CREATE FUNCTION public.receive_cod_cash(p_id uuid,p_destination uuid,p_notes jsonb,p_dispute text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE s public.cod_cash_sessions; dst public.cash_registers; amount numeric; book numeric;
BEGIN
 SELECT * INTO s FROM public.cod_cash_sessions WHERE id=p_id;
 IF s.id IS NULL OR NOT public.daily_control_has_role('cashier') OR NOT EXISTS(
   SELECT FROM public.user_warehouses w WHERE w.user_id=auth.uid() AND w.warehouse_id=s.warehouse_id
 ) THEN RAISE EXCEPTION 'Remise COD hors périmètre' USING ERRCODE='42501'; END IF;
 PERFORM FROM public.cash_registers c WHERE c.id IN (s.cash_register_id,p_destination) ORDER BY c.id FOR UPDATE;
 SELECT * INTO STRICT s FROM public.cod_cash_sessions WHERE id=p_id FOR UPDATE;
 amount:=public.daily_control_counted_cash(p_notes);
 IF s.status='handed_over' AND s.destination_register_id=p_destination AND s.received_notes=p_notes
  AND s.received_by=auth.uid() THEN RETURN; END IF;
 IF s.status<>'awaiting_handoff' THEN RAISE EXCEPTION 'Remise COD non approuvée ou déjà traitée' USING ERRCODE='55000'; END IF;
 SELECT * INTO dst FROM public.cash_registers WHERE id=p_destination AND is_active
  AND warehouse_id=s.warehouse_id AND currency=s.currency AND delivery_driver_id IS NULL;
 IF dst.id IS NULL THEN RAISE EXCEPTION 'Caisse destinataire hors périmètre' USING ERRCODE='42501'; END IF;
 SELECT current_balance INTO STRICT book FROM public.cash_registers WHERE id=s.cash_register_id;
 IF amount<>s.declared_amount OR amount<>book OR NULLIF(btrim(p_dispute),'') IS NOT NULL THEN
   IF NULLIF(btrim(p_dispute),'') IS NULL THEN RAISE EXCEPTION 'Motif du litige obligatoire' USING ERRCODE='22023'; END IF;
   UPDATE public.cod_cash_sessions SET status='disputed',destination_register_id=dst.id,
    received_amount=amount,received_notes=p_notes,received_by=auth.uid(),received_at=clock_timestamp(),
    dispute_reason=btrim(p_dispute) WHERE id=p_id;
   RETURN;
 END IF;
 PERFORM public.require_daily_control_open('cash',s.warehouse_id,dst.id);
 IF amount>0 THEN
   INSERT INTO public.daily_close_write_context VALUES(pg_current_xact_id(),auth.uid(),'cash',s.cash_register_id);
   PERFORM public.post_operational_treasury('cod_handoff_out',s.source_posting_id,s.id,'cash',
       s.cash_register_id,s.currency,-amount);
   PERFORM public.post_operational_treasury('cod_handoff_in',s.destination_posting_id,s.id,'cash',
       dst.id,s.currency,amount);
   DELETE FROM public.daily_close_write_context
     WHERE transaction_id=pg_current_xact_id() AND actor_id=auth.uid() AND kind='cash' AND resource_id=s.cash_register_id;
 END IF;
 UPDATE public.cod_cash_sessions SET status='handed_over',destination_register_id=dst.id,
  received_amount=amount,received_notes=p_notes,received_by=auth.uid(),received_at=clock_timestamp() WHERE id=p_id;
END
$$;

CREATE FUNCTION public.list_cod_cash_alerts(p_hours integer DEFAULT 4)
RETURNS SETOF public.cod_cash_sessions LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.daily_control_has_role('manager','admin','comptable') THEN
   RAISE EXCEPTION 'Alertes COD hors périmètre' USING ERRCODE='42501';
 END IF;
 IF p_hours IS NULL OR p_hours NOT BETWEEN 1 AND 48 THEN
   RAISE EXCEPTION 'Délai d’alerte invalide' USING ERRCODE='22023';
 END IF;
 RETURN QUERY SELECT s.* FROM public.cod_cash_sessions s WHERE s.status='disputed'
   OR (s.status='awaiting_handoff' AND s.approved_at<=now()-make_interval(hours=>p_hours))
   ORDER BY s.approved_at,s.id;
END
$$;

CREATE FUNCTION public.journal_cod_handoff()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.status=OLD.status OR NEW.status NOT IN ('awaiting_handoff','handed_over','disputed') THEN RETURN NEW; END IF;
 INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
 direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
 VALUES(clock_timestamp(),'remise_cash_cod_caissier',NEW.id::text,coalesce(NEW.received_amount,NEW.declared_amount),
  NEW.currency,'internal',NEW.warehouse_id,(SELECT w.name FROM public.warehouse_locations w WHERE w.id=NEW.warehouse_id),
  auth.uid(),(SELECT u.full_name FROM public.user_profiles u WHERE u.id=auth.uid()),'cod_cash_sessions',NEW.id,NEW.status,
  'Remise COD · '||NEW.status,jsonb_strip_nulls(jsonb_build_object('livreur',NEW.driver_id,'caissier',NEW.received_by,
    'approbateur',NEW.approved_by,'billetage',coalesce(NEW.received_notes,NEW.declared_notes),'motif',NEW.dispute_reason)));
 RETURN NEW;
END
$$;
CREATE TRIGGER journal_cod_handoff AFTER UPDATE OF status ON public.cod_cash_sessions
 FOR EACH ROW EXECUTE FUNCTION public.journal_cod_handoff();

REVOKE ALL ON FUNCTION public.accept_cod_delivery(uuid),public.submit_cod_cash_closing(uuid,jsonb),
 public.approve_cod_cash_closing(uuid),public.receive_cod_cash(uuid,uuid,jsonb,text),
 public.list_cod_cash_alerts(integer),public.journal_cod_handoff() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.accept_cod_delivery(uuid),public.submit_cod_cash_closing(uuid,jsonb),
 public.approve_cod_cash_closing(uuid),public.receive_cod_cash(uuid,uuid,jsonb,text),
 public.list_cod_cash_alerts(integer) TO authenticated;

ALTER TABLE public.cash_movements
 ADD COLUMN cod_cash_session_id uuid REFERENCES public.cod_cash_sessions(id),
 ADD COLUMN vault_outflow_id uuid REFERENCES public.central_vault_outflows(id);
ALTER TABLE public.bank_transactions ADD COLUMN vault_outflow_id uuid REFERENCES public.central_vault_outflows(id);

CREATE FUNCTION public.capture_new_cash_operation_reference()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE category text; source_id_text text; operation_reference uuid;
BEGIN
 IF TG_TABLE_NAME='cash_movements' THEN
   category:=NEW.related_entity_type;
   source_id_text:=NEW.related_entity_id::text;
 ELSE
   category:=NEW.description;
   source_id_text:=NEW.reference;
 END IF;
 IF category IN ('cod_handoff_out','cod_handoff_in','vault_transfer_cash_in','vault_transfer_bank_in') THEN
   SELECT p.operation_id INTO STRICT operation_reference FROM public.operational_treasury_postings p
     WHERE p.source_type=category AND p.source_id=source_id_text::uuid;
   IF category IN ('cod_handoff_out','cod_handoff_in') THEN
     NEW.cod_cash_session_id:=operation_reference;
   ELSE
     NEW.vault_outflow_id:=operation_reference;
   END IF;
 ELSIF NEW.vault_outflow_id IS NOT NULL THEN
   RAISE EXCEPTION 'Référence de sortie du coffre non autorisée' USING ERRCODE='22023';
 END IF;
 IF TG_TABLE_NAME='cash_movements' THEN
   IF NEW.cod_cash_session_id IS NOT NULL AND coalesce(category,'') NOT IN ('cod_handoff_out','cod_handoff_in') THEN
     RAISE EXCEPTION 'Référence de remise COD non autorisée' USING ERRCODE='22023';
   END IF;
 END IF;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_new_cash_operation_reference() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_new_cash_operation_reference BEFORE INSERT ON public.cash_movements
 FOR EACH ROW EXECUTE FUNCTION public.capture_new_cash_operation_reference();
CREATE TRIGGER capture_new_cash_operation_reference BEFORE INSERT ON public.bank_transactions
 FOR EACH ROW EXECUTE FUNCTION public.capture_new_cash_operation_reference();
