BEGIN;

ALTER TABLE public.daily_cash_transfers ADD COLUMN received_cash_notes jsonb;

-- Preserve the approver as author and expose the cash posting to the
-- cashiers assigned to the drawer's site.
CREATE FUNCTION public.can_read_inter_site_cash_event(p_transfer uuid,p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT public.daily_control_has_role('cashier')
 AND EXISTS (SELECT FROM public.user_profiles p WHERE p.id=auth.uid()
    AND p.is_active AND NOT coalesce(p.must_change_password,false))
 AND EXISTS (SELECT FROM public.user_warehouses u WHERE u.user_id=auth.uid() AND u.warehouse_id=p_site)
 AND EXISTS (
   SELECT FROM public.daily_cash_transfers t WHERE t.id=p_transfer AND t.kind='inter_sites'
     AND t.status IN ('approved','received','disputed') AND p_site IN (t.source_site,t.destination_site)
 )
$$;
REVOKE ALL ON FUNCTION public.can_read_inter_site_cash_event(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_read_inter_site_cash_event(uuid,uuid) TO authenticated;
CREATE POLICY operation_journal_inter_site_cashiers ON public.operation_journal
FOR SELECT TO authenticated USING (
 operation_type='transfert_inter_sites' AND source_table='daily_cash_transfers'
 AND (event LIKE 'approved:%' OR event LIKE 'received:%' OR event LIKE 'disputed:%')
 AND public.can_read_inter_site_cash_event(source_id,warehouse_id)
);

CREATE FUNCTION public.notify_inter_site_cash_receipt()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF OLD.status IS NOT DISTINCT FROM NEW.status OR NEW.kind<>'inter_sites' OR NEW.status<>'approved' THEN
  RETURN NEW;
 END IF;
 INSERT INTO public.notification_queue(notification_type,recipient_id,recipient_email,channel,subject,
   message,related_entity_type,related_entity_id)
 SELECT 'change_request',u.id,coalesce(u.email,''),'push','Transfert de caisse à recevoir',
   'Confirmez la réception dans À traiter pour rendre les fonds disponibles.',
   'daily_cash_transfers',NEW.id
 FROM auth.users u JOIN public.user_profiles p ON p.id=u.id
 WHERE p.is_active AND NOT coalesce(p.must_change_password,false)
   AND EXISTS (SELECT FROM public.user_roles r WHERE r.user_id=u.id AND r.role_code='cashier')
   AND EXISTS (SELECT FROM public.user_warehouses w WHERE w.user_id=u.id AND w.warehouse_id=NEW.destination_site);
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.notify_inter_site_cash_receipt() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER notify_inter_site_cash_receipt AFTER UPDATE OF status ON public.daily_cash_transfers
FOR EACH ROW EXECUTE FUNCTION public.notify_inter_site_cash_receipt();

CREATE FUNCTION public.list_cash_transfers_to_receive()
RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT t.id FROM public.daily_cash_transfers t
 WHERE t.kind='inter_sites' AND t.status='approved'
  AND public.can_read_inter_site_cash_event(t.id,t.destination_site)
$$;
REVOKE ALL ON FUNCTION public.list_cash_transfers_to_receive() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_cash_transfers_to_receive() TO authenticated;

CREATE OR REPLACE FUNCTION public.journal_daily_cash_transfer()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE site uuid; actor uuid; category text; approved_inter_site boolean;
BEGIN
 IF TG_OP='UPDATE' AND NEW.status=OLD.status THEN RETURN NEW; END IF;
 category:=CASE NEW.kind WHEN 'inter_sites' THEN 'transfert_inter_sites' ELSE 'transfert_coffre_banque' END;
 actor:=auth.uid();
 approved_inter_site:=NEW.kind='inter_sites' AND NEW.status='approved';
 FOREACH site IN ARRAY ARRAY[NEW.source_site,NEW.destination_site] LOOP
   IF site IS NULL THEN CONTINUE; END IF;
   INSERT INTO public.operation_journal(operation_date,operation_type,reference_document,amount,currency,
    direction,warehouse_id,warehouse_name,actor_user_id,actor_name,source_table,source_id,event,impact_summary,metadata)
   VALUES(now(),category,NEW.id::text,NEW.amount,NEW.currency,
    CASE WHEN approved_inter_site THEN CASE WHEN site=NEW.source_site THEN 'out' ELSE 'in' END ELSE 'internal' END,site,
    (SELECT w.name FROM public.warehouse_locations w WHERE w.id=site),actor,
    (SELECT p.full_name FROM public.user_profiles p WHERE p.id=actor),'daily_cash_transfers',NEW.id,
    NEW.status||':'||site::text,
    CASE WHEN approved_inter_site AND site=NEW.source_site THEN 'Débit caisse source · transfert en attente de réception'
         WHEN approved_inter_site THEN 'Crédit caisse destinataire · fonds réservés'
         WHEN NEW.status='received' THEN 'Réception confirmée · fonds disponibles'
         ELSE 'Transfert de trésorerie · '||NEW.status END,
    jsonb_strip_nulls(jsonb_build_object('initiateur',NEW.initiated_by,'approbateur',NEW.approved_by,
      'destinataire',NEW.received_by,'montant_recu',NEW.received_amount,'motif',NEW.reason,'statut',NEW.status,
      'site_source',NEW.source_site,'site_destination',NEW.destination_site,
      'caisse_source',NEW.source_id,'caisse_destination',NEW.destination_cash_id,
      'billetage_source',NEW.cash_notes,'billetage_recu',NEW.received_cash_notes)));
 END LOOP;
 RETURN NEW;
END
$$;

-- Repair the classification of transfers booked before this migration.
UPDATE public.operation_journal j SET
 direction=CASE WHEN j.warehouse_id=t.source_site THEN 'out' ELSE 'in' END,
 impact_summary=CASE WHEN j.warehouse_id=t.source_site THEN 'Débit caisse source · transfert inter-sites'
  ELSE 'Crédit caisse destinataire · transfert inter-sites' END,
 metadata=j.metadata||jsonb_build_object('site_source',t.source_site,'site_destination',t.destination_site,
   'caisse_source',t.source_id,'caisse_destination',t.destination_cash_id,'statut',t.status)
FROM public.daily_cash_transfers t
WHERE j.source_id=t.id AND j.source_table='daily_cash_transfers'
 AND j.operation_type='transfert_inter_sites' AND j.direction='internal'
 AND j.event='approved:'||j.warehouse_id::text
 AND j.warehouse_id IN (t.source_site,t.destination_site);

-- Separate physical denominations from the accounting balance. Each balance
-- change is captured, including legacy paths that do not yet supply notes.
CREATE TABLE public.cash_drawer_denomination_state (
 cash_register_id uuid PRIMARY KEY REFERENCES public.cash_registers(id),
 notes jsonb NOT NULL DEFAULT '{}'::jsonb,
 needs_reconciliation boolean NOT NULL DEFAULT true,
 counted_at timestamptz,
 counted_by uuid REFERENCES public.user_profiles(id),
 pending_event uuid
);
CREATE TABLE public.cash_drawer_denomination_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 cash_register_id uuid NOT NULL REFERENCES public.cash_registers(id),
 event_type text NOT NULL CHECK(event_type IN ('balance_change','reconciliation','cash_deposit','documented_movement','inter_site_receipt')),
 operation_id uuid,
 balance_delta numeric(18,2),
 notes jsonb,
 actor_id uuid,
 occurred_at timestamptz NOT NULL DEFAULT now(),
 transaction_id xid8 NOT NULL DEFAULT pg_current_xact_id(),
 prior_verified boolean NOT NULL DEFAULT false,
 UNIQUE(cash_register_id,event_type,operation_id)
);
CREATE INDEX cash_denomination_events_drawer_idx
 ON public.cash_drawer_denomination_events(cash_register_id,occurred_at DESC,id);
ALTER TABLE public.cash_drawer_denomination_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_drawer_denomination_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.cash_drawer_denomination_state,public.cash_drawer_denomination_events
 FROM PUBLIC,anon,authenticated;
INSERT INTO public.cash_drawer_denomination_state(cash_register_id)
 SELECT id FROM public.cash_registers;

-- Preserve historical movements and only the denomination evidence attached
-- to those movements. Every existing drawer starts awaiting a physical count.
INSERT INTO public.cash_drawer_denomination_events(
 cash_register_id,event_type,operation_id,balance_delta,notes,actor_id,occurred_at)
SELECT m.cash_register_id,CASE WHEN evidence.notes IS NULL THEN 'balance_change' ELSE 'documented_movement' END,
 m.id,CASE m.movement_type WHEN 'in' THEN m.amount WHEN 'out' THEN -m.amount END,
 evidence.notes,m.created_by,coalesce(m.created_at,now())
FROM public.cash_movements m
JOIN public.cash_registers c ON c.id=m.cash_register_id
LEFT JOIN public.invoice_cash_denominations i ON m.related_entity_type='customer_payment' AND i.payment_id=m.related_entity_id
LEFT JOIN public.forex_cash_requests f ON m.related_entity_type IN ('forex_usd','forex_cdf') AND f.id=m.related_entity_id
LEFT JOIN public.personnel_cash_handoffs e ON m.related_entity_type='expense' AND e.expense_id=m.related_entity_id
LEFT JOIN public.daily_cash_transfers t ON m.related_entity_type='transfer_cash_out' AND t.source_posting_id=m.related_entity_id
LEFT JOIN public.central_vault_outflows v ON m.related_entity_type='vault_transfer_cash_in' AND v.posting_id=m.related_entity_id
LEFT JOIN public.cod_cash_sessions h ON m.cod_cash_session_id=h.id
CROSS JOIN LATERAL (SELECT coalesce(i.received_notes,
 CASE WHEN m.movement_type='in' THEN f.received_notes ELSE f.given_notes END,e.notes,t.cash_notes,v.cash_notes,
 CASE m.related_entity_type WHEN 'cod_handoff_in' THEN h.received_notes WHEN 'cod_handoff_out' THEN h.declared_notes END
) AS notes) evidence;


CREATE FUNCTION public.mark_cash_drawer_denomination_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE event_id uuid; verified boolean;
BEGIN
 IF TG_OP='UPDATE' AND NEW.current_balance=OLD.current_balance THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN
   SELECT NOT needs_reconciliation INTO verified FROM public.cash_drawer_denomination_state
    WHERE cash_register_id=NEW.id;
   INSERT INTO public.cash_drawer_denomination_events(cash_register_id,event_type,balance_delta,actor_id,prior_verified)
   VALUES(NEW.id,'balance_change',NEW.current_balance-OLD.current_balance,auth.uid(),coalesce(verified,false))
   RETURNING id INTO event_id;
 END IF;
 INSERT INTO public.cash_drawer_denomination_state(cash_register_id,pending_event,needs_reconciliation)
 VALUES(NEW.id,event_id,NOT (TG_OP='INSERT' AND NEW.current_balance=0))
 ON CONFLICT(cash_register_id) DO UPDATE SET needs_reconciliation=true,pending_event=excluded.pending_event;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.mark_cash_drawer_denomination_change() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER mark_cash_drawer_denomination_change AFTER INSERT OR UPDATE OF current_balance ON public.cash_registers
FOR EACH ROW EXECUTE FUNCTION public.mark_cash_drawer_denomination_change();

CREATE FUNCTION public.apply_cash_drawer_count(
 p_register uuid,p_request uuid,p_notes jsonb,p_actor uuid
)
RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE counted jsonb;
BEGIN
 SELECT coalesce(jsonb_object_agg(denomination,quantity),'{}'::jsonb) INTO counted
 FROM (SELECT (denomination*100)::bigint AS denomination,sum(quantity) AS quantity
       FROM jsonb_to_recordset(p_notes) AS item(denomination numeric,quantity integer)
       GROUP BY (denomination*100)::bigint) totals;
 INSERT INTO public.cash_drawer_denomination_events(cash_register_id,event_type,operation_id,notes,actor_id)
 VALUES(p_register,'reconciliation',p_request,p_notes,p_actor);
 UPDATE public.cash_drawer_denomination_state SET notes=counted,needs_reconciliation=false,
  counted_at=now(),counted_by=p_actor,pending_event=NULL WHERE cash_register_id=p_register;
END
$$;
REVOKE ALL ON FUNCTION public.apply_cash_drawer_count(uuid,uuid,jsonb,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.reconcile_drawer_from_session()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE line record; notes jsonb;
BEGIN
 IF OLD.status=NEW.status OR NEW.kind<>'cash' OR NEW.status NOT IN ('open','closed') THEN RETURN NEW; END IF;
 FOR line IN SELECT cash_register_id,opening_notes,closing_notes
    FROM public.daily_control_cash_lines WHERE session_id=NEW.id ORDER BY cash_register_id LOOP
  notes:=CASE NEW.status WHEN 'open' THEN line.opening_notes ELSE line.closing_notes END;
  IF notes IS NOT NULL THEN
    PERFORM public.apply_cash_drawer_count(line.cash_register_id,
      CASE NEW.status WHEN 'open' THEN NEW.id ELSE gen_random_uuid() END,notes,NEW.initiated_by);
  END IF;
 END LOOP;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.reconcile_drawer_from_session() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER reconcile_drawer_from_session AFTER UPDATE OF status ON public.daily_control_sessions
FOR EACH ROW EXECUTE FUNCTION public.reconcile_drawer_from_session();

CREATE FUNCTION public.reconcile_cash_drawer_denominations(p_register uuid,p_request uuid,p_notes jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE drawer public.cash_registers; previous public.cash_drawer_denomination_events;
BEGIN
 SELECT * INTO drawer FROM public.cash_registers WHERE id=p_register AND is_active FOR UPDATE;
 IF drawer.id IS NULL OR p_request IS NULL OR NOT public.daily_control_has_role('cashier')
 OR NOT EXISTS (SELECT FROM public.user_warehouses WHERE user_id=auth.uid() AND warehouse_id=drawer.warehouse_id)
 THEN RAISE EXCEPTION 'Rapprochement du billetage hors périmètre' USING ERRCODE='42501'; END IF;
 SELECT * INTO previous FROM public.cash_drawer_denomination_events
 WHERE cash_register_id=p_register AND event_type='reconciliation' AND operation_id=p_request;
 IF FOUND THEN
  IF previous.notes=p_notes AND previous.actor_id=auth.uid() THEN RETURN; END IF;
  RAISE EXCEPTION 'Référence de comptage déjà utilisée' USING ERRCODE='22023';
 END IF;
 PERFORM public.require_daily_control_open('cash',drawer.warehouse_id,drawer.id);
 IF public.daily_control_counted_cash(p_notes) IS DISTINCT FROM
      drawer.current_balance-public.daily_cash_reserved(drawer.id) THEN
  RAISE EXCEPTION 'Le billetage doit correspondre au solde disponible. Rapprochez l’écart de caisse.' USING ERRCODE='22023';
 END IF;
 PERFORM public.apply_cash_drawer_count(p_register,p_request,p_notes,auth.uid());
END
$$;
REVOKE ALL ON FUNCTION public.reconcile_cash_drawer_denominations(uuid,uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.reconcile_cash_drawer_denominations(uuid,uuid,jsonb) TO authenticated;

CREATE FUNCTION public.remaining_cash_deposit_denominations(p_register uuid,p_notes jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$
DECLARE inventory jsonb; note record; remaining bigint;
BEGIN
 SELECT notes INTO inventory FROM public.cash_drawer_denomination_state
  WHERE cash_register_id=p_register AND NOT needs_reconciliation;
 IF inventory IS NULL THEN
  RAISE EXCEPTION 'Billetage de la caisse à rapprocher avant le dépôt.' USING ERRCODE='55000';
 END IF;
 FOR note IN
   SELECT ((denomination*100)::bigint)::text AS key,sum(quantity) AS quantity,denomination
     FROM jsonb_to_recordset(p_notes) AS entry(denomination numeric,quantity integer)
     GROUP BY denomination
 LOOP
   remaining:=coalesce((inventory->>note.key)::bigint,0)-note.quantity;
   IF remaining<0 THEN
    RAISE EXCEPTION 'Quantité disponible insuffisante pour la coupure de %.',note.denomination USING ERRCODE='22023';
   END IF;
   inventory:=jsonb_set(inventory,ARRAY[note.key],to_jsonb(remaining));
 END LOOP;
 RETURN inventory;
END
$$;
REVOKE ALL ON FUNCTION public.remaining_cash_deposit_denominations(uuid,jsonb) FROM PUBLIC,anon,authenticated;

-- Apply only documentation attached to the latest balance change in this
-- transaction. A later document cannot make an unknown movement reconciled.
CREATE FUNCTION public.apply_documented_cash_movement(
 p_drawer uuid,p_movement uuid,p_delta numeric,p_notes jsonb
) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE state public.cash_drawer_denomination_state; note record; count_after bigint; verified boolean;
BEGIN
 IF p_notes IS NULL OR p_delta IS NULL THEN RETURN; END IF;
 SELECT * INTO state FROM public.cash_drawer_denomination_state
 WHERE cash_register_id=p_drawer FOR UPDATE;
 IF public.daily_control_counted_cash(p_notes) IS DISTINCT FROM abs(p_delta) THEN
  RAISE EXCEPTION 'Billetage différent du mouvement de caisse' USING ERRCODE='22023';
 END IF;
 IF EXISTS(SELECT FROM public.cash_drawer_denomination_events
   WHERE cash_register_id=p_drawer AND event_type='documented_movement'
     AND operation_id=p_movement AND notes IS DISTINCT FROM p_notes) THEN
   RAISE EXCEPTION 'Billetage déjà enregistré pour ce mouvement' USING ERRCODE='22023';
 END IF;
 SELECT prior_verified INTO verified FROM public.cash_drawer_denomination_events
 WHERE id=state.pending_event AND transaction_id=pg_current_xact_id() AND balance_delta=p_delta;
 IF NOT FOUND THEN RETURN; END IF;
 INSERT INTO public.cash_drawer_denomination_events(cash_register_id,event_type,operation_id,balance_delta,notes,actor_id)
 VALUES(p_drawer,'documented_movement',p_movement,p_delta,p_notes,auth.uid()) ON CONFLICT DO NOTHING;
 IF NOT FOUND OR NOT verified THEN RETURN; END IF;
 FOR note IN SELECT ((denomination*100)::bigint)::text AS key,sum(quantity) AS quantity
   FROM jsonb_to_recordset(p_notes) AS n(denomination numeric,quantity integer) GROUP BY denomination
 LOOP
   count_after:=coalesce((state.notes->>note.key)::bigint,0)+sign(p_delta)*note.quantity;
   IF count_after<0 THEN RAISE EXCEPTION 'Stock de coupures insuffisant' USING ERRCODE='22023'; END IF;
   state.notes:=jsonb_set(state.notes,ARRAY[note.key],to_jsonb(count_after));
 END LOOP;
 UPDATE public.cash_drawer_denomination_state SET notes=state.notes,needs_reconciliation=false,pending_event=NULL
 WHERE cash_register_id=p_drawer;
END
$$;
REVOKE ALL ON FUNCTION public.apply_documented_cash_movement(uuid,uuid,numeric,jsonb) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.capture_documented_cash_posting()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE notes jsonb; direction numeric;
BEGIN
 direction:=CASE NEW.movement_type WHEN 'in' THEN NEW.amount WHEN 'out' THEN -NEW.amount END;
 IF NEW.related_entity_type='transfer_cash_in' THEN
   -- The credited funds are reserved. No billets are physically present yet.
   UPDATE public.cash_drawer_denomination_state d SET needs_reconciliation=false,pending_event=NULL
   WHERE d.cash_register_id=NEW.cash_register_id AND EXISTS (
     SELECT FROM public.cash_drawer_denomination_events e WHERE e.id=d.pending_event
       AND e.transaction_id=pg_current_xact_id() AND e.balance_delta=direction AND e.prior_verified
   );
   RETURN NEW;
 ELSIF NEW.related_entity_type='vault_transfer_cash_in' THEN
   SELECT t.cash_notes INTO notes FROM public.central_vault_outflows t WHERE t.posting_id=NEW.related_entity_id;
 ELSIF NEW.related_entity_type='cod_handoff_out' THEN
   SELECT s.declared_notes INTO notes FROM public.cod_cash_sessions s WHERE s.source_posting_id=NEW.related_entity_id;
 ELSIF NEW.related_entity_type IN ('forex_usd','forex_cdf') THEN
   SELECT CASE WHEN direction>0 THEN received_notes ELSE given_notes END INTO notes
     FROM public.forex_cash_requests WHERE id=NEW.related_entity_id;
 ELSIF NEW.related_entity_type='expense' THEN
   SELECT h.notes INTO notes FROM public.personnel_cash_handoffs h WHERE h.expense_id=NEW.related_entity_id;
 ELSIF NEW.related_entity_type='customer_payment' THEN
   SELECT d.received_notes INTO notes FROM public.invoice_cash_denominations d WHERE d.payment_id=NEW.related_entity_id;
 END IF;
 PERFORM public.apply_documented_cash_movement(NEW.cash_register_id,NEW.id,direction,notes);
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_documented_cash_posting() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_documented_cash_posting AFTER INSERT ON public.cash_movements
FOR EACH ROW EXECUTE FUNCTION public.capture_documented_cash_posting();

CREATE FUNCTION public.capture_invoice_cash_notes()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE movement public.cash_movements;
BEGIN
 SELECT * INTO movement FROM public.cash_movements WHERE related_entity_type='customer_payment'
  AND related_entity_id=NEW.payment_id AND movement_type='in';
 IF movement.id IS NOT NULL THEN
  PERFORM public.apply_documented_cash_movement(movement.cash_register_id,movement.id,movement.amount,NEW.received_notes);
 END IF;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_invoice_cash_notes() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_invoice_cash_notes AFTER INSERT ON public.invoice_cash_denominations
FOR EACH ROW EXECUTE FUNCTION public.capture_invoice_cash_notes();

CREATE FUNCTION public.apply_cash_operation_notes(p_type text,p_source uuid,p_drawer uuid,p_notes jsonb)
RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE movement public.cash_movements;
BEGIN
 SELECT * INTO STRICT movement FROM public.cash_movements
  WHERE related_entity_type=p_type AND related_entity_id=p_source AND cash_register_id=p_drawer;
 PERFORM public.apply_documented_cash_movement(p_drawer,movement.id,
  CASE movement.movement_type WHEN 'in' THEN movement.amount ELSE -movement.amount END,p_notes);
END
$$;
REVOKE ALL ON FUNCTION public.apply_cash_operation_notes(text,uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.pay_supplier_bill_with_notes(
 p_bill_id uuid,p_amount numeric,p_currency text,p_reference text,p_request_id uuid,
 p_account_id uuid,p_notes jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE paid uuid;
BEGIN
 IF public.daily_control_counted_cash(p_notes) IS DISTINCT FROM p_amount THEN
  RAISE EXCEPTION 'Le billetage doit correspondre au règlement fournisseur' USING ERRCODE='22023';
 END IF;
 paid:=public.pay_supplier_bill_from_account(p_bill_id,p_amount,p_currency,p_reference,p_request_id,'cash',p_account_id,'cash');
 PERFORM public.apply_cash_operation_notes('supplier_payment',paid,p_account_id,p_notes);
 RETURN paid;
END
$$;
REVOKE ALL ON FUNCTION public.pay_supplier_bill_with_notes(uuid,numeric,text,text,uuid,uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.pay_supplier_bill_with_notes(uuid,numeric,text,text,uuid,uuid,jsonb) TO authenticated;

CREATE FUNCTION public.settle_restaurant_ticket_with_notes(p_id uuid,p_account_id uuid,p_notes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE invoice jsonb; amount numeric;
BEGIN
 IF p_notes IS NULL THEN RAISE EXCEPTION 'Billetage obligatoire' USING ERRCODE='22023'; END IF;
 invoice:=public.settle_restaurant_ticket(p_id,'cash',p_account_id);
 SELECT signed_amount INTO STRICT amount FROM public.operational_treasury_postings
  WHERE source_type='restaurant_sale' AND source_id=p_id AND account_id=p_account_id;
 IF public.daily_control_counted_cash(p_notes) IS DISTINCT FROM amount THEN
  RAISE EXCEPTION 'Le billetage doit correspondre à l’encaissement Restaurant' USING ERRCODE='22023';
 END IF;
 PERFORM public.apply_cash_operation_notes('restaurant_sale',p_id,p_account_id,p_notes);
 RETURN invoice;
END
$$;
REVOKE ALL ON FUNCTION public.settle_restaurant_ticket_with_notes(uuid,uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.settle_restaurant_ticket_with_notes(uuid,uuid,jsonb) TO authenticated;

CREATE FUNCTION public.receive_supplier_rebate_with_notes(
 p_request_id uuid,p_supplier_id uuid,p_period date,p_currency text,p_amount numeric,
 p_proof_path text,p_account_id uuid,p_notes jsonb
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.daily_control_counted_cash(p_notes) IS DISTINCT FROM p_amount THEN
  RAISE EXCEPTION 'Le billetage doit correspondre à l’encaissement de ristourne' USING ERRCODE='22023';
 END IF;
 PERFORM public.receive_supplier_rebate(p_request_id,p_supplier_id,p_period,p_currency,
  p_amount,p_proof_path,'cash',p_account_id);
 PERFORM public.apply_cash_operation_notes('supplier_rebate',p_request_id,p_account_id,p_notes);
END
$$;
REVOKE ALL ON FUNCTION public.receive_supplier_rebate_with_notes(uuid,uuid,date,text,numeric,text,uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.receive_supplier_rebate_with_notes(uuid,uuid,date,text,numeric,text,uuid,jsonb) TO authenticated;

CREATE FUNCTION public.confirm_cod_delivery_with_notes(p_delivery_id uuid,p_notes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE result jsonb; posting public.operational_treasury_postings; amount numeric;
BEGIN
 amount:=public.daily_control_counted_cash(p_notes);
 IF amount IS NULL OR amount<=0 THEN
   RAISE EXCEPTION 'Billetage COD obligatoire' USING ERRCODE='22023';
 END IF;
 result:=public.confirm_delivery_mission(p_delivery_id,amount);
 IF result->>'success'<>'true' THEN RETURN result; END IF;
 SELECT * INTO STRICT posting FROM public.operational_treasury_postings
 WHERE operation_id=p_delivery_id AND source_type='customer_payment' AND account_kind='cash';
 PERFORM public.apply_cash_operation_notes(posting.source_type,posting.source_id,posting.account_id,p_notes);
 RETURN result;
END
$$;
REVOKE ALL ON FUNCTION public.confirm_cod_delivery_with_notes(uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.confirm_cod_delivery_with_notes(uuid,jsonb) TO authenticated;

CREATE FUNCTION public.capture_cod_received_denominations()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF OLD.status IS DISTINCT FROM NEW.status AND NEW.status='handed_over' AND NEW.received_amount>0 THEN
   PERFORM public.apply_cash_operation_notes('cod_handoff_in',NEW.destination_posting_id,
    NEW.destination_register_id,NEW.received_notes);
 END IF;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_cod_received_denominations() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_cod_received_denominations AFTER UPDATE OF status ON public.cod_cash_sessions
FOR EACH ROW EXECUTE FUNCTION public.capture_cod_received_denominations();

CREATE FUNCTION public.receive_daily_cash_transfer_with_notes(p_id uuid,p_notes jsonb,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers; amount numeric; state public.cash_drawer_denomination_state; note record;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 amount:=public.daily_control_counted_cash(p_notes);
 IF t.status='approved' THEN
  UPDATE public.daily_cash_transfers SET received_cash_notes=p_notes WHERE id=p_id;
 END IF;
 PERFORM public.receive_daily_cash_transfer(p_id,amount,p_reason);
 IF t.status<>'approved' THEN
   IF NOT EXISTS(SELECT FROM public.cash_drawer_denomination_events
      WHERE cash_register_id=t.destination_cash_id AND event_type='inter_site_receipt'
        AND operation_id=t.id AND notes=p_notes AND actor_id=auth.uid()) THEN
     RAISE EXCEPTION 'Billetage déjà enregistré ou réception antérieure à l’inventaire' USING ERRCODE='22023';
   END IF;
   RETURN;
 END IF;
 INSERT INTO public.cash_drawer_denomination_events(cash_register_id,event_type,operation_id,balance_delta,notes,actor_id)
 VALUES(t.destination_cash_id,'inter_site_receipt',t.id,amount,p_notes,auth.uid());
 IF amount<>t.amount THEN RETURN; END IF;
 SELECT * INTO state FROM public.cash_drawer_denomination_state
 WHERE cash_register_id=t.destination_cash_id AND NOT needs_reconciliation FOR UPDATE;
 IF NOT FOUND THEN RETURN; END IF;
 FOR note IN SELECT ((denomination*100)::bigint)::text AS key,sum(quantity) AS quantity
   FROM jsonb_to_recordset(p_notes) AS n(denomination numeric,quantity integer) GROUP BY denomination
 LOOP
   state.notes:=jsonb_set(state.notes,ARRAY[note.key],
     to_jsonb(coalesce((state.notes->>note.key)::bigint,0)+note.quantity));
 END LOOP;
 UPDATE public.cash_drawer_denomination_state SET notes=state.notes WHERE cash_register_id=t.destination_cash_id;
END
$$;
REVOKE ALL ON FUNCTION public.receive_daily_cash_transfer_with_notes(uuid,jsonb,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.receive_daily_cash_transfer_with_notes(uuid,jsonb,text) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.receive_daily_cash_transfer(uuid,numeric,text) FROM authenticated;

DROP FUNCTION public.list_deposit_source_cash(uuid);
CREATE FUNCTION public.list_deposit_source_cash(p_site uuid)
RETURNS TABLE(id uuid,name text,currency text,available_balance numeric,
 accounting_balance numeric,reserved_balance numeric,denominations jsonb,counted_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT c.id,c.name,c.currency,r.current_balance-h.reserved,r.current_balance,h.reserved,
   CASE WHEN NOT n.needs_reconciliation THEN n.notes END,n.counted_at
 FROM public.list_operational_site_cash(p_site) c
 JOIN public.cash_registers r ON r.id=c.id
 LEFT JOIN public.cash_drawer_denomination_state n ON n.cash_register_id=c.id
 CROSS JOIN LATERAL (SELECT public.daily_cash_reserved(c.id) AS reserved) h
 WHERE public.daily_control_has_role('site_manager')
$$;
REVOKE ALL ON FUNCTION public.list_deposit_source_cash(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_deposit_source_cash(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_accounting_dashboard(
 p_start timestamptz,p_end timestamptz,p_currency text,p_include_position boolean DEFAULT true
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE dashboard jsonb; vault_accounts jsonb;
BEGIN
 dashboard:=public.get_accounting_dashboard_without_forex(p_start,p_end,p_currency,p_include_position);
 IF p_include_position THEN
   dashboard:=jsonb_set(dashboard,'{accounts}',coalesce((
     SELECT jsonb_agg(
       CASE WHEN item->>'channel'='cash' THEN item||jsonb_build_object(
         'accounting_balance',item->'balance',
         'reserved_balance',public.daily_cash_reserved((item->>'id')::uuid),
         'available_balance',(item->>'balance')::numeric-public.daily_cash_reserved((item->>'id')::uuid))
       ELSE item END ORDER BY ordinal)
     FROM jsonb_array_elements(coalesce(dashboard->'accounts','[]')) WITH ORDINALITY AS a(item,ordinal)
   ),'[]'));
 END IF;
 IF p_include_position AND public.can_read_central_vault() THEN
   SELECT coalesce(jsonb_agg(jsonb_build_object('id','vault-'||b.currency,'name',v.name,
     'currency',b.currency,'channel','coffre','balance',b.balance) ORDER BY b.currency),'[]') INTO vault_accounts
   FROM public.central_vault v JOIN public.central_vault_balances b USING(singleton);
   dashboard:=jsonb_set(dashboard,'{accounts}',coalesce(dashboard->'accounts','[]')||vault_accounts);
 END IF;
 RETURN dashboard||jsonb_build_object('counterForexSpreadCdf',(
   SELECT coalesce(sum(f.result_cdf),0) FROM public.treasury_fx_results f
   JOIN public.forex_cash_requests r ON r.id=f.source_id
   JOIN public.cash_registers c ON c.id=r.usd_register_id
   WHERE f.source_type='forex_usd' AND f.recognized_at>=p_start AND f.recognized_at<p_end
      AND public.can_access_warehouse(c.warehouse_id)
 ));
END
$$;

CREATE OR REPLACE FUNCTION public.get_cashier_dashboard()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  site uuid := public.assigned_warehouse();
  day date := (now() AT TIME ZONE 'Africa/Kinshasa')::date;
  start_at timestamptz := day::timestamp AT TIME ZONE 'Africa/Kinshasa';
  prior_at timestamptz := (day-1)::timestamp AT TIME ZONE 'Africa/Kinshasa';
  end_at timestamptz := (day+1)::timestamp AT TIME ZONE 'Africa/Kinshasa';
BEGIN
  IF NOT public.has_rbac_permission('sales.pos') OR site IS NULL THEN
    RAISE EXCEPTION 'Cashier site required' USING ERRCODE='42501';
  END IF;
  RETURN jsonb_build_object(
    'currencies', (
      SELECT jsonb_agg(to_jsonb(amounts)||jsonb_build_object(
        'available_balance',amounts.balance-amounts.reserved_balance) ORDER BY amounts.currency)
      FROM (
        SELECT curr.currency,
          coalesce((SELECT sum(c.opening_balance) FROM public.cash_registers c
             WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.warehouse_id=site AND c.currency=curr.currency),0) AS opening,
          coalesce((SELECT sum(c.current_balance) FROM public.cash_registers c
             WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.warehouse_id=site AND c.currency=curr.currency),0) AS balance,
          coalesce((SELECT sum(public.daily_cash_reserved(c.id)) FROM public.cash_registers c
             WHERE c.is_active AND c.delivery_driver_id IS NULL AND c.warehouse_id=site AND c.currency=curr.currency),0) AS reserved_balance,
          coalesce(sum(m.amount) FILTER(WHERE m.created_at>=start_at),0) AS received,
          coalesce(sum(m.amount) FILTER(WHERE m.created_at<start_at),0) AS previous
        FROM (VALUES('CDF'),('USD')) curr(currency)
        LEFT JOIN public.cash_registers r ON r.warehouse_id=site AND r.currency=curr.currency
          AND r.delivery_driver_id IS NULL
        LEFT JOIN public.cash_movements m ON m.cash_register_id=r.id AND m.currency=curr.currency
          AND m.movement_type='in' AND m.related_entity_type='customer_payment'
          AND m.created_at>=prior_at AND m.created_at<end_at
        GROUP BY curr.currency
      ) amounts
    ),
    'invoices', (
      SELECT count(*) FROM public.invoice_open_balances b
      JOIN public.customers c ON c.id=b.customer_id
      LEFT JOIN public.sales_orders o ON o.id=b.order_id
      WHERE coalesce(o.warehouse_id,c.warehouse_id)=site AND b.outstanding_amount>0
    ),
    'forex', (
      SELECT count(*) FROM public.forex_cash_requests f
      LEFT JOIN public.cash_registers c ON c.id=f.usd_register_id
      WHERE f.requested_at>=start_at AND f.requested_at<end_at
        AND (c.warehouse_id=site OR (f.usd_register_id IS NULL AND f.requested_by=auth.uid()))
    ),
    'recent', (
      SELECT coalesce(jsonb_agg(to_jsonb(recent) ORDER BY recent.created_at DESC),'[]')
      FROM (
        SELECT m.currency,m.amount,m.created_at,c.name
        FROM public.cash_movements m JOIN public.cash_registers c ON c.id=m.cash_register_id
        WHERE c.warehouse_id=site AND c.delivery_driver_id IS NULL
          AND m.movement_type='in' AND m.related_entity_type='customer_payment'
        ORDER BY m.created_at DESC,m.id LIMIT 5
      ) recent
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.review_daily_cash_transfer(p_id uuid,p_approve boolean,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers;
 expected_day date:=public.daily_control_day();
 usd_source public.treasury_usd_cost_basis;
 usd_dest public.treasury_usd_cost_basis;
 remaining_notes jsonb;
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
   IF t.kind='inter_sites' THEN
     RAISE EXCEPTION E'Caisse source · %\nOuverture approuvée requise le % (Kinshasa).\nSource · %\nDestination · %',
       SQLERRM,to_char(expected_day,'DD/MM/YYYY'),
       public.describe_transfer_cash_session(t.source_id,expected_day),
       public.describe_transfer_cash_session(t.destination_cash_id,expected_day) USING ERRCODE='55000';
   END IF;
   RAISE EXCEPTION 'Caisse source · %', SQLERRM USING ERRCODE='55000';
 END;
 IF t.kind='inter_sites' THEN
   BEGIN
     PERFORM public.require_cash_available(t.destination_cash_id,0);
   EXCEPTION WHEN object_not_in_prerequisite_state THEN
     RAISE EXCEPTION E'Caisse destinataire · %\nOuverture approuvée requise le % (Kinshasa).\nSource · %\nDestination · %',
       SQLERRM,to_char(expected_day,'DD/MM/YYYY'),
       public.describe_transfer_cash_session(t.source_id,expected_day),
       public.describe_transfer_cash_session(t.destination_cash_id,expected_day) USING ERRCODE='55000';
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
 IF public.daily_control_counted_cash(t.cash_notes) IS DISTINCT FROM t.amount THEN
   RAISE EXCEPTION 'Le billetage source doit correspondre au transfert' USING ERRCODE='22023';
 END IF;
 remaining_notes:=public.remaining_cash_deposit_denominations(t.source_id,t.cash_notes);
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
 IF remaining_notes IS NOT NULL THEN
   UPDATE public.cash_drawer_denomination_state SET notes=remaining_notes,needs_reconciliation=false,pending_event=NULL
    WHERE cash_register_id=t.source_id;
   INSERT INTO public.cash_drawer_denomination_events(cash_register_id,event_type,operation_id,balance_delta,notes,actor_id)
   VALUES(t.source_id,CASE WHEN t.kind='inter_sites' THEN 'documented_movement' ELSE 'cash_deposit' END,
    t.id,-t.amount,t.cash_notes,auth.uid());
 END IF;
 UPDATE public.daily_cash_transfers SET status='approved',approved_by=auth.uid(),approved_at=now() WHERE id=p_id;
END
$$;

CREATE OR REPLACE FUNCTION public.get_admin_total_report(p_start timestamptz,p_end timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    report jsonb;
    operations jsonb;
    reserved numeric;
    end_exclusive timestamptz := p_end + interval '1 microsecond';
BEGIN
    IF NOT coalesce(public.is_admin(),false) THEN
        RAISE EXCEPTION 'admin only' USING ERRCODE='42501';
    END IF;
    -- The administrative RPC uses inclusive end dates. The accounting RPC
    -- and its drill-down share half-open period boundaries.
    report := public.get_report_profit(p_start,end_exclusive,'CDF');
    operations:=public.get_admin_operations_report(p_start,p_end) || public.admin_inventory_valuation();
    SELECT coalesce(sum(public.convert_to_cdf(public.daily_cash_reserved(c.id),c.currency)),0)
      INTO reserved FROM public.cash_registers c WHERE c.is_active;
    RETURN jsonb_build_object(
        'period',jsonb_build_object('start',p_start,'end',p_end),
        'sales',public.get_admin_sales_report(p_start,p_end),
        'finance',jsonb_build_object(
            'net_profit_cdf',report->'netProfit',
            'expenses_cdf',report->'totalExpenses',
            'purchase_cost_cdf',(SELECT coalesce(round(sum(p.total_amount),2),0)
                FROM public.purchases p WHERE p.currency='CDF'
                  AND p.status IS DISTINCT FROM 'cancelled'
                  AND p.purchase_date>=p_start AND p.purchase_date<end_exclusive),
            'supplier_rebates_received_cdf',(SELECT coalesce(round(sum(r.amount),2),0)
                FROM public.supplier_rebate_receipts r WHERE r.currency='CDF'
                  AND r.received_at>=p_start AND r.received_at<end_exclusive)
        ),
        'gross_margin',jsonb_build_object(
          'net_goods_revenue_cdf',report->'totalRevenue',
          'net_cost_of_goods_sold_cdf',report->'cogs',
          'gross_margin_cdf',report->'grossProfit',
          'missing_costs',report->'missing_costs'
        ),
        'operations',operations || jsonb_build_object(
           'cash_reserved_cdf',reserved,
           'cash_available_cdf',coalesce((operations->>'cash_balance_cdf')::numeric,0)-reserved)
    );
END;
$$;

CREATE FUNCTION public.approve_inter_site_cash_transfer_with_notes(p_id uuid,p_notes jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE t public.daily_cash_transfers;
BEGIN
 SELECT * INTO t FROM public.daily_cash_transfers WHERE id=p_id FOR UPDATE;
 IF t.id IS NULL OR t.kind<>'inter_sites' OR NOT public.daily_control_has_role('comptable','manager','admin') THEN
   RAISE EXCEPTION 'Approbation hors périmètre' USING ERRCODE='42501';
 END IF;
 IF t.initiated_by=auth.uid() THEN
   RAISE EXCEPTION 'Vous ne pouvez pas approuver votre propre demande.' USING ERRCODE='42501';
 END IF;
 IF public.daily_control_counted_cash(p_notes) IS DISTINCT FROM t.amount THEN
   RAISE EXCEPTION 'Le billetage doit correspondre au transfert inter-sites' USING ERRCODE='22023';
 END IF;
 IF t.status='pending_approval' THEN
   UPDATE public.daily_cash_transfers SET cash_notes=p_notes WHERE id=t.id;
 ELSIF t.status='approved' AND t.cash_notes IS DISTINCT FROM p_notes THEN
   RAISE EXCEPTION 'Billetage déjà enregistré pour ce transfert' USING ERRCODE='22023';
 END IF;
 PERFORM public.review_daily_cash_transfer(p_id,true);
END
$$;
REVOKE ALL ON FUNCTION public.approve_inter_site_cash_transfer_with_notes(uuid,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.approve_inter_site_cash_transfer_with_notes(uuid,jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
