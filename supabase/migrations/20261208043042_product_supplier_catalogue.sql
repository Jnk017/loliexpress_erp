BEGIN;

ALTER TABLE public.products
    ADD COLUMN supplier_id uuid REFERENCES public.suppliers(id) ON DELETE RESTRICT;
GRANT SELECT (supplier_id) ON public.products TO authenticated;

CREATE INDEX products_supplier_id_idx ON public.products(supplier_id)
WHERE supplier_id IS NOT NULL;

CREATE FUNCTION public.list_procurement_catalogue()
RETURNS TABLE (id uuid, name text, supplier_id uuid)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF coalesce(public.current_user_role(), '') NOT IN ('admin', 'acheteur') THEN
        RAISE EXCEPTION 'Procurement product choices denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.name::text, p.supplier_id
    FROM public.products AS p
    JOIN public.suppliers AS s ON s.id = p.supplier_id
    WHERE p.is_active AND s.is_active
    ORDER BY p.name, p.id;
END;
$$;

REVOKE ALL ON FUNCTION public.list_procurement_catalogue() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_procurement_catalogue() TO authenticated;

CREATE FUNCTION public.enforce_purchase_item_supplier()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.product_id IS NOT DISTINCT FROM OLD.product_id
           AND NEW.purchase_id IS NOT DISTINCT FROM OLD.purchase_id THEN
            RETURN NEW;
        END IF;
    END IF;

    PERFORM 1
    FROM public.purchases AS po
    JOIN public.products AS p ON p.supplier_id = po.supplier_id
    JOIN public.suppliers AS s ON s.id = po.supplier_id
    WHERE po.id = NEW.purchase_id AND p.id = NEW.product_id
      AND p.is_active AND s.is_active
    FOR SHARE OF po, p, s;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product is not available from this supplier'
            USING ERRCODE = 'P4201';
    END IF;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_purchase_item_supplier()
FROM PUBLIC, anon, authenticated;

CREATE TRIGGER enforce_purchase_item_supplier
BEFORE INSERT OR UPDATE OF product_id, purchase_id ON public.purchase_items
FOR EACH ROW EXECUTE FUNCTION public.enforce_purchase_item_supplier();

COMMIT;
