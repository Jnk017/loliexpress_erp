BEGIN;
SET LOCAL lock_timeout='5s';

INSERT INTO public.permissions(code) VALUES ('purchases.settle');
INSERT INTO public.role_permissions(role_code,permission_code) VALUES
  ('admin','purchases.settle'), ('manager','purchases.settle'), ('comptable','purchases.settle');

CREATE FUNCTION public.get_my_permissions()
RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(array_agg(DISTINCT rp.permission_code ORDER BY rp.permission_code), ARRAY[]::text[])
  FROM public.user_profiles p JOIN public.user_roles u ON u.user_id=p.id
  JOIN public.role_permissions rp ON rp.role_code=u.role_code
  WHERE p.id=auth.uid() AND p.is_active AND NOT p.must_change_password
$$;

CREATE FUNCTION public.has_rbac_permission(p_permission text)
RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  SELECT coalesce(p_permission=ANY(public.get_my_permissions()),false)
$$;

REVOKE ALL ON FUNCTION public.get_my_permissions(),public.has_rbac_permission(text)
FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_permissions(),public.has_rbac_permission(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_supplier_bill_payment(
    p_bill_id uuid,p_amount numeric,p_currency text,p_reference text,p_request_id uuid
)
RETURNS public.supplier_bill_payments LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $payment$
DECLARE
    bill_row public.supplier_bills%ROWTYPE;
    purchase_row public.purchases%ROWTYPE;
    payment_row public.supplier_bill_payments%ROWTYPE;
    purchase_paid numeric;
BEGIN
    IF NOT public.has_rbac_permission('purchases.settle') THEN
        RAISE EXCEPTION 'Supplier payment denied' USING ERRCODE = '42501';
    END IF;
    IF p_request_id IS NULL OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity')
        OR p_amount <= 0 OR round(p_amount,2) <> p_amount
        OR coalesce(length(btrim(p_reference)),0) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Invalid supplier payment' USING ERRCODE = '22023';
    END IF;
    SELECT p.* INTO purchase_row FROM public.purchases p
    JOIN public.supplier_bills b ON b.purchase_id = p.id
    WHERE b.id = p_bill_id FOR UPDATE OF p;
    IF NOT FOUND OR purchase_row.status = 'cancelled' THEN
        RAISE EXCEPTION 'Supplier bill unavailable' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT bill_row FROM public.supplier_bills WHERE id = p_bill_id FOR UPDATE;
    SELECT * INTO payment_row FROM public.supplier_bill_payments WHERE id = p_request_id;
    IF FOUND THEN
        IF payment_row.bill_id IS DISTINCT FROM p_bill_id OR payment_row.amount IS DISTINCT FROM p_amount
            OR payment_row.currency IS DISTINCT FROM p_currency OR payment_row.reference IS DISTINCT FROM btrim(p_reference)
            OR payment_row.entered_by IS DISTINCT FROM auth.uid() THEN
            RAISE EXCEPTION 'Payment request already used with different details' USING ERRCODE = '22023';
        END IF;
        RETURN payment_row;
    END IF;
    IF p_currency IS DISTINCT FROM bill_row.currency OR bill_row.amount_paid + p_amount > bill_row.amount THEN
        RAISE EXCEPTION 'Payment exceeds supplier debt or currency differs' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.supplier_bill_payments(id,bill_id,amount,currency,reference,entered_by)
    VALUES (p_request_id,p_bill_id,p_amount,p_currency,btrim(p_reference),auth.uid())
    RETURNING * INTO payment_row;
    UPDATE public.supplier_bills SET amount_paid = amount_paid + p_amount WHERE id = p_bill_id;
    SELECT sum(amount_paid) INTO purchase_paid FROM public.supplier_bills WHERE purchase_id = purchase_row.id;
    UPDATE public.purchases SET payment_status =
        CASE WHEN purchase_paid = purchase_row.total_amount THEN 'paid' ELSE 'partial' END
    WHERE id = purchase_row.id;
    RETURN payment_row;
END;
$payment$;

CREATE OR REPLACE FUNCTION public.pay_supplier_bill_from_account(
  p_bill_id uuid,p_amount numeric,p_currency text,p_reference text,p_request_id uuid,
  p_kind text,p_account_id uuid,p_method text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE paid public.supplier_bill_payments%ROWTYPE;
BEGIN
  IF NOT public.has_rbac_permission('purchases.settle') THEN
    RAISE EXCEPTION 'Supplier payment denied' USING ERRCODE='42501';
  END IF;
  PERFORM public.validate_payment_account(p_method,p_kind,p_account_id);
  paid := public.record_supplier_bill_payment(p_bill_id,p_amount,p_currency,p_reference,p_request_id);
  IF EXISTS (
    SELECT FROM public.operational_treasury_postings
    WHERE source_type='supplier_payment' AND source_id=paid.id
      AND coalesce(payment_method,CASE WHEN account_kind='cash' THEN 'cash' ELSE 'bank_transfer' END)<>p_method
  ) THEN
    RAISE EXCEPTION 'Conflicting payment method' USING ERRCODE='22023';
  END IF;
  PERFORM public.post_operational_treasury('supplier_payment',paid.id,p_request_id,
    p_kind,p_account_id,p_currency,-p_amount);
  UPDATE public.operational_treasury_postings SET payment_method=p_method
    WHERE source_type='supplier_payment' AND source_id=paid.id;
  UPDATE public.supplier_bill_payments SET payment_method=p_method WHERE id=paid.id;
  RETURN paid.id;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.settle_supplier_bill(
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
    IF auth.uid() IS NULL OR NOT public.has_rbac_permission('purchases.settle') THEN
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



ALTER TABLE public.restaurant_tickets
  ADD COLUMN table_label text CHECK (char_length(table_label) BETWEEN 1 AND 40),
  DROP CONSTRAINT restaurant_tickets_status_check,
  ADD CONSTRAINT restaurant_tickets_status_check
    CHECK (status IN ('ordered','preparing','prepared','served','sold','cancelled','lost'));

CREATE FUNCTION public.send_restaurant_ticket(p_request_id uuid,p_recipe_id uuid,p_warehouse_id uuid,p_quantity integer,p_table_label text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE existing public.restaurant_tickets%ROWTYPE;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.pos') THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    IF coalesce(char_length(btrim(p_table_label)),0) NOT BETWEEN 1 AND 40 THEN
        RAISE EXCEPTION 'Enter a table name' USING ERRCODE='22023';
    END IF;
    IF p_request_id IS NULL OR p_quantity IS NULL OR p_quantity<1 THEN
        RAISE EXCEPTION 'Invalid dish quantity' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text, 41));
    SELECT * INTO existing FROM public.restaurant_tickets WHERE id=p_request_id;
    IF FOUND THEN
        IF ROW(existing.recipe_id,existing.warehouse_id,existing.quantity,existing.created_by,existing.table_label)
            IS DISTINCT FROM ROW(p_recipe_id,p_warehouse_id,p_quantity,auth.uid(),btrim(p_table_label)) THEN
            RAISE EXCEPTION 'Ticket request already used' USING ERRCODE='22023';
        END IF;
        RETURN p_request_id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.warehouse_locations w
        WHERE w.id=p_warehouse_id AND w.is_active AND w.stock_purpose='kitchen')
       OR NOT EXISTS (SELECT 1 FROM public.restaurant_recipes r WHERE r.id=p_recipe_id
           AND r.price*p_quantity<1e16) THEN
        RAISE EXCEPTION 'Active kitchen and recipe required' USING ERRCODE='22023';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.restaurant_recipe_lines l
        WHERE l.recipe_id = p_recipe_id
          AND (l.quantity * p_quantity <> trunc(l.quantity * p_quantity)
               OR l.quantity * p_quantity > 2147483647)
    ) THEN
        RAISE EXCEPTION 'Quantity cannot be represented in the stock unit' USING ERRCODE='P4305';
    END IF;
    INSERT INTO public.restaurant_tickets(id,recipe_id,warehouse_id,quantity,created_by,table_label)
    VALUES (p_request_id,p_recipe_id,p_warehouse_id,p_quantity,auth.uid(),btrim(p_table_label));
    RETURN p_request_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.transition_restaurant_ticket(p_id uuid,p_action text,
    p_kind text DEFAULT NULL,p_account_id uuid DEFAULT NULL,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE ticket public.restaurant_tickets%ROWTYPE; recipe public.restaurant_recipes%ROWTYPE;
        ingredient record; required_quantity integer; exact_quantity numeric; preparation_movement_id uuid; cost numeric; total numeric := 0;
        stock public.inventory_stock%ROWTYPE; ledger_quantity bigint;
BEGIN
    IF NOT (CASE
        WHEN p_action IN ('prepare','ready') THEN public.has_rbac_permission('restaurant.kds')
        WHEN p_action IN ('cancel','serve') THEN
            public.has_rbac_permission('restaurant.pos') OR public.has_rbac_permission('restaurant.approve_cancellation')
        WHEN p_action='lose' THEN public.has_rbac_permission('restaurant.approve_cancellation')
        WHEN p_action='sell' THEN public.has_rbac_permission('restaurant.manage')
        ELSE false
    END) THEN
        RAISE EXCEPTION 'Restaurant action denied' USING ERRCODE='42501';
    END IF;
    SELECT * INTO STRICT ticket FROM public.restaurant_tickets WHERE id=p_id FOR UPDATE;
    IF p_action IN ('cancel','serve') AND ticket.created_by IS DISTINCT FROM auth.uid()
       AND NOT public.has_rbac_permission('restaurant.approve_cancellation') THEN
        RAISE EXCEPTION 'Restaurant ticket belongs to another server' USING ERRCODE='42501';
    END IF;
    SELECT * INTO STRICT recipe FROM public.restaurant_recipes WHERE id=ticket.recipe_id;
    IF p_action='prepare' AND ticket.status IN ('preparing','prepared') THEN RETURN; END IF;
    IF p_action='ready' AND ticket.status='prepared' THEN RETURN; END IF;
    IF p_action='serve' AND ticket.status='served' THEN RETURN; END IF;
    IF p_action='cancel' AND ticket.status='cancelled' THEN RETURN; END IF;
    IF p_action='lose' AND ticket.status='lost' AND ticket.loss_reason=btrim(p_reason) THEN RETURN; END IF;
    IF p_action='sell' AND ticket.status IN ('prepared','served','sold') THEN
        PERFORM public.post_operational_treasury('restaurant_sale',ticket.id,ticket.id,p_kind,
            p_account_id,recipe.currency,recipe.price*ticket.quantity);
        IF ticket.status IN ('prepared','served') THEN
            UPDATE public.restaurant_tickets SET status='sold',completed_at=now() WHERE id=ticket.id;
        END IF;
    ELSIF p_action='cancel' AND ticket.status='ordered' THEN
        UPDATE public.restaurant_tickets SET status='cancelled',completed_at=now() WHERE id=ticket.id;
    ELSIF p_action='ready' AND ticket.status='preparing' THEN
        UPDATE public.restaurant_tickets SET status='prepared' WHERE id=ticket.id;
    ELSIF p_action='serve' AND ticket.status='prepared' THEN
        UPDATE public.restaurant_tickets SET status='served',completed_at=now() WHERE id=ticket.id;
    ELSIF p_action='prepare' AND ticket.status='ordered' THEN
        PERFORM 1 FROM public.warehouse_locations WHERE id=ticket.warehouse_id
            AND is_active AND stock_purpose='kitchen' FOR SHARE;
        IF NOT FOUND THEN RAISE EXCEPTION 'Kitchen unavailable' USING ERRCODE='P4301'; END IF;
        FOR ingredient IN SELECT l.product_id,l.quantity,l.stock_unit,p.unit_of_measure,p.is_active
            FROM public.restaurant_recipe_lines l JOIN public.products p ON p.id=l.product_id
            WHERE l.recipe_id=ticket.recipe_id ORDER BY l.product_id
        LOOP
            exact_quantity := ingredient.quantity * ticket.quantity;
            IF exact_quantity <> trunc(exact_quantity) OR exact_quantity > 2147483647 THEN
                RAISE EXCEPTION 'Quantity cannot be represented in the stock unit' USING ERRCODE='P4305';
            END IF;
            required_quantity := exact_quantity::integer;
            SELECT * INTO stock FROM public.inventory_stock
            WHERE product_id=ingredient.product_id AND warehouse_id=ticket.warehouse_id FOR UPDATE;
            IF NOT FOUND OR stock.quantity<required_quantity OR ingredient.stock_unit<>ingredient.unit_of_measure
               OR NOT coalesce(ingredient.is_active,false) THEN
                RAISE EXCEPTION 'Insufficient or incompatible kitchen stock' USING ERRCODE='P4302';
            END IF;
            SELECT coalesce(sum(CASE m.movement_type WHEN 'out' THEN -m.quantity::bigint
                WHEN 'in' THEN m.quantity::bigint WHEN 'return' THEN m.quantity::bigint
                WHEN 'adjustment' THEN m.quantity::bigint ELSE 0 END),0)
            INTO ledger_quantity FROM public.stock_movements m
            WHERE m.product_id=ingredient.product_id AND m.warehouse_id=ticket.warehouse_id;
            IF ledger_quantity<>stock.quantity THEN
                RAISE EXCEPTION 'Reconcile kitchen stock before preparation' USING ERRCODE='P4302';
            END IF;
            INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,
                reference_type,reference_id,created_by)
            VALUES (ingredient.product_id,ticket.warehouse_id,'out',required_quantity,
                'restaurant_preparation',ticket.id,auth.uid()) RETURNING id INTO preparation_movement_id;
            SELECT -c.value_delta_cdf INTO cost FROM public.inventory_movement_costs c
            WHERE c.movement_id=preparation_movement_id;
            IF cost IS NULL THEN
                RAISE EXCEPTION 'Kitchen ingredients must be valued before preparation' USING ERRCODE='P4303';
            END IF;
            total := total+cost;
        END LOOP;
        UPDATE public.restaurant_tickets SET status=CASE WHEN ticket.table_label IS NULL THEN 'prepared' ELSE 'preparing' END,prepared_cost_cdf=total WHERE id=ticket.id;
    ELSIF p_action='lose' AND ticket.status IN ('preparing','prepared') AND
        coalesce(char_length(btrim(p_reason)),0) BETWEEN 1 AND 250 THEN
        INSERT INTO public.expenses(id,category,description,amount,currency,status,
            requested_by,created_by,expense_date,executed_at,urgency)
        VALUES (ticket.id,'Perte/Casse Restaurant',btrim(p_reason),
            round(ticket.prepared_cost_cdf,2),'CDF','executed',auth.uid(),auth.uid(),
            (now() AT TIME ZONE 'Africa/Kinshasa')::date,now(),'normal');
        UPDATE public.restaurant_tickets SET status='lost',loss_expense_id=ticket.id,
            loss_reason=btrim(p_reason),completed_at=now() WHERE id=ticket.id;
    ELSE
        RAISE EXCEPTION 'Invalid restaurant ticket transition' USING ERRCODE='P4304';
    END IF;
