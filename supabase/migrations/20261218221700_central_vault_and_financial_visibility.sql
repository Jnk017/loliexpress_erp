-- A single central vault with one balance row per currency.
CREATE TABLE public.central_vault (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 100),
  created_by uuid NOT NULL REFERENCES public.user_profiles(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.central_vault_balances (
  singleton boolean NOT NULL DEFAULT true REFERENCES public.central_vault(singleton),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  balance numeric(18,2) NOT NULL DEFAULT 0 CHECK (balance >= 0),
  PRIMARY KEY(singleton,currency)
);

CREATE FUNCTION public.daily_control_has_role(VARIADIC p_roles text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT EXISTS(
   SELECT FROM public.user_roles r JOIN public.user_profiles p ON p.id=r.user_id
   WHERE p.id=auth.uid() AND p.is_active AND NOT p.must_change_password
     AND r.role_code=ANY(p_roles)
 );
$$;

CREATE FUNCTION public.can_read_central_vault()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT public.daily_control_has_role('admin','manager','comptable')
   AND NOT public.daily_control_has_role('cashier');
$$;

CREATE FUNCTION public.require_central_vault_visibility()
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.can_read_central_vault() THEN
   RAISE EXCEPTION 'Solde du coffre hors périmètre' USING ERRCODE='42501';
 END IF;
 RETURN true;
END
$$;
REVOKE ALL ON FUNCTION public.require_central_vault_visibility() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.require_central_vault_visibility() TO authenticated;

ALTER TABLE public.central_vault ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.central_vault_balances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.central_vault,public.central_vault_balances FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.central_vault_balances TO authenticated;
CREATE POLICY central_vault_balances_read ON public.central_vault_balances
FOR SELECT TO authenticated USING ((SELECT public.require_central_vault_visibility()));

CREATE POLICY bank_accounts_exclude_cashier_read ON public.bank_accounts AS RESTRICTIVE
FOR SELECT TO authenticated USING (NOT public.daily_control_has_role('cashier'));
CREATE POLICY bank_transactions_exclude_cashier_read ON public.bank_transactions AS RESTRICTIVE
FOR SELECT TO authenticated USING (NOT public.daily_control_has_role('cashier'));

CREATE FUNCTION public.create_central_vault(p_name text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.daily_control_has_role('admin') THEN
   RAISE EXCEPTION 'Création de coffre refusée' USING ERRCODE='42501';
 END IF;
 INSERT INTO public.central_vault(name,created_by) VALUES(btrim(p_name),auth.uid());
 INSERT INTO public.central_vault_balances(currency) VALUES ('CDF'),('USD');
END
$$;

CREATE FUNCTION public.get_central_vault_balances()
RETURNS TABLE(name text,currency text,balance numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.can_read_central_vault() THEN
   RAISE EXCEPTION 'Solde du coffre hors périmètre' USING ERRCODE='42501';
 END IF;
 RETURN QUERY SELECT v.name,b.currency,b.balance FROM public.central_vault v
   JOIN public.central_vault_balances b USING(singleton) ORDER BY b.currency;
END
$$;

CREATE FUNCTION public.enforce_accountant_role_combination()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 -- Serialize concurrent assignments for the same account.
 PERFORM 1 FROM public.user_profiles WHERE id=NEW.user_id FOR UPDATE;
 IF EXISTS(SELECT FROM public.user_roles WHERE user_id=NEW.user_id AND role_code='comptable')
   AND EXISTS(SELECT FROM public.user_roles WHERE user_id=NEW.user_id
              AND role_code NOT IN ('comptable','admin','manager')) THEN
   RAISE EXCEPTION 'Le rôle Comptable est cumulable uniquement avec Super Admin et Manager global'
     USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END
$$;
CREATE TRIGGER enforce_accountant_role_combination AFTER INSERT OR UPDATE OF role_code,user_id
 ON public.user_roles FOR EACH ROW EXECUTE FUNCTION public.enforce_accountant_role_combination();

REVOKE ALL ON FUNCTION public.daily_control_has_role(text[]),public.can_read_central_vault(),
 public.create_central_vault(text),public.get_central_vault_balances(),
 public.enforce_accountant_role_combination() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.daily_control_has_role(text[]),public.can_read_central_vault(),
 public.create_central_vault(text),public.get_central_vault_balances() TO authenticated;

-- Existing RPCs that bypass table RLS must also omit banking balances.
DO $$
DECLARE target regprocedure; src text; changed text;
BEGIN
 FOREACH target IN ARRAY ARRAY[
   'public.list_document_payment_accounts(text,uuid,text)'::regprocedure,
   'public.list_expense_payment_accounts(uuid)'::regprocedure,
   'public.get_accounting_dashboard_without_forex(timestamptz,timestamptz,text,boolean)'::regprocedure
 ] LOOP
   src:=pg_get_functiondef(target);
   changed:=replace(src,'WHERE b.is_active AND','WHERE b.is_active AND NOT public.daily_control_has_role(''cashier'') AND');
   IF src=changed THEN RAISE EXCEPTION 'Projection de solde bancaire non reconnue: %',target; END IF;
   EXECUTE changed;
 END LOOP;
END $$;

CREATE FUNCTION public.list_cash_deposit_destinations(p_currency text)
RETURNS TABLE(id uuid,destination_type text,label text,currency text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT public.daily_control_has_role('site_manager','comptable','admin','manager') THEN
   RAISE EXCEPTION 'Destinations de dépôt hors périmètre' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
  SELECT NULL::uuid,'coffre'::text,v.name,p_currency FROM public.central_vault v
    WHERE p_currency IN ('CDF','USD')
  UNION ALL
  SELECT b.id,'banque',b.account_name,b.currency FROM public.bank_accounts b
    WHERE b.is_active AND b.account_channel='bank_transfer' AND b.currency=p_currency
      AND (b.warehouse_id IS NULL OR public.can_access_warehouse(b.warehouse_id));
END
$$;
REVOKE ALL ON FUNCTION public.list_cash_deposit_destinations(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_cash_deposit_destinations(text) TO authenticated;
