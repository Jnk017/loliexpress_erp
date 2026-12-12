BEGIN;
SET LOCAL lock_timeout = '5s';

ALTER TABLE public.restaurant_recipe_lines
    ALTER COLUMN quantity TYPE numeric USING quantity::numeric,
    ADD CONSTRAINT restaurant_recipe_lines_quantity_precision_check
    CHECK (quantity <= 2147483647 AND quantity = round(quantity,6));

-- Recipe doses may be fractional. Stock movements remain exact whole
-- base units, so never round the quantity when creating or preparing a ticket.
CREATE OR REPLACE FUNCTION public.save_restaurant_recipe(p_dish_id uuid,p_name text,p_price numeric,
    p_currency text,p_ingredients jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE dish uuid := p_dish_id; recipe uuid; next_version integer; inserted integer;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Recipe management denied' USING ERRCODE='42501';
    END IF;
    IF coalesce(char_length(btrim(p_name)),0) NOT BETWEEN 1 AND 120
       OR p_price IS NULL OR p_price::text IN ('NaN','Infinity','-Infinity')
       OR p_price<=0 OR p_price>=1e10 OR p_price<>round(p_price,2)
       OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD')
       OR jsonb_typeof(p_ingredients) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Invalid recipe' USING ERRCODE='22023';
    END IF;
    IF jsonb_array_length(p_ingredients) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'At least one ingredient required' USING ERRCODE='22023';
    END IF;
    IF dish IS NULL THEN
        INSERT INTO public.restaurant_dishes(name) VALUES (btrim(p_name)) RETURNING id INTO dish;
    ELSE
        UPDATE public.restaurant_dishes SET name=btrim(p_name) WHERE id=dish;
        IF NOT FOUND THEN RAISE EXCEPTION 'Dish not found' USING ERRCODE='P0002'; END IF;
    END IF;
    SELECT coalesce(max(version),0)+1 INTO next_version FROM public.restaurant_recipes WHERE dish_id=dish;
    INSERT INTO public.restaurant_recipes(dish_id,version,dish_name,price,currency,created_by)
    VALUES (dish,next_version,btrim(p_name),p_price,p_currency,auth.uid()) RETURNING id INTO recipe;
    INSERT INTO public.restaurant_recipe_lines(recipe_id,product_id,quantity,stock_unit)
    SELECT recipe,p.id,i.quantity,p.unit_of_measure
    FROM jsonb_to_recordset(p_ingredients) i(product_id uuid,quantity numeric,stock_unit text)
    JOIN public.products p ON p.id=i.product_id AND p.is_active AND p.unit_of_measure=i.stock_unit
    WHERE i.quantity > 0 AND i.quantity <= 2147483647
      AND i.quantity = round(i.quantity,6) AND coalesce(p.inventory_packaging->>'base_unit',p.unit_of_measure)=p.unit_of_measure;
    GET DIAGNOSTICS inserted=ROW_COUNT;
    IF inserted<>jsonb_array_length(p_ingredients) THEN
        RAISE EXCEPTION 'Invalid ingredient or stock unit' USING ERRCODE='22023';
    END IF;
    RETURN dish;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_restaurant_ticket(p_request_id uuid,p_recipe_id uuid,p_warehouse_id uuid,p_quantity integer)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE existing public.restaurant_tickets%ROWTYPE;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    IF p_request_id IS NULL OR p_quantity IS NULL OR p_quantity<1 THEN
        RAISE EXCEPTION 'Invalid dish quantity' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(p_request_id::text, 41));
    SELECT * INTO existing FROM public.restaurant_tickets WHERE id=p_request_id;
    IF FOUND THEN
        IF ROW(existing.recipe_id,existing.warehouse_id,existing.quantity,existing.created_by)
            IS DISTINCT FROM ROW(p_recipe_id,p_warehouse_id,p_quantity,auth.uid()) THEN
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
    INSERT INTO public.restaurant_tickets(id,recipe_id,warehouse_id,quantity,created_by)
    VALUES (p_request_id,p_recipe_id,p_warehouse_id,p_quantity,auth.uid());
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

COMMIT;
