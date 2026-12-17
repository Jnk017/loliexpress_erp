CREATE FUNCTION public.list_purchase_sites()
RETURNS TABLE(id uuid,name text,destinations text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
  SELECT site.id,site.name::text,array_agg(distinct depot.stock_purpose)
  FROM public.warehouse_locations site
  JOIN public.warehouse_locations depot ON depot.is_active
    AND coalesce(depot.kitchen_site_warehouse_id,depot.id)=site.id
  WHERE site.is_active AND site.kitchen_site_warehouse_id IS NULL
    AND public.has_rbac_permission('purchases.manage')
    AND public.can_access_warehouse(site.id) AND public.can_access_warehouse(depot.id)
  GROUP BY site.id,site.name ORDER BY site.name,site.id
$$;
CREATE FUNCTION public.create_purchase_at_site(p_supplier_id uuid, p_items jsonb, p_currency text, p_exchange_rate numeric, p_notes text, p_stock_purpose text, p_site_id uuid)
 RETURNS purchases
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    purchase_row public.purchases%ROWTYPE;
    item record;
    total numeric := 0;
    rate numeric := 1;
BEGIN
    IF NOT public.has_rbac_permission('purchases.manage') THEN
        RAISE EXCEPTION 'Purchase creation denied' USING ERRCODE = '42501';
    END IF;
    IF p_site_id IS NULL OR p_stock_purpose IS NULL OR NOT EXISTS (
      SELECT FROM public.list_purchase_sites() s
      WHERE s.id=p_site_id AND p_stock_purpose=ANY(s.destinations)
    ) THEN
      RAISE EXCEPTION 'Purchase site or stock destination unavailable' USING ERRCODE='42501';
    END IF;
    IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR p_currency IS NULL
       OR p_currency NOT IN ('CDF', 'USD') THEN
        RAISE EXCEPTION 'Invalid purchase data' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Invalid purchase item count' USING ERRCODE = '22023';
    END IF;
    IF p_currency = 'USD' THEN
        SELECT e.rate INTO rate FROM public.exchange_rates e
        WHERE e.currency_pair = 'USD/CDF' AND e.effective_at <= now() AND e.rate > 0
          AND e.rate::text NOT IN ('NaN', 'Infinity', '-Infinity')
        ORDER BY e.effective_at DESC, e.id DESC LIMIT 1;
        IF rate IS NULL OR (p_exchange_rate IS NOT NULL AND
            (p_exchange_rate::text IN ('NaN', 'Infinity', '-Infinity')
             OR abs(rate - p_exchange_rate) > greatest(0.0001, rate * 0.001))) THEN
            RAISE EXCEPTION 'Missing or stale USD/CDF rate' USING ERRCODE = '22023';
        END IF;
    END IF;
    FOR item IN SELECT * FROM jsonb_to_recordset(p_items)
        AS x(product_id uuid, quantity integer, unit_cost numeric)
    LOOP
        IF item.product_id IS NULL OR item.quantity IS NULL OR item.quantity < 1
            OR item.unit_cost IS NULL OR item.unit_cost < 0
            OR item.unit_cost::text IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Invalid purchase item' USING ERRCODE = '22023';
        END IF;
        total := total + round(round(item.unit_cost, 2) * item.quantity, 2);
    END LOOP;
    INSERT INTO public.purchases(supplier_id, total_amount, currency, exchange_rate, status,
        payment_status, created_by, notes, warehouse_id, stock_purpose)
    VALUES (p_supplier_id, total, p_currency, rate, 'pending', 'pending', auth.uid(), p_notes, p_site_id, p_stock_purpose)
    RETURNING * INTO purchase_row;
    INSERT INTO public.purchase_items(purchase_id, product_id, quantity, unit_cost, total_cost,
        purchase_unit, base_units_per_purchase_unit)
    SELECT purchase_row.id, x.product_id, x.quantity, round(x.unit_cost, 2),
        round(round(x.unit_cost, 2) * x.quantity, 2), x.purchase_unit, x.base_units_per_purchase_unit
    FROM jsonb_to_recordset(p_items) AS x(product_id uuid, quantity integer, unit_cost numeric,
        purchase_unit text, base_units_per_purchase_unit integer);
    RETURN purchase_row;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_purchase_sites(),
  public.create_purchase_at_site(uuid,jsonb,text,numeric,text,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_purchase_sites(),
  public.create_purchase_at_site(uuid,jsonb,text,numeric,text,text,uuid) TO authenticated;
