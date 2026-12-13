BEGIN;
CREATE OR REPLACE FUNCTION public.can_access_warehouse(p_site uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT public.has_cross_site_visibility() OR EXISTS (
   SELECT FROM public.user_warehouses a JOIN public.user_profiles u ON u.id=a.user_id
   JOIN public.warehouse_locations w ON w.id=p_site AND w.is_active
   JOIN public.warehouse_locations assigned ON assigned.id=a.warehouse_id AND assigned.is_active
   WHERE a.user_id=auth.uid() AND u.is_active AND NOT coalesce(u.must_change_password,false)
     AND (a.warehouse_id=w.id OR (w.stock_purpose='kitchen' AND a.warehouse_id=w.kitchen_site_warehouse_id))
 )
$$;

CREATE OR REPLACE FUNCTION public.send_restaurant_ticket(p_request_id uuid,p_recipe_id uuid,p_warehouse_id uuid,p_quantity integer,p_table_label text)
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
    IF NOT public.can_access_warehouse(p_warehouse_id) THEN
        RAISE EXCEPTION 'Kitchen access denied' USING ERRCODE='42501';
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
    IF NOT public.can_access_warehouse(ticket.warehouse_id) THEN
        RAISE EXCEPTION 'Kitchen access denied' USING ERRCODE='42501';
    END IF;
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

CREATE OR REPLACE FUNCTION public.get_restaurant_workflow(p_screen text)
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
              AND public.can_access_warehouse(id)
        ),'[]'::jsonb) ELSE '[]'::jsonb END,
        'tickets',coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at,t.id) FROM (
            SELECT x.id,x.status,x.table_label,x.quantity,x.created_at,r.dish_name AS dish,w.name AS kitchen
            FROM public.restaurant_tickets x JOIN public.restaurant_recipes r ON r.id=x.recipe_id
            JOIN public.warehouse_locations w ON w.id=x.warehouse_id
            WHERE x.status IN ('ordered','preparing','prepared')
              AND public.can_access_warehouse(x.warehouse_id)
              AND (p_screen='kds' OR x.created_by=auth.uid()
                   OR public.has_rbac_permission('restaurant.approve_cancellation'))
            ORDER BY x.created_at,x.id
        ) t),'[]'::jsonb)
    ) INTO result;
    RETURN result;
END;
$$;

COMMIT;
