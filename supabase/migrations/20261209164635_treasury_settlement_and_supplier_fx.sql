BEGIN;
SET LOCAL lock_timeout = '5s';
-- Keep currency as the treasury account currency for existing writers and readers.
-- payment_currency exposes the same value without a second writable source of truth.
ALTER TABLE public.operational_treasury_postings
  ADD COLUMN payment_currency text GENERATED ALWAYS AS (currency) STORED,
  ADD COLUMN document_currency text,
  ADD COLUMN document_amount numeric(18,2),
  ADD COLUMN applied_exchange_rate numeric;

COMMENT ON COLUMN public.operational_treasury_postings.document_amount IS
  'Positive amount applied to the document balance, in document_currency.';
COMMENT ON COLUMN public.operational_treasury_postings.applied_exchange_rate IS
  'Actual CDF per USD applied to this settlement. NULL for same-currency settlements.';

-- These existing settlement paths only accept payment in the document currency.
-- Legacy entries from other sources keep their document details unknown.
UPDATE public.operational_treasury_postings
SET document_currency = currency,
    document_amount = abs(signed_amount)
WHERE source_type IN ('customer_payment', 'supplier_payment', 'expense');

ALTER TABLE public.operational_treasury_postings
  ADD CONSTRAINT treasury_settlement_fx_check CHECK (
    (
      document_currency IS NULL
      AND document_amount IS NULL
      AND applied_exchange_rate IS NULL
    )
    OR (
      document_currency IS NOT NULL
      AND document_currency IN ('CDF', 'USD')
      AND document_amount IS NOT NULL
      AND document_amount > 0
      AND document_amount < 'Infinity'::numeric
      AND (
        (
          document_currency = payment_currency
          AND document_amount = abs(signed_amount)
          AND applied_exchange_rate IS NULL
        )
        OR (
          document_currency <> payment_currency
          AND applied_exchange_rate IS NOT NULL
          AND applied_exchange_rate > 0
          AND applied_exchange_rate < 'Infinity'::numeric
        )
      )
    )
  );

-- An audited opening USD cost is supplied by finance. An unmatched balance
-- must be reconciled before a USD disposal can be valued.
CREATE TABLE public.treasury_usd_cost_basis (
    account_kind text NOT NULL CHECK (account_kind IN ('cash', 'bank')),
    account_id uuid NOT NULL,
    usd_balance numeric(18,2) NOT NULL CHECK (usd_balance >= 0),
    cost_cdf numeric NOT NULL CHECK (cost_cdf >= 0 AND cost_cdf < 'Infinity'::numeric),
    needs_reconciliation boolean NOT NULL DEFAULT false,
    PRIMARY KEY (account_kind, account_id),
    CHECK ((usd_balance = 0) = (cost_cdf = 0))
);
ALTER TABLE public.treasury_usd_cost_basis ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.treasury_usd_cost_basis FROM PUBLIC, anon, authenticated;

-- Same-currency USD outflows preserve the existing unit cost. Inflows
-- without recorded acquisition cost invalidate it until reconciliation.
CREATE FUNCTION public.invalidate_treasury_usd_cost()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    IF NEW.current_balance >= 0 AND NEW.current_balance < OLD.current_balance THEN
        UPDATE public.treasury_usd_cost_basis
        SET cost_cdf = cost_cdf * NEW.current_balance / usd_balance,
            usd_balance = NEW.current_balance
        WHERE account_kind = TG_ARGV[0] AND account_id = NEW.id
          AND NOT needs_reconciliation AND usd_balance = OLD.current_balance;
        IF FOUND THEN RETURN NEW; END IF;
    END IF;
    UPDATE public.treasury_usd_cost_basis SET needs_reconciliation = true
    WHERE account_kind = TG_ARGV[0] AND account_id = NEW.id;
    RETURN NEW;
END;
$fn$;
REVOKE ALL ON FUNCTION public.invalidate_treasury_usd_cost() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER cash_invalidate_usd_cost
AFTER UPDATE OF current_balance ON public.cash_registers
FOR EACH ROW WHEN (OLD.current_balance IS DISTINCT FROM NEW.current_balance AND NEW.currency = 'USD')
EXECUTE FUNCTION public.invalidate_treasury_usd_cost('cash');

CREATE TRIGGER bank_invalidate_usd_cost
AFTER UPDATE OF current_balance ON public.bank_accounts
FOR EACH ROW WHEN (OLD.current_balance IS DISTINCT FROM NEW.current_balance AND NEW.currency = 'USD')
EXECUTE FUNCTION public.invalidate_treasury_usd_cost('bank');

