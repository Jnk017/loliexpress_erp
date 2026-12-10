BEGIN;

ALTER TABLE public.warehouse_locations
    ADD COLUMN stock_purpose text NOT NULL DEFAULT 'resale'
    CHECK (stock_purpose IN ('resale','kitchen'));
ALTER TABLE public.purchases ADD COLUMN stock_purpose text NOT NULL DEFAULT 'resale'
    CHECK (stock_purpose IN ('resale','kitchen'));

CREATE FUNCTION public.keep_warehouse_stock_purpose()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
    IF NEW.stock_purpose IS DISTINCT FROM OLD.stock_purpose THEN
        RAISE EXCEPTION 'Create a separate warehouse for another stock purpose' USING ERRCODE='P4301';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER keep_warehouse_stock_purpose BEFORE UPDATE OF stock_purpose ON public.warehouse_locations
FOR EACH ROW EXECUTE FUNCTION public.keep_warehouse_stock_purpose();

CREATE FUNCTION public.create_kitchen_warehouse(p_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result uuid;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
    END IF;
    IF coalesce(char_length(btrim(p_name)),0) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Kitchen name required' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.warehouse_locations(name,is_active,stock_purpose)
    VALUES (btrim(p_name),true,'kitchen') RETURNING id INTO result;
    RETURN result;
END;
$$;

CREATE FUNCTION public.create_destination_purchase(
    p_supplier_id uuid,p_items jsonb,p_currency text,p_exchange_rate numeric,
    p_notes text,p_stock_purpose text
) RETURNS public.purchases LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result public.purchases%ROWTYPE;
BEGIN
    IF p_stock_purpose IS NULL OR p_stock_purpose NOT IN ('resale','kitchen') THEN
        RAISE EXCEPTION 'Invalid stock destination' USING ERRCODE='22023';
    END IF;
    result := public.create_purchase_with_items(p_supplier_id,p_items,p_currency,p_exchange_rate,p_notes);
    IF p_stock_purpose = 'kitchen' THEN
        UPDATE public.purchases SET stock_purpose=p_stock_purpose WHERE id=result.id
        RETURNING * INTO result;
    END IF;
    RETURN result;
END;
$$;

CREATE FUNCTION public.enforce_receipt_stock_purpose()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.purchase_items i JOIN public.purchases p ON p.id=i.purchase_id
        JOIN public.warehouse_locations w ON w.id=NEW.warehouse_id
        WHERE i.id=NEW.purchase_item_id AND p.stock_purpose=w.stock_purpose
    ) THEN
        RAISE EXCEPTION 'Warehouse does not match purchase destination' USING ERRCODE='P4301';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER enforce_receipt_stock_purpose BEFORE INSERT ON public.purchase_receipts
FOR EACH ROW EXECUTE FUNCTION public.enforce_receipt_stock_purpose();

CREATE FUNCTION public.enforce_resale_handover()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM public.warehouse_locations
        WHERE id=NEW.warehouse_id AND stock_purpose='kitchen') THEN
        RAISE EXCEPTION 'Customer orders require resale stock' USING ERRCODE='P4301';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER enforce_resale_handover BEFORE INSERT ON public.stock_handovers
FOR EACH ROW EXECUTE FUNCTION public.enforce_resale_handover();

CREATE FUNCTION public.list_destination_purchase_receipts()
RETURNS TABLE (purchase_number text,purchase_item_id uuid,product_name text,
    remaining_quantity integer,purchase_unit text,stock_unit text,
    base_units_per_purchase_unit integer,stock_purpose text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    IF coalesce(public.current_user_role(),'') NOT IN ('admin','warehouse_staff') THEN
        RAISE EXCEPTION 'Warehouse receipt queue denied' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT p.purchase_number,i.id,product.name,i.quantity-coalesce(i.received_quantity,0),
        i.purchase_unit,i.stock_unit,i.base_units_per_purchase_unit,p.stock_purpose
    FROM public.purchases p JOIN public.purchase_items i ON i.purchase_id=p.id
    JOIN public.products product ON product.id=i.product_id
    WHERE p.status IN ('pending','partial') AND i.quantity>coalesce(i.received_quantity,0)
    ORDER BY p.created_at,p.id,i.id;
END;
$$;

CREATE TABLE public.restaurant_dishes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 120)
);
CREATE TABLE public.restaurant_recipes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    dish_id uuid NOT NULL REFERENCES public.restaurant_dishes(id),
    version integer NOT NULL CHECK (version>0),
    dish_name text NOT NULL,
    price numeric(12,2) NOT NULL CHECK (price>0),
    currency text NOT NULL CHECK (currency IN ('CDF','USD')),
    created_by uuid NOT NULL REFERENCES public.user_profiles(id),
    UNIQUE(dish_id,version)
);
CREATE TABLE public.restaurant_recipe_lines (
    recipe_id uuid NOT NULL REFERENCES public.restaurant_recipes(id),
    product_id uuid NOT NULL REFERENCES public.products(id),
    quantity integer NOT NULL CHECK (quantity>0),
    stock_unit text NOT NULL,
    PRIMARY KEY(recipe_id,product_id)
);
CREATE INDEX restaurant_recipe_lines_product_idx ON public.restaurant_recipe_lines(product_id);
CREATE TABLE public.restaurant_tickets (
    id uuid PRIMARY KEY,
    recipe_id uuid NOT NULL REFERENCES public.restaurant_recipes(id),
    warehouse_id uuid NOT NULL REFERENCES public.warehouse_locations(id),
    quantity integer NOT NULL CHECK (quantity>0),
    status text NOT NULL DEFAULT 'ordered'
        CHECK (status IN ('ordered','prepared','sold','cancelled','lost')),
    created_by uuid NOT NULL REFERENCES public.user_profiles(id),
    created_at timestamptz NOT NULL DEFAULT now(),
    prepared_cost_cdf numeric(48,12),
    loss_expense_id uuid UNIQUE REFERENCES public.expenses(id),
    loss_reason text,
    completed_at timestamptz
);
CREATE INDEX restaurant_tickets_created_idx ON public.restaurant_tickets(created_at DESC,id);

