BEGIN;

ALTER TABLE public.exchange_rates
  ADD COLUMN buyer_rate numeric(18,6),
  ADD COLUMN seller_rate numeric(18,6),
  ADD CONSTRAINT exchange_rates_bid_ask_check CHECK (
    (buyer_rate IS NULL AND seller_rate IS NULL)
    OR (buyer_rate IS NOT NULL AND seller_rate IS NOT NULL
        AND buyer_rate > 0 AND seller_rate >= buyer_rate)
  );

-- Preserve all existing callers of transfer_stock. Resolve and lock the
-- catalogue conversion before handing the base quantity to the atomic RPC.
CREATE FUNCTION public.transfer_stock_packaged(
  p_product_id uuid,
  p_source_id uuid,
  p_destination_id uuid,
  p_quantity integer,
  p_unit text,
  p_reason text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_base text;
  v_packages jsonb;
  v_factor integer;
BEGIN
  IF NOT public.has_rbac_permission('stock.manage') THEN
    RAISE EXCEPTION 'Stock transfer denied' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR nullif(btrim(p_unit), '') IS NULL THEN
    RAISE EXCEPTION 'Invalid transfer quantity or unit' USING ERRCODE = '22023';
  END IF;
  SELECT coalesce(unit_of_measure, 'pièce'), inventory_packaging
    INTO v_base, v_packages
    FROM public.products WHERE id = p_product_id AND is_active FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product unavailable' USING ERRCODE = '23503';
  END IF;
  IF lower(btrim(p_unit)) = lower(v_base) THEN
    v_factor := 1;
  ELSIF v_packages->>'base_unit' = v_base THEN
    SELECT units::integer INTO v_factor
      FROM jsonb_each_text(v_packages->'packages') AS p(label, units)
      WHERE lower(label) = lower(btrim(p_unit));
  END IF;
  IF v_factor IS NULL OR v_factor <= 0 THEN
    RAISE EXCEPTION 'Unknown transfer unit' USING ERRCODE = '22023';
  END IF;
  RETURN public.transfer_stock(p_product_id, p_source_id, p_destination_id,
    public.purchase_base_quantity(p_quantity, v_factor), p_reason);
END;
$function$;

REVOKE ALL ON FUNCTION public.transfer_stock_packaged(uuid, uuid, uuid, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_stock_packaged(uuid, uuid, uuid, integer, text, text) TO authenticated;

COMMIT;
