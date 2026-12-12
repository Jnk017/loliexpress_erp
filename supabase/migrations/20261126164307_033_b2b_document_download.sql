-- Expose attachments only through the customer's own invoice or delivery.
CREATE POLICY b2b_read_own_delivered_documents ON public.document_attachments
FOR SELECT TO authenticated
USING (
  (SELECT public.is_b2b_customer())
  AND (
    (entity_type = 'invoice' AND EXISTS (
      SELECT 1 FROM public.invoices i
      JOIN public.customers c ON c.id = i.customer_id
      WHERE i.id = entity_id AND c.user_id = (SELECT auth.uid())
    ))
    OR
    (entity_type = 'delivery' AND EXISTS (
      SELECT 1 FROM public.deliveries d
      JOIN public.sales_orders o ON o.id = d.order_id
      JOIN public.customers c ON c.id = o.customer_id
      WHERE d.id = entity_id AND c.user_id = (SELECT auth.uid())
    ))
  )
);

-- Non-admin writers may publish only files in their own upload namespace.
CREATE POLICY document_publish_own_path_insert ON public.document_attachments
AS RESTRICTIVE FOR INSERT TO authenticated
WITH CHECK (
  (SELECT public.is_admin()) OR entity_type NOT IN ('invoice', 'delivery')
  OR (uploaded_by = (SELECT auth.uid()) AND split_part(file_path, '/', 1) = (SELECT auth.uid())::text)
);

CREATE POLICY document_publish_own_path_update ON public.document_attachments
AS RESTRICTIVE FOR UPDATE TO authenticated
USING (
  (SELECT public.is_admin()) OR entity_type NOT IN ('invoice', 'delivery')
  OR (uploaded_by = (SELECT auth.uid()) AND split_part(file_path, '/', 1) = (SELECT auth.uid())::text)
)
WITH CHECK (
  (SELECT public.is_admin()) OR entity_type NOT IN ('invoice', 'delivery')
  OR (uploaded_by = (SELECT auth.uid()) AND split_part(file_path, '/', 1) = (SELECT auth.uid())::text)
);

CREATE INDEX IF NOT EXISTS idx_document_attachments_file_path
ON public.document_attachments (file_path);

CREATE POLICY b2b_download_own_document ON storage.objects
FOR SELECT TO authenticated
USING (
  bucket_id = 'erp-documents'
  AND (SELECT public.is_b2b_customer())
  AND EXISTS (
    SELECT 1 FROM public.document_attachments a
    WHERE a.file_path = objects.name AND a.entity_type IN ('invoice', 'delivery')
  )
);