ALTER TABLE public.restaurant_dishes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.restaurant_recipes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.restaurant_recipe_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.restaurant_tickets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.restaurant_dishes,public.restaurant_recipes,
    public.restaurant_recipe_lines,public.restaurant_tickets FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.save_restaurant_recipe(p_dish_id uuid,p_name text,p_price numeric,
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
    FROM jsonb_to_recordset(p_ingredients) i(product_id uuid,quantity integer,stock_unit text)
    JOIN public.products p ON p.id=i.product_id AND p.is_active AND p.unit_of_measure=i.stock_unit
    WHERE i.quantity>0 AND coalesce(p.inventory_packaging->>'base_unit',p.unit_of_measure)=p.unit_of_measure;
    GET DIAGNOSTICS inserted=ROW_COUNT;
    IF inserted<>jsonb_array_length(p_ingredients) THEN
        RAISE EXCEPTION 'Invalid ingredient or stock unit' USING ERRCODE='22023';
    END IF;
    RETURN dish;
END;
$$;

CREATE FUNCTION public.create_restaurant_ticket(p_request_id uuid,p_recipe_id uuid,p_warehouse_id uuid,p_quantity integer)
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
    INSERT INTO public.restaurant_tickets(id,recipe_id,warehouse_id,quantity,created_by)
    VALUES (p_request_id,p_recipe_id,p_warehouse_id,p_quantity,auth.uid());
    RETURN p_request_id;
END;
$$;

CREATE FUNCTION public.transition_restaurant_ticket(p_id uuid,p_action text,
    p_kind text DEFAULT NULL,p_account_id uuid DEFAULT NULL,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE ticket public.restaurant_tickets%ROWTYPE; recipe public.restaurant_recipes%ROWTYPE;
        ingredient record; required_quantity integer; movement_id uuid; cost numeric; total numeric := 0;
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
                'restaurant_preparation',ticket.id,auth.uid()) RETURNING id INTO movement_id;
            SELECT -c.value_delta_cdf INTO cost FROM public.inventory_movement_costs c
            WHERE c.movement_id=movement_id;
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

CREATE FUNCTION public.get_restaurant_pilot()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result jsonb;
BEGIN
    IF coalesce(public.current_user_role(),'') <> 'admin' THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'kitchens',coalesce((SELECT jsonb_agg(jsonb_build_object('id',w.id,'name',w.name) ORDER BY w.name)
            FROM public.warehouse_locations w WHERE w.is_active AND w.stock_purpose='kitchen'),'[]'::jsonb),
        'ingredients',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,
            'stock_unit',p.unit_of_measure) ORDER BY p.name,p.id) FROM public.products p WHERE p.is_active
            AND coalesce(p.inventory_packaging->>'base_unit',p.unit_of_measure)=p.unit_of_measure),'[]'::jsonb),
        'recipes',coalesce((SELECT jsonb_agg(jsonb_build_object('dish_id',d.id,'name',d.name,
            'id',r.id,'version',r.version,'price',r.price,'currency',r.currency,
            'lines',(SELECT jsonb_agg(jsonb_build_object('product_id',l.product_id,'quantity',l.quantity,
                'stock_unit',l.stock_unit,'name',p.name) ORDER BY p.name,p.id)
                FROM public.restaurant_recipe_lines l JOIN public.products p ON p.id=l.product_id
                WHERE l.recipe_id=r.id)
            ) ORDER BY d.name,d.id) FROM public.restaurant_dishes d
            CROSS JOIN LATERAL (SELECT * FROM public.restaurant_recipes rr
                WHERE rr.dish_id=d.id ORDER BY rr.version DESC LIMIT 1) r),'[]'::jsonb),
        'tickets',coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id) FROM (
            SELECT t.id,t.quantity,t.status,t.created_at,t.prepared_cost_cdf,t.loss_reason,
                r.price,r.currency,r.version,r.dish_name AS dish,w.name AS kitchen
            FROM public.restaurant_tickets t JOIN public.restaurant_recipes r ON r.id=t.recipe_id
            JOIN public.warehouse_locations w ON w.id=t.warehouse_id
            ORDER BY t.created_at DESC,t.id LIMIT 50
        ) x),'[]'::jsonb)
    ) INTO result;
    RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.keep_warehouse_stock_purpose(),public.enforce_receipt_stock_purpose(),public.enforce_resale_handover(),
    public.create_kitchen_warehouse(text),public.create_destination_purchase(uuid,jsonb,text,numeric,text,text),
    public.list_destination_purchase_receipts(),public.save_restaurant_recipe(uuid,text,numeric,text,jsonb),
    public.create_restaurant_ticket(uuid,uuid,uuid,integer),
    public.transition_restaurant_ticket(uuid,text,text,uuid,text),public.get_restaurant_pilot()
FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.create_kitchen_warehouse(text),
    public.create_destination_purchase(uuid,jsonb,text,numeric,text,text),
    public.list_destination_purchase_receipts(),public.save_restaurant_recipe(uuid,text,numeric,text,jsonb),
    public.create_restaurant_ticket(uuid,uuid,uuid,integer),
    public.transition_restaurant_ticket(uuid,text,text,uuid,text),public.get_restaurant_pilot()
TO authenticated;

COMMIT;
