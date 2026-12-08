CREATE OR REPLACE FUNCTION public.transition_restaurant_ticket(p_id uuid,p_action text,
    p_kind text DEFAULT NULL,p_account_id uuid DEFAULT NULL,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE ticket public.restaurant_tickets%ROWTYPE; recipe public.restaurant_recipes%ROWTYPE;
        ingredient record; required_quantity integer; preparation_movement_id uuid; cost numeric; total numeric := 0;
        stock public.inventory_stock%ROWTYPE; ledger_quantity bigint;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    SELECT * INTO STRICT ticket FROM public.restaurant_tickets WHERE id=p_id FOR UPDATE;
    SELECT * INTO STRICT recipe FROM public.restaurant_recipes WHERE id=ticket.recipe_id;
    IF p_action='prepare' AND ticket.status='prepared' THEN RETURN; END IF;
    IF p_action='cancel' AND ticket.status='cancelled' THEN RETURN; END IF;
    IF p_action='lose' AND ticket.status='lost' AND ticket.loss_reason=btrim(p_reason) THEN RETURN; END IF;
    IF p_action='sell' AND ticket.status IN ('prepared','sold') THEN
        PERFORM public.post_operational_treasury('restaurant_sale',ticket.id,ticket.id,p_kind,
            p_account_id,recipe.currency,recipe.price*ticket.quantity);
        IF ticket.status='prepared' THEN
            UPDATE public.restaurant_tickets SET status='sold',completed_at=now() WHERE id=ticket.id;
        END IF;
    ELSIF p_action='cancel' AND ticket.status='ordered' THEN
        UPDATE public.restaurant_tickets SET status='cancelled',completed_at=now() WHERE id=ticket.id;
    ELSIF p_action='prepare' AND ticket.status='ordered' THEN
        PERFORM 1 FROM public.warehouse_locations WHERE id=ticket.warehouse_id
            AND is_active AND stock_purpose='kitchen' FOR SHARE;
        IF NOT FOUND THEN RAISE EXCEPTION 'Kitchen unavailable' USING ERRCODE='P4301'; END IF;
        FOR ingredient IN SELECT l.product_id,l.quantity,l.stock_unit,p.unit_of_measure,p.is_active
            FROM public.restaurant_recipe_lines l JOIN public.products p ON p.id=l.product_id
            WHERE l.recipe_id=ticket.recipe_id ORDER BY l.product_id
        LOOP
            required_quantity := public.purchase_base_quantity(ingredient.quantity,ticket.quantity);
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
        UPDATE public.restaurant_tickets SET status='prepared',prepared_cost_cdf=total WHERE id=ticket.id;
    ELSIF p_action='lose' AND ticket.status='prepared' AND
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
