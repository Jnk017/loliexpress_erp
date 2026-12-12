ALTER TABLE public.products
    ADD COLUMN unit_of_measure text NOT NULL DEFAULT 'pièce'
        CHECK (unit_of_measure IN ('pièce', 'kg', 'litre', 'mètre', 'carton', 'paquet')),
    ADD COLUMN min_stock_level integer NOT NULL DEFAULT 0
        CHECK (min_stock_level >= 0);

GRANT SELECT (unit_of_measure, min_stock_level) ON public.products TO authenticated;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'product-images', 'product-images', false, 5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp']
);

CREATE POLICY product_images_read ON storage.objects FOR SELECT TO authenticated
USING (
    bucket_id = 'product-images'
    AND (
        (SELECT public.is_admin())
        OR EXISTS (
            SELECT 1 FROM public.products AS product
            WHERE product.image_url = 'product-images/' || objects.name
        )
    )
);

CREATE POLICY product_images_upload ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
    bucket_id = 'product-images'
    AND (SELECT public.is_admin())
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
);

CREATE POLICY product_images_delete_unused ON storage.objects FOR DELETE TO authenticated
USING (
    bucket_id = 'product-images'
    AND (SELECT public.is_admin())
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND NOT EXISTS (
        SELECT 1 FROM public.products AS product
        WHERE product.image_url = 'product-images/' || objects.name
    )
);
