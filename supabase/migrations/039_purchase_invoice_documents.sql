CREATE POLICY procurement_read_purchase_documents ON public.document_attachments
FOR SELECT TO authenticated
USING (
    entity_type = 'purchase_order'
    AND (SELECT public.can_read_procurement())
    AND EXISTS (SELECT 1 FROM public.purchases WHERE id = entity_id)
);

CREATE POLICY buyer_attach_purchase_document ON public.document_attachments
FOR INSERT TO authenticated
WITH CHECK (
    entity_type = 'purchase_order'
    AND (SELECT public.is_acheteur())
    AND uploaded_by = (SELECT auth.uid())
    AND split_part(file_path, '/', 1) = (SELECT auth.uid())::text
    AND split_part(file_path, '/', 2) = 'purchase_order'
    AND EXISTS (SELECT 1 FROM public.purchases WHERE id = entity_id)
);

CREATE POLICY procurement_read_purchase_document_files ON storage.objects
FOR SELECT TO authenticated
USING (
    bucket_id = 'erp-documents'
    AND (SELECT public.can_read_procurement())
    AND EXISTS (
        SELECT 1 FROM public.document_attachments
        WHERE entity_type = 'purchase_order' AND file_path = objects.name
    )
);
