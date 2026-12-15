CREATE FUNCTION public.get_b2b_catalog_offers(p_product_ids uuid[])
RETURNS TABLE(product_id uuid, unit_price numeric, currency text,
              negotiated boolean, in_stock boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    actor uuid := auth.uid();
    v_customer_id uuid;
    site_id uuid;
BEGIN
    IF actor IS NULL OR NOT public.has_rbac_permission('customer.portal') THEN
        RAISE EXCEPTION 'Accès au catalogue client refusé' USING ERRCODE = '42501';
    END IF;
    IF p_product_ids IS NULL OR cardinality(p_product_ids) > 100 THEN
        RAISE EXCEPTION 'Lot de produits invalide' USING ERRCODE = '22023';
    END IF;

    SELECT c.id, w.id INTO STRICT v_customer_id, site_id
    FROM public.customers c
    JOIN public.user_profiles u ON u.id = c.user_id
    LEFT JOIN public.warehouse_locations w ON w.id = u.warehouse_id AND w.is_active
    WHERE c.user_id = actor AND c.is_active;

    RETURN QUERY
        SELECT p.id, coalesce(cp.unit_price,p.unit_price)::numeric,
               coalesce(cp.currency,p.currency)::text, cp.product_id IS NOT NULL,
               CASE WHEN site_id IS NOT NULL THEN EXISTS (
                   SELECT 1 FROM public.inventory_stock s
                   WHERE s.product_id = p.id AND s.warehouse_id = site_id AND s.quantity > 0
               ) END
        FROM public.products p
        LEFT JOIN public.customer_product_prices cp
            ON cp.customer_id = v_customer_id AND cp.product_id = p.id
        WHERE p.id = ANY(p_product_ids) AND p.is_active;
EXCEPTION
    WHEN no_data_found OR too_many_rows THEN
        RAISE EXCEPTION 'Un compte client actif est requis' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.get_b2b_catalog_offers(uuid[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_b2b_catalog_offers(uuid[]) TO authenticated;