CREATE TABLE public.treasury_fx_results (
    source_type text NOT NULL,
    source_id uuid NOT NULL,
    reference_value_cdf numeric NOT NULL CHECK (reference_value_cdf > 0),
    settlement_value_cdf numeric NOT NULL CHECK (settlement_value_cdf > 0),
    result_cdf numeric(24,2) GENERATED ALWAYS AS
        (round(reference_value_cdf - settlement_value_cdf, 2)) STORED,
    recognized_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (source_type, source_id),
    FOREIGN KEY (source_type, source_id)
      REFERENCES public.operational_treasury_postings(source_type, source_id)
);
ALTER TABLE public.treasury_fx_results ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.treasury_fx_results FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.settle_supplier_bill(
    p_bill_id uuid, p_amount numeric, p_payment_currency text, p_rate numeric,
    p_reference text, p_request_id uuid, p_kind text, p_account_id uuid, p_method text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    bill public.supplier_bills%ROWTYPE;
    paid public.supplier_bill_payments%ROWTYPE;
    posting public.operational_treasury_postings%ROWTYPE;
    basis public.treasury_usd_cost_basis%ROWTYPE;
    settled_amount numeric;
    document_rate numeric;
    balance_before numeric;
    usd_cost numeric;
    payment_id uuid;
BEGIN
    IF auth.uid() IS NULL OR NOT coalesce(public.can_read_finance(), false) THEN
        RAISE EXCEPTION 'Règlement fournisseur interdit.' USING ERRCODE = '42501';
    END IF;
    IF p_request_id IS NULL OR p_payment_currency IS NULL
      OR p_payment_currency NOT IN ('USD', 'CDF')
      OR p_amount IS NULL OR p_amount <= 0 OR p_amount >= 'Infinity'::numeric
      OR p_amount <> round(p_amount, 2) THEN
        RAISE EXCEPTION 'Montant ou devise de paiement invalide.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT bill FROM public.supplier_bills WHERE id = p_bill_id;
    IF p_payment_currency = bill.currency THEN
        IF p_rate IS NOT NULL THEN
            RAISE EXCEPTION 'Le règlement dans la même devise ne prend pas de taux.' USING ERRCODE = '22023';
        END IF;
        payment_id := public.pay_supplier_bill_from_account(
            p_bill_id, p_amount, p_payment_currency, p_reference,
            p_request_id, p_kind, p_account_id, p_method
        );
        UPDATE public.operational_treasury_postings
        SET document_currency = bill.currency, document_amount = p_amount
        WHERE source_type = 'supplier_payment' AND source_id = payment_id
          AND document_currency IS NULL;
        RETURN payment_id;
    END IF;

    IF p_rate IS NULL OR p_rate <= 0 OR p_rate >= 'Infinity'::numeric THEN
        RAISE EXCEPTION 'Saisissez un taux de change strictement positif.' USING ERRCODE = '22023';
    END IF;
    PERFORM public.validate_payment_account(p_method, p_kind, p_account_id);
    settled_amount := round(CASE WHEN p_payment_currency = 'USD'
        THEN p_amount * p_rate ELSE p_amount / p_rate END, 2);

    -- The existing payment routine locks the purchase and bill, checks the
    -- remaining debt, and makes a retry with the same request ID idempotent.
    paid := public.record_supplier_bill_payment(
        p_bill_id, settled_amount, bill.currency, p_reference, p_request_id
    );
    SELECT * INTO posting FROM public.operational_treasury_postings
    WHERE source_type = 'supplier_payment' AND source_id = paid.id;
    IF FOUND THEN
        IF ROW(posting.currency, posting.signed_amount, posting.applied_exchange_rate,
               posting.account_kind, posting.account_id, posting.payment_method)
           IS DISTINCT FROM ROW(p_payment_currency, -p_amount, p_rate,
                                p_kind, p_account_id, p_method) THEN
            RAISE EXCEPTION 'Référence de règlement déjà utilisée.' USING ERRCODE = '22023';
        END IF;
        RETURN paid.id;
    END IF;

    IF p_payment_currency = 'USD' THEN
        IF p_kind = 'cash' THEN
            SELECT current_balance INTO balance_before FROM public.cash_registers
            WHERE id = p_account_id AND currency = 'USD' FOR UPDATE;
        ELSE
            SELECT current_balance INTO balance_before FROM public.bank_accounts
            WHERE id = p_account_id AND currency = 'USD' FOR UPDATE;
        END IF;
        SELECT * INTO basis FROM public.treasury_usd_cost_basis
        WHERE account_kind = p_kind AND account_id = p_account_id FOR UPDATE;
        IF NOT FOUND OR basis.needs_reconciliation OR basis.usd_balance IS DISTINCT FROM balance_before
          OR basis.usd_balance = 0 THEN
            RAISE EXCEPTION 'Le coût moyen USD du compte doit être rapproché.' USING ERRCODE = '22023';
        END IF;
        usd_cost := basis.cost_cdf * p_amount / basis.usd_balance;
    ELSE
        SELECT exchange_rate INTO document_rate FROM public.purchases WHERE id = bill.purchase_id;
        IF document_rate IS NULL OR document_rate <= 1 OR document_rate >= 'Infinity'::numeric THEN
            RAISE EXCEPTION 'Le taux historique de la dette USD est indisponible.' USING ERRCODE = '22023';
        END IF;
    END IF;

    PERFORM public.post_operational_treasury('supplier_payment', paid.id, p_request_id,
        p_kind, p_account_id, p_payment_currency, -p_amount);
    UPDATE public.operational_treasury_postings
    SET payment_method = p_method, document_currency = bill.currency,
        document_amount = settled_amount, applied_exchange_rate = p_rate
    WHERE source_type = 'supplier_payment' AND source_id = paid.id;
    UPDATE public.supplier_bill_payments SET payment_method = p_method WHERE id = paid.id;

    INSERT INTO public.treasury_fx_results(source_type, source_id, reference_value_cdf, settlement_value_cdf)
    VALUES ('supplier_payment', paid.id, CASE WHEN p_payment_currency = 'USD'
        THEN settled_amount ELSE settled_amount * document_rate END,
        CASE WHEN p_payment_currency = 'USD' THEN usd_cost ELSE p_amount END);
    RETURN paid.id;
END;
$fn$;

REVOKE ALL ON FUNCTION public.settle_supplier_bill(uuid,numeric,text,numeric,text,uuid,text,uuid,text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.settle_supplier_bill(uuid,numeric,text,numeric,text,uuid,text,uuid,text)
    TO authenticated;


COMMIT;
