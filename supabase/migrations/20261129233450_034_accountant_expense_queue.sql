-- Accountants need read access to approved expenses for the payment queue.
-- Payments remain restricted to the transactional RPC.
CREATE POLICY accountant_read_approved_expenses ON public.expenses
FOR SELECT TO authenticated
USING ((SELECT public.is_comptable()) AND status IN ('pending_payment', 'paid'));
