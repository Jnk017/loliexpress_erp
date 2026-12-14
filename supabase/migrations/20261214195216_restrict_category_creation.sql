BEGIN;
INSERT INTO public.permissions(code) VALUES ('categories.create');
INSERT INTO public.role_permissions(role_code, permission_code)
VALUES ('admin','categories.create'), ('manager','categories.create'),
       ('site_manager','categories.create');

DROP POLICY admin_manage_categories ON public.product_categories;
CREATE POLICY category_insert ON public.product_categories FOR INSERT TO authenticated
  WITH CHECK ((SELECT public.has_rbac_permission('categories.create')));
CREATE POLICY category_update ON public.product_categories FOR UPDATE TO authenticated
  USING ((SELECT public.has_rbac_permission('categories.create')))
  WITH CHECK ((SELECT public.has_rbac_permission('categories.create')));
CREATE POLICY category_delete ON public.product_categories FOR DELETE TO authenticated
  USING ((SELECT public.has_rbac_permission('categories.create')));

CREATE OR REPLACE FUNCTION public.create_expense_category(p_label text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE category_id uuid;
BEGIN
  IF NOT public.has_rbac_permission('categories.create') THEN
    RAISE EXCEPTION 'Expense category creation denied' USING ERRCODE='42501';
  END IF;
  IF coalesce(char_length(btrim(p_label)),0) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Invalid expense category' USING ERRCODE='22023';
  END IF;
  INSERT INTO public.expense_categories(label) VALUES (btrim(p_label))
    ON CONFLICT ((lower(btrim(label)))) DO NOTHING RETURNING id INTO category_id;
  IF category_id IS NULL THEN
    SELECT id INTO category_id FROM public.expense_categories
    WHERE lower(btrim(label))=lower(btrim(p_label));
  END IF;
  RETURN category_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_personnel_payment_category(p_label text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result uuid;
BEGIN
    IF NOT public.has_rbac_permission('categories.create') THEN
        RAISE EXCEPTION 'Payment category management denied' USING ERRCODE='42501';
    END IF;
    INSERT INTO public.personnel_payment_categories(label)
    VALUES (btrim(p_label)) RETURNING id INTO result;
    RETURN result;
END;
$$;
COMMIT;
