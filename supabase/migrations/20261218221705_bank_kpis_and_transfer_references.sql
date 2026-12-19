DO $$
DECLARE src text; updated text;
BEGIN
 src:=pg_get_functiondef('public.get_admin_operations_report(timestamptz,timestamptz)'::regprocedure);
 updated:=replace(src,'FROM public.bank_accounts WHERE is_active',
  'FROM public.bank_accounts WHERE is_active AND NOT public.daily_control_has_role(''cashier'')');
 IF src=updated THEN RAISE EXCEPTION 'Projection historique des banques non reconnue'; END IF;
 EXECUTE updated;
END
$$;

ALTER TABLE public.cash_movements ADD COLUMN daily_transfer_id uuid REFERENCES public.daily_cash_transfers(id);
ALTER TABLE public.bank_transactions ADD COLUMN daily_transfer_id uuid REFERENCES public.daily_cash_transfers(id);

CREATE FUNCTION public.capture_daily_transfer_reference()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE reference_text text; category text; operation uuid;
BEGIN
 IF TG_TABLE_NAME='cash_movements' THEN
  reference_text:=NEW.related_entity_id::text;
  category:=NEW.related_entity_type;
 ELSE
  reference_text:=NEW.reference;
  category:=NEW.description;
 END IF;
 IF category IN ('transfer_cash_out','transfer_cash_in','transfer_cash_bank') AND reference_text IS NOT NULL THEN
  SELECT p.operation_id INTO STRICT operation FROM public.operational_treasury_postings p
   WHERE p.source_type=category AND p.source_id=reference_text::uuid;
  NEW.daily_transfer_id:=operation;
 ELSIF NEW.daily_transfer_id IS NOT NULL THEN
  RAISE EXCEPTION 'Référence de transfert non autorisée' USING ERRCODE='22023';
 END IF;
 RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.capture_daily_transfer_reference() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER capture_daily_transfer_reference BEFORE INSERT ON public.cash_movements
FOR EACH ROW EXECUTE FUNCTION public.capture_daily_transfer_reference();
CREATE TRIGGER capture_daily_transfer_reference BEFORE INSERT ON public.bank_transactions
FOR EACH ROW EXECUTE FUNCTION public.capture_daily_transfer_reference();
