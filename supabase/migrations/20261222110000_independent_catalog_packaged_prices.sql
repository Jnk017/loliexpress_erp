BEGIN;

ALTER TABLE public.products ADD COLUMN sale_packaged_prices jsonb;
GRANT SELECT (sale_packaged_prices) ON public.products TO authenticated;

-- Freeze the prices previously implied by the catalogue for existing products.
ALTER TABLE public.products DISABLE TRIGGER audit_products;
UPDATE public.products p
SET sale_packaged_prices = (
  SELECT jsonb_object_agg(u.key, round(p.unit_price * u.value::numeric, 2))
  FROM jsonb_each_text(p.inventory_packaging->'packages') u
)
WHERE p.inventory_packaging->>'base_unit' = p.unit_of_measure;
ALTER TABLE public.products ENABLE TRIGGER audit_products;

CREATE FUNCTION public.valid_sale_packaged_prices(prices jsonb, packaging jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN prices IS NULL THEN true
    WHEN jsonb_typeof(prices) <> 'object' THEN false
    ELSE NOT EXISTS (
      SELECT 1 FROM jsonb_each(prices) t
      WHERE NOT coalesce((packaging->'packages') ? t.key, false)
        OR CASE WHEN jsonb_typeof(t.value) = 'number'
                THEN (t.value::text)::numeric < 0
                  OR (t.value::text)::numeric <> round((t.value::text)::numeric, 2)
                ELSE true END
    ) AND NOT EXISTS (
      SELECT 1 FROM jsonb_object_keys(coalesce(packaging->'packages','{}'::jsonb)) u(key)
      WHERE NOT prices ? u.key
    )
  END
$$;

ALTER TABLE public.products ADD CONSTRAINT products_valid_sale_packaged_prices
CHECK (public.valid_sale_packaged_prices(sale_packaged_prices, inventory_packaging));

CREATE FUNCTION public.catalog_sale_packaged_price(
  p public.products, unit_name text
) RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN lower(btrim(unit_name)) = lower(coalesce(p.unit_of_measure,'pièce'))
    THEN p.unit_price
    ELSE (
      SELECT (p.sale_packaged_prices->>u.key)::numeric
      FROM jsonb_each_text(p.inventory_packaging->'packages') u
      WHERE lower(u.key) = lower(btrim(unit_name))
        AND p.inventory_packaging->>'base_unit' = p.unit_of_measure
      LIMIT 1
    )
  END
$$;

REVOKE ALL ON FUNCTION public.catalog_sale_packaged_price(public.products,text)
FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.list_customer_packaged_prices(p_customer_id uuid)
RETURNS TABLE(product_id uuid, product_name text, sale_unit text, currency text,
              price numeric, catalog_price numeric, catalog_currency text, legacy boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM public.require_customer_price_manager(p_customer_id);
  RETURN QUERY
  SELECT tariff.product_id,p.name::text,tariff.sale_unit,tariff.currency,tariff.price,
         public.catalog_sale_packaged_price(p,tariff.sale_unit),p.currency::text,false
  FROM public.customer_packaged_prices tariff
  JOIN public.products p ON p.id=tariff.product_id
  WHERE tariff.customer_id=p_customer_id
  UNION ALL
  SELECT tariff.product_id,p.name::text,coalesce(p.unit_of_measure,'pièce')::text,
         tariff.currency,tariff.unit_price,p.unit_price,p.currency::text,true
  FROM public.customer_product_prices tariff JOIN public.products p ON p.id=tariff.product_id
  WHERE tariff.customer_id=p_customer_id
  ORDER BY 2,3,4;
END;
$$;

CREATE OR REPLACE FUNCTION public.resolve_customer_sale_price(
  p_customer_id uuid, p_product_id uuid, p_unit text, p_factor integer,
  p_currency text, p_rate numeric
) RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  amount numeric;
  source_currency text;
BEGIN
  SELECT
    coalesce(pack.price, legacy.unit_price, public.catalog_sale_packaged_price(p,p_unit)),
    coalesce(pack.currency,legacy.currency,p.currency)
  INTO amount,source_currency
  FROM public.products p
  LEFT JOIN LATERAL (
    SELECT t.price,t.currency FROM public.customer_packaged_prices t
    WHERE t.customer_id=p_customer_id AND t.product_id=p.id
      AND t.sale_unit=lower(btrim(p_unit))
    ORDER BY (t.currency=p_currency) DESC
    LIMIT 1
  ) pack ON true
  LEFT JOIN public.customer_product_prices legacy
    ON legacy.customer_id=p_customer_id AND legacy.product_id=p.id
   AND lower(btrim(p_unit))=lower(coalesce(p.unit_of_measure,'pièce'))
  WHERE p.id=p_product_id AND p.is_active;
  IF amount IS NULL OR amount < 0 OR amount::text IN ('NaN','Infinity','-Infinity')
     OR source_currency IS NULL OR source_currency NOT IN ('CDF','USD') OR p_currency IS NULL OR p_currency NOT IN ('CDF','USD') THEN
    RAISE EXCEPTION 'Tarif produit indisponible' USING ERRCODE='22023';
  END IF;
  IF source_currency = p_currency THEN RETURN amount; END IF;
  IF p_rate IS NULL OR p_rate <= 0 OR p_rate::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Taux USD/CDF indisponible' USING ERRCODE='22023';
  END IF;
  RETURN CASE WHEN p_currency='USD' THEN amount/p_rate ELSE amount*p_rate END;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_b2b_packaged_catalog_offers(p_product_ids uuid[])
RETURNS TABLE(product_id uuid, unit_price numeric, currency text, negotiated boolean,
              in_stock boolean, packaged_prices jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT o.product_id,o.unit_price,o.currency,o.negotiated,o.in_stock,
    coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'unit',u.key,'price',coalesce(t.price,public.catalog_sale_packaged_price(p,u.key)),
        'currency',coalesce(t.currency,p.currency),'negotiated',t.price IS NOT NULL
      ) ORDER BY u.value::integer DESC,u.key)
      FROM jsonb_each_text(p.inventory_packaging->'packages') u
      LEFT JOIN LATERAL (
        SELECT tariff.price,tariff.currency FROM public.customer_packaged_prices tariff
        JOIN public.customers c ON c.id=tariff.customer_id
        WHERE c.user_id=auth.uid() AND c.is_active AND tariff.product_id=o.product_id
          AND tariff.sale_unit=lower(u.key)
        ORDER BY (tariff.currency=p.currency) DESC,tariff.currency,tariff.customer_id
        LIMIT 1
      ) t ON true
      WHERE p.inventory_packaging->>'base_unit'=p.unit_of_measure
        AND coalesce(t.price,public.catalog_sale_packaged_price(p,u.key)) IS NOT NULL
    ),'[]'::jsonb)
  FROM public.get_b2b_catalog_offers(p_product_ids) o
  JOIN public.products p ON p.id=o.product_id
$$;

COMMIT;
