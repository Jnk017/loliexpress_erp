BEGIN;

CREATE FUNCTION public.is_valid_product_packaging(config jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE STRICT
SET search_path = ''
AS $$
DECLARE
    base_unit text;
    packages jsonb;
    package record;
BEGIN
    IF jsonb_typeof(config) IS DISTINCT FROM 'object'
       OR jsonb_typeof(config->'base_unit') IS DISTINCT FROM 'string'
       OR jsonb_typeof(config->'packages') IS DISTINCT FROM 'object'
       OR (config - 'base_unit' - 'packages') <> '{}'::jsonb THEN
        RETURN false;
    END IF;

    base_unit := config->>'base_unit';
    packages := config->'packages';
    IF base_unit NOT IN ('bouteille', 'g', 'pièce', 'kg', 'ml', 'litre', 'mètre') THEN
        RETURN false;
    END IF;

    FOR package IN SELECT key, value FROM jsonb_each(packages) LOOP
        IF package.key <> btrim(package.key)
           OR char_length(package.key) NOT BETWEEN 1 AND 48
           OR lower(package.key) = lower(base_unit)
           OR jsonb_typeof(package.value) <> 'number'
           OR package.value::text !~ '^[1-9][0-9]{0,9}$' THEN
            RETURN false;
        END IF;
        IF package.value::text::bigint > 2147483647 THEN
            RETURN false;
        END IF;
    END LOOP;

    RETURN NOT EXISTS (
        SELECT 1 FROM jsonb_object_keys(packages) AS keys(label)
        GROUP BY lower(label) HAVING count(*) > 1
    );
END;
$$;

REVOKE ALL ON FUNCTION public.is_valid_product_packaging(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_valid_product_packaging(jsonb) TO authenticated, service_role;

ALTER TABLE public.products
    ADD COLUMN inventory_packaging jsonb
    CHECK (inventory_packaging IS NULL OR public.is_valid_product_packaging(inventory_packaging));

GRANT SELECT (inventory_packaging) ON public.products TO authenticated;

COMMENT ON COLUMN public.products.inventory_packaging IS
    'Catalogue configuration. Each package count is expressed in the declared base unit. Existing transaction quantities are independent of this configuration.';

COMMIT;
