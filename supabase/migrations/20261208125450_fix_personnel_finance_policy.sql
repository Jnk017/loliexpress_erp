ALTER POLICY personnel_employee_read ON public.personnel_employees
USING ((SELECT public.can_read_finance()));

ALTER POLICY personnel_category_read ON public.personnel_payment_categories
USING ((SELECT public.can_read_finance()));

ALTER POLICY personnel_payment_read ON public.personnel_payments
USING ((SELECT public.can_read_finance()));

ALTER POLICY personnel_proof_insert ON storage.objects
WITH CHECK (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.can_read_finance())
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

ALTER POLICY personnel_proof_read ON storage.objects
USING (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.can_read_finance())
    AND ((storage.foldername(name))[1] = (SELECT auth.uid())::text
        OR EXISTS (SELECT 1 FROM public.personnel_payments p WHERE p.proof_path = objects.name)));

ALTER POLICY personnel_proof_remove_unused ON storage.objects
USING (bucket_id = 'personnel-payment-proofs'
    AND (SELECT public.can_read_finance())
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND NOT EXISTS (SELECT 1 FROM public.personnel_payments p WHERE p.proof_path = objects.name));
