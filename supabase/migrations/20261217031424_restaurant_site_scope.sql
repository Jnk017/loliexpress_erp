CREATE OR REPLACE FUNCTION public.list_restaurant_sites()
RETURNS TABLE(id uuid, name text, stock_purpose text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT public.has_rbac_permission('restaurant.manage') THEN
    RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT w.id,w.name,w.stock_purpose FROM public.warehouse_locations w
    WHERE w.is_active AND public.can_access_warehouse(w.id) ORDER BY w.name,w.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.attach_restaurant_kitchen(p_site_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE site public.warehouse_locations; kitchen_id uuid;
BEGIN
  IF NOT public.has_rbac_permission('restaurant.manage') THEN
    RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
  END IF;
  IF NOT public.can_access_warehouse(p_site_id) THEN
    RAISE EXCEPTION 'Kitchen site access denied' USING ERRCODE='42501';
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

CREATE OR REPLACE FUNCTION public.create_kitchen_warehouse(p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result uuid;
BEGIN
    IF NOT public.has_rbac_permission('restaurant.manage')
       OR NOT public.has_global_warehouse_access() THEN
        RAISE EXCEPTION 'Kitchen management denied' USING ERRCODE='42501';
    END IF;
    IF coalesce(char_length(btrim(p_name)),0) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Kitchen name required' USING ERRCODE='22023';
    END IF;
    INSERT INTO public.warehouse_locations(name,is_active,stock_purpose)
    VALUES (btrim(p_name),true,'kitchen') RETURNING id INTO result;
    RETURN result;
END;
$function$;