END;
$$;

CREATE FUNCTION public.get_restaurant_workflow(p_screen text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF p_screen IS NULL OR p_screen NOT IN ('pos','kds')
        OR NOT public.has_rbac_permission('restaurant.'||p_screen) THEN
        RAISE EXCEPTION 'Restaurant screen denied' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'recipes',CASE WHEN p_screen='pos' THEN coalesce((
            SELECT jsonb_agg(jsonb_build_object('id',latest.id,'name',d.name) ORDER BY d.name)
            FROM public.restaurant_dishes d CROSS JOIN LATERAL (
              SELECT r.id FROM public.restaurant_recipes r WHERE r.dish_id=d.id ORDER BY r.version DESC LIMIT 1
            ) latest),'[]'::jsonb) ELSE '[]'::jsonb END,
        'kitchens',CASE WHEN p_screen='pos' THEN coalesce((
            SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY name)
            FROM public.warehouse_locations WHERE is_active AND stock_purpose='kitchen'
        ),'[]'::jsonb) ELSE '[]'::jsonb END,
        'tickets',coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at,t.id) FROM (
            SELECT x.id,x.status,x.table_label,x.quantity,x.created_at,r.dish_name AS dish,w.name AS kitchen
            FROM public.restaurant_tickets x JOIN public.restaurant_recipes r ON r.id=x.recipe_id
            JOIN public.warehouse_locations w ON w.id=x.warehouse_id
            WHERE x.status IN ('ordered','preparing','prepared')
              AND (p_screen='kds' OR x.created_by=auth.uid()
                   OR public.has_rbac_permission('restaurant.approve_cancellation'))
            ORDER BY x.created_at,x.id
        ) t),'[]'::jsonb)
    ) INTO result;
    RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.send_restaurant_ticket(uuid,uuid,uuid,integer,text),
  public.get_restaurant_workflow(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.send_restaurant_ticket(uuid,uuid,uuid,integer,text),
  public.get_restaurant_workflow(text) TO authenticated;
CREATE OR REPLACE FUNCTION public.admin_update_user_roles(
    p_user_id uuid,p_full_name text,p_phone text,p_company_name text,
    p_primary_role text,p_roles text[]
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    previous_roles text[];
    selected_roles text[];
    profile public.user_profiles%ROWTYPE;
    primary_role public.user_role;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Role assignment requires a super admin' USING ERRCODE='42501';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('admin_update_user_roles',0));
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Role assignment requires a super admin' USING ERRCODE='42501';
    END IF;
    IF coalesce(length(btrim(p_full_name)),0) = 0 OR
       coalesce(cardinality(p_roles),0) NOT BETWEEN 1 AND 11 OR
       EXISTS (SELECT 1 FROM unnest(p_roles) input(code)
               WHERE NOT EXISTS (SELECT 1 FROM public.roles r WHERE r.code=input.code)) THEN
        RAISE EXCEPTION 'Invalid profile or role selection' USING ERRCODE='22023';
    END IF;
    SELECT legacy_role INTO primary_role FROM public.roles WHERE code=p_primary_role;
    IF (p_primary_role IS NULL AND EXISTS (
          SELECT 1 FROM unnest(p_roles) input(code)
          WHERE input.code NOT IN ('waiter','chef')
        ))
        OR (p_primary_role IS NOT NULL AND (primary_role IS NULL OR NOT (p_primary_role=ANY(p_roles))))
        OR (('admin'=ANY(p_roles)) <> coalesce(primary_role='admin',false)) THEN
        RAISE EXCEPTION 'Select a compatible primary role' USING ERRCODE='22023';
    END IF;
    SELECT * INTO STRICT profile FROM public.user_profiles WHERE id=p_user_id FOR UPDATE;
    SELECT coalesce(array_agg(role_code ORDER BY role_code),ARRAY[]::text[]) INTO previous_roles
    FROM public.user_roles WHERE user_id=p_user_id;
    SELECT array_agg(DISTINCT input.code ORDER BY input.code) INTO selected_roles
    FROM unnest(p_roles) input(code);
    IF p_user_id=auth.uid() AND
       (selected_roles IS DISTINCT FROM previous_roles OR primary_role IS DISTINCT FROM profile.role) THEN
        RAISE EXCEPTION 'A super admin cannot change their own role assignment' USING ERRCODE='42501';
    END IF;

    UPDATE public.user_profiles
    SET full_name=btrim(p_full_name),phone=nullif(btrim(p_phone),''),
        company_name=nullif(btrim(p_company_name),''),role=primary_role
    WHERE id=p_user_id;

    DELETE FROM public.user_roles WHERE user_id=p_user_id AND NOT (role_code=ANY(selected_roles));
    INSERT INTO public.user_roles(user_id,role_code)
    SELECT p_user_id,unnest(selected_roles) ON CONFLICT DO NOTHING;
    IF selected_roles IS DISTINCT FROM previous_roles OR primary_role IS DISTINCT FROM profile.role THEN
        INSERT INTO public.audit_logs(table_name,record_id,action_type,old_values,new_values,user_id)
        VALUES ('user_roles',p_user_id,'update',
            jsonb_build_object('roles',previous_roles,'primary_role',profile.role),
            jsonb_build_object('roles',selected_roles,'primary_role',primary_role),auth.uid());
    END IF;
END;
$$;


COMMIT;
