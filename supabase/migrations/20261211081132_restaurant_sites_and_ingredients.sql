BEGIN;

ALTER TABLE public.products ADD COLUMN is_kitchen_ingredient boolean NOT NULL DEFAULT false;
UPDATE public.products p SET is_kitchen_ingredient = true
WHERE EXISTS (SELECT 1 FROM public.restaurant_recipe_lines l WHERE l.product_id = p.id);
GRANT SELECT (is_kitchen_ingredient) ON public.products TO authenticated;

ALTER TABLE public.warehouse_locations ADD COLUMN kitchen_site_warehouse_id uuid
    REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
ALTER TABLE public.warehouse_locations ADD CONSTRAINT kitchen_site_requires_kitchen
    CHECK (kitchen_site_warehouse_id IS NULL OR
          (stock_purpose = 'kitchen' AND kitchen_site_warehouse_id <> id));
CREATE UNIQUE INDEX warehouse_single_linked_kitchen
    ON public.warehouse_locations(kitchen_site_warehouse_id)
    WHERE kitchen_site_warehouse_id IS NOT NULL;

CREATE FUNCTION public.list_restaurant_sites()
RETURNS TABLE(id uuid, name text, stock_purpose text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('restaurant.manage') THEN
    RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT w.id,w.name,w.stock_purpose FROM public.warehouse_locations w
    WHERE w.is_active ORDER BY w.name,w.id;
END;
$$;

CREATE FUNCTION public.attach_restaurant_kitchen(p_site_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE site public.warehouse_locations; kitchen_id uuid;
BEGIN
  IF NOT public.has_rbac_permission('restaurant.manage') THEN
    RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
  END IF;
  SELECT * INTO site FROM public.warehouse_locations WHERE id=p_site_id FOR UPDATE;
  IF NOT FOUND OR NOT site.is_active THEN
    RAISE EXCEPTION 'Active warehouse required' USING ERRCODE='22023';
  END IF;
  IF site.stock_purpose='kitchen' THEN RETURN site.id; END IF;
  SELECT id INTO kitchen_id FROM public.warehouse_locations
     WHERE kitchen_site_warehouse_id=site.id;
  IF FOUND THEN
    UPDATE public.warehouse_locations SET is_active=true WHERE id=kitchen_id;
    RETURN kitchen_id;
  END IF;
  INSERT INTO public.warehouse_locations(name,is_active,stock_purpose,kitchen_site_warehouse_id)
  VALUES (left(site.name, 109) || ' · Cuisine',true,'kitchen',site.id)
  RETURNING id INTO kitchen_id;
  RETURN kitchen_id;
END;
$$;

REVOKE ALL ON FUNCTION public.list_restaurant_sites(), public.attach_restaurant_kitchen(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_restaurant_sites(), public.attach_restaurant_kitchen(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_restaurant_pilot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage') THEN
        RAISE EXCEPTION 'Restaurant pilot denied' USING ERRCODE='42501';
    END IF;
    SELECT jsonb_build_object(
        'kitchens',coalesce((SELECT jsonb_agg(jsonb_build_object('id',w.id,'name',w.name) ORDER BY w.name)
            FROM public.warehouse_locations w WHERE w.is_active AND w.stock_purpose='kitchen'),'[]'::jsonb),
        'ingredients',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,
            'stock_unit',p.unit_of_measure) ORDER BY p.name,p.id) FROM public.products p WHERE p.is_active AND p.is_kitchen_ingredient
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
$function$;

CREATE OR REPLACE FUNCTION public.save_restaurant_recipe(p_dish_id uuid, p_name text, p_price numeric, p_currency text, p_ingredients jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE dish uuid := p_dish_id; recipe uuid; next_version integer; inserted integer;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage') THEN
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
    JOIN public.products p ON p.id=i.product_id AND p.is_active AND p.is_kitchen_ingredient AND p.unit_of_measure=i.stock_unit
    WHERE i.quantity > 0 AND i.quantity <= 2147483647
      AND i.quantity = round(i.quantity,6) AND coalesce(p.inventory_packaging->>'base_unit',p.unit_of_measure)=p.unit_of_measure;
    GET DIAGNOSTICS inserted=ROW_COUNT;
    IF inserted<>jsonb_array_length(p_ingredients) THEN
        RAISE EXCEPTION 'Invalid ingredient or stock unit' USING ERRCODE='22023';
    END IF;
    RETURN dish;
END;
$function$;

COMMIT;
