BEGIN;
SET LOCAL lock_timeout = '5s';

LOCK TABLE public.warehouse_locations IN SHARE ROW EXCLUSIVE MODE;

-- Preserve every warehouse ID and its history. Keep the oldest name
-- in each group and give the other records a distinct reference.
WITH ranked AS (
  SELECT id, name,
         row_number() OVER (
           PARTITION BY lower(btrim(name)) ORDER BY created_at NULLS LAST, id
         ) AS position
  FROM public.warehouse_locations
)
UPDATE public.warehouse_locations w
SET name = left(btrim(r.name), 50) || ' · ' || r.id::text
FROM ranked r
WHERE w.id = r.id AND r.position > 1;

CREATE UNIQUE INDEX warehouse_locations_name_normalized_uidx
ON public.warehouse_locations (lower(btrim(name)));

-- A direct DELETE must never cascade through stock or its journal.
ALTER TABLE public.inventory_stock
  DROP CONSTRAINT inventory_stock_warehouse_id_fkey,
  ADD CONSTRAINT inventory_stock_warehouse_id_fkey FOREIGN KEY (warehouse_id)
    REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;
ALTER TABLE public.stock_movements
  DROP CONSTRAINT stock_movements_warehouse_id_fkey,
  ADD CONSTRAINT stock_movements_warehouse_id_fkey FOREIGN KEY (warehouse_id)
    REFERENCES public.warehouse_locations(id) ON DELETE RESTRICT;

REVOKE TRUNCATE ON public.warehouse_locations FROM anon, authenticated;

COMMIT;
