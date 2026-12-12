BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL search_path = public, extensions, pg_catalog;

-- Only approved role grants feed these policies. Scoped row predicates and
-- restrictive cost boundaries remain in force.
INSERT INTO public.permissions(code) VALUES
    ('security.admin'),
    ('sales.backoffice'),
    ('finance.expenses.approve'),
    ('finance.expenses.pay'),
    ('invoices.accounting.read'),
    ('warehouses.manage'),
    ('deliveries.manage'),
    ('fx.rates.manage'),
    ('returns.review'),
    ('documents.admin');
INSERT INTO public.role_permissions(role_code,permission_code) VALUES
    ('admin','security.admin'),
    ('admin','sales.backoffice'),
    ('manager','sales.backoffice'),
    ('admin','finance.expenses.approve'),
    ('manager','finance.expenses.approve'),
    ('admin','finance.expenses.pay'),
    ('manager','finance.expenses.pay'),
    ('comptable','finance.expenses.pay'),
    ('admin','invoices.accounting.read'),
    ('manager','invoices.accounting.read'),
    ('comptable','invoices.accounting.read'),
    ('admin','warehouses.manage'),
    ('manager','warehouses.manage'),
    ('admin','deliveries.manage'),
    ('manager','deliveries.manage'),
    ('admin','fx.rates.manage'),
    ('manager','fx.rates.manage'),
    ('admin','returns.review'),
    ('manager','returns.review'),
    ('comptable','returns.review'),
    ('warehouse_staff','returns.review'),
    ('admin','documents.admin');

ALTER POLICY "accounting_entries_finance_manage" ON "public"."accounting_entries"
    USING (public.has_rbac_permission('finance.reports'))
    WITH CHECK (public.has_rbac_permission('finance.reports'));

ALTER POLICY "ai_insights_admin_manage" ON "public"."ai_insights"
    USING (public.has_rbac_permission('finance.reports'))
    WITH CHECK (public.has_rbac_permission('finance.reports'));

ALTER POLICY "ai_insights_admin_read" ON "public"."ai_insights"
    USING ((public.has_rbac_permission('finance.reports') OR public.has_rbac_permission('finance.reports')));

ALTER POLICY "admin_manage_correlations" ON "public"."anomaly_correlation_patterns"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_all_audit_logs" ON "public"."audit_logs"
    USING (public.has_rbac_permission('audit.read'));

ALTER POLICY "admin_full_access_automation_rules" ON "public"."automation_rules"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "bank_accounts_admin_comptable_manage" ON "public"."bank_accounts"
    USING (public.has_rbac_permission('finance.treasury'))
    WITH CHECK (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "bank_accounts_finance_read" ON "public"."bank_accounts"
    USING (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "bank_transactions_admin_comptable_manage" ON "public"."bank_transactions"
    USING (public.has_rbac_permission('finance.treasury'))
    WITH CHECK (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "bank_transactions_finance_read" ON "public"."bank_transactions"
    USING (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "warehouse_staff_manage_scans" ON "public"."barcode_scans"
    USING ((public.has_rbac_permission('stock.manage') OR public.has_rbac_permission('stock.manage')))
    WITH CHECK ((public.has_rbac_permission('stock.manage') OR public.has_rbac_permission('stock.manage')));

ALTER POLICY "cash_movements_admin_comptable_manage" ON "public"."cash_movements"
    USING (public.has_rbac_permission('finance.treasury'))
    WITH CHECK (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "cash_movements_finance_read" ON "public"."cash_movements"
    USING (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "cash_registers_admin_comptable_manage" ON "public"."cash_registers"
    USING (public.has_rbac_permission('finance.treasury'))
    WITH CHECK (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "cash_registers_finance_read" ON "public"."cash_registers"
    USING (public.has_rbac_permission('finance.treasury'));

ALTER POLICY "read_inspected_customer_returns" ON "public"."customer_return_inspections"
    USING ((public.has_rbac_permission('returns.review') OR public.has_rbac_permission('returns.review') OR public.has_rbac_permission('returns.review')));

ALTER POLICY "admin_manage_deliveries" ON "public"."deliveries"
    USING (public.has_rbac_permission('deliveries.manage'))
    WITH CHECK (public.has_rbac_permission('deliveries.manage'));

ALTER POLICY "delivery_agent_read_assigned_deliveries" ON "public"."deliveries"
    USING ((public.has_rbac_permission('deliveries.assigned') AND (route_id IN ( SELECT delivery_routes.id
   FROM delivery_routes
  WHERE (delivery_routes.driver_id = auth.uid())))));

ALTER POLICY "users_view_relevant_deliveries" ON "public"."deliveries"
    USING (((SELECT public.has_rbac_permission('customer.portal')) AND EXISTS (SELECT 1 FROM public.sales_orders o JOIN public.customers c ON c.id=o.customer_id WHERE o.id=deliveries.order_id AND c.user_id=(SELECT auth.uid()))) OR ((SELECT public.has_rbac_permission('deliveries.assigned')) AND EXISTS (SELECT 1 FROM public.delivery_routes r WHERE r.id=deliveries.route_id AND r.driver_id=(SELECT auth.uid()))) OR (SELECT public.has_rbac_permission('deliveries.manage')));

ALTER POLICY "warehouse_read_pending_deliveries" ON "public"."deliveries"
    USING ((public.has_rbac_permission('purchases.receive') AND (status = 'pending'::delivery_status)));

ALTER POLICY "admin_manage_routes" ON "public"."delivery_routes"
    USING (public.has_rbac_permission('deliveries.manage'))
    WITH CHECK (public.has_rbac_permission('deliveries.manage'));

ALTER POLICY "delivery_agent_read_routes" ON "public"."delivery_routes"
    USING ((public.has_rbac_permission('deliveries.assigned') AND (driver_id = auth.uid())));

ALTER POLICY "drivers_view_own_routes" ON "public"."delivery_routes"
    USING (((SELECT public.has_rbac_permission('deliveries.assigned')) AND driver_id=(SELECT auth.uid())) OR (SELECT public.has_rbac_permission('deliveries.manage')));

ALTER POLICY "admin_view_device_fingerprints" ON "public"."device_fingerprints"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_documents" ON "public"."document_attachments"
    USING (public.has_rbac_permission('documents.admin'))
    WITH CHECK (public.has_rbac_permission('documents.admin'));

ALTER POLICY "b2b_read_own_delivered_documents" ON "public"."document_attachments"
    USING ((( SELECT public.has_rbac_permission('customer.portal') AS is_b2b_customer) AND (((entity_type = 'invoice'::attachment_entity_type) AND (EXISTS ( SELECT 1
   FROM (invoices i
     JOIN customers c ON ((c.id = i.customer_id)))
  WHERE ((i.id = document_attachments.entity_id) AND (c.user_id = ( SELECT auth.uid() AS uid)))))) OR ((entity_type = 'delivery'::attachment_entity_type) AND (EXISTS ( SELECT 1
   FROM ((deliveries d
     JOIN sales_orders o ON ((o.id = d.order_id)))
     JOIN customers c ON ((c.id = o.customer_id)))
  WHERE ((d.id = document_attachments.entity_id) AND (c.user_id = ( SELECT auth.uid() AS uid)))))))));

ALTER POLICY "buyer_attach_purchase_document" ON "public"."document_attachments"
    WITH CHECK (((entity_type = 'purchase_order'::attachment_entity_type) AND ( SELECT public.has_rbac_permission('purchases.manage') AS is_acheteur) AND (uploaded_by = ( SELECT auth.uid() AS uid)) AND (split_part(file_path, '/'::text, 1) = (( SELECT auth.uid() AS uid))::text) AND (split_part(file_path, '/'::text, 2) = 'purchase_order'::text) AND (EXISTS ( SELECT 1
   FROM purchases
  WHERE (purchases.id = document_attachments.entity_id)))));

ALTER POLICY "document_publish_own_path_insert" ON "public"."document_attachments"
    WITH CHECK ((( SELECT public.has_rbac_permission('documents.admin') AS is_admin) OR (entity_type <> ALL (ARRAY['invoice'::attachment_entity_type, 'delivery'::attachment_entity_type])) OR ((uploaded_by = ( SELECT auth.uid() AS uid)) AND (split_part(file_path, '/'::text, 1) = (( SELECT auth.uid() AS uid))::text))));

ALTER POLICY "document_publish_own_path_update" ON "public"."document_attachments"
    USING ((( SELECT public.has_rbac_permission('documents.admin') AS is_admin) OR (entity_type <> ALL (ARRAY['invoice'::attachment_entity_type, 'delivery'::attachment_entity_type])) OR ((uploaded_by = ( SELECT auth.uid() AS uid)) AND (split_part(file_path, '/'::text, 1) = (( SELECT auth.uid() AS uid))::text))))
    WITH CHECK ((( SELECT public.has_rbac_permission('documents.admin') AS is_admin) OR (entity_type <> ALL (ARRAY['invoice'::attachment_entity_type, 'delivery'::attachment_entity_type])) OR ((uploaded_by = ( SELECT auth.uid() AS uid)) AND (split_part(file_path, '/'::text, 1) = (( SELECT auth.uid() AS uid))::text))));

ALTER POLICY "procurement_read_purchase_documents" ON "public"."document_attachments"
    USING (((entity_type = 'purchase_order'::attachment_entity_type) AND ( SELECT public.has_rbac_permission('purchases.cost.read') AS can_read_procurement) AND (EXISTS ( SELECT 1
   FROM purchases
  WHERE (purchases.id = document_attachments.entity_id)))));

ALTER POLICY "sales_rep_manage_customer_documents" ON "public"."document_attachments"
    USING ((public.has_rbac_permission('customers.assigned') AND (entity_type = 'customer'::attachment_entity_type) AND (EXISTS ( SELECT 1
   FROM customers c
  WHERE ((c.id = document_attachments.entity_id) AND (c.commercial_id = auth.uid()))))))
    WITH CHECK ((public.has_rbac_permission('customers.assigned') AND (entity_type = 'customer'::attachment_entity_type) AND (EXISTS ( SELECT 1
   FROM customers c
  WHERE ((c.id = document_attachments.entity_id) AND (c.commercial_id = auth.uid()))))));

ALTER POLICY "warehouse_manage_operational_documents" ON "public"."document_attachments"
    USING (((SELECT public.has_rbac_permission('purchases.receive')) AND entity_type = 'delivery'::public.attachment_entity_type));

ALTER POLICY "admin_full_access_escalation_config" ON "public"."escalation_configurations"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_escalation_history" ON "public"."escalation_history"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "exchange_rates_admin_manage" ON "public"."exchange_rates"
    USING (public.has_rbac_permission('fx.rates.manage'))
    WITH CHECK (public.has_rbac_permission('fx.rates.manage'));

ALTER POLICY "expense_approval_admin_all" ON "public"."expense_approval_history"
    USING (public.has_rbac_permission('finance.expenses.approve'))
    WITH CHECK (public.has_rbac_permission('finance.expenses.approve'));

ALTER POLICY "expense_approval_comptable_insert" ON "public"."expense_approval_history"
    WITH CHECK (public.has_rbac_permission('finance.expenses.pay'));

ALTER POLICY "expense_approval_comptable_select" ON "public"."expense_approval_history"
    USING (public.has_rbac_permission('finance.expenses.pay'));

ALTER POLICY "expense_approval_comptable_update" ON "public"."expense_approval_history"
    USING (public.has_rbac_permission('finance.expenses.pay'))
    WITH CHECK (public.has_rbac_permission('finance.expenses.pay'));

ALTER POLICY "accountant_read_approved_expenses" ON "public"."expenses"
    USING ((( SELECT public.has_rbac_permission('finance.expenses.pay') AS is_comptable) AND (status = ANY (ARRAY['pending_payment'::text, 'paid'::text]))));

ALTER POLICY "admin_full_access_expenses" ON "public"."expenses"
    USING (public.has_rbac_permission('finance.expenses.approve'))
    WITH CHECK (public.has_rbac_permission('finance.expenses.approve'));

ALTER POLICY "admin_view_failed_logins" ON "public"."failed_login_attempts"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_all_feature_usage" ON "public"."feature_usage_stats"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_all_timeline" ON "public"."forensic_event_timeline"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_all_exports" ON "public"."forensic_export_history"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_export_templates" ON "public"."forensic_export_templates"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_reports" ON "public"."forensic_investigation_reports"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_inventory" ON "public"."inventory_stock"
    USING (public.has_rbac_permission('stock.manage'))
    WITH CHECK (public.has_rbac_permission('stock.manage'));

ALTER POLICY "commercial_view_inventory" ON "public"."inventory_stock"
    USING (public.has_rbac_permission('stock.read'));

ALTER POLICY "depot_manage_inventory" ON "public"."inventory_stock"
    USING (public.has_rbac_permission('stock.manage'))
    WITH CHECK (public.has_rbac_permission('stock.manage'));

ALTER POLICY "admin_full_access_evidence" ON "public"."investigation_evidence"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_messages" ON "public"."investigation_messages"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_tasks" ON "public"."investigation_tasks"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_team_members" ON "public"."investigation_team_members"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_timeline" ON "public"."investigation_timeline"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "invoice_delivery_fee_credit_read" ON "public"."invoice_delivery_fee_credits"
    USING ((public.has_rbac_permission('sales.backoffice') OR public.has_rbac_permission('invoices.accounting.read')));

ALTER POLICY "invoice_drafts_read" ON "public"."invoice_drafts"
    USING ((public.has_rbac_permission('sales.backoffice') OR public.has_rbac_permission('invoices.accounting.read') OR (public.has_rbac_permission('customers.assigned') AND (created_by = auth.uid()) AND (EXISTS ( SELECT 1
   FROM customers c
  WHERE ((c.id = invoice_drafts.customer_id) AND (c.commercial_id = auth.uid())))))));

ALTER POLICY "read_invoice_item_credits" ON "public"."invoice_item_credits"
    USING ((public.has_rbac_permission('sales.backoffice') OR public.has_rbac_permission('invoices.accounting.read')));

ALTER POLICY "admin_full_access_invoices" ON "public"."invoices"
    USING (public.has_rbac_permission('sales.backoffice'))
    WITH CHECK (public.has_rbac_permission('sales.backoffice'));

ALTER POLICY "client_view_own_invoices" ON "public"."invoices"
    USING ((public.has_rbac_permission('customer.portal') AND (customer_id IN ( SELECT customers.id
   FROM customers
  WHERE (customers.user_id = auth.uid())))));

ALTER POLICY "commercial_view_customer_invoices" ON "public"."invoices"
    USING ((public.has_rbac_permission('customers.assigned') AND (customer_id IN ( SELECT customers.id
   FROM customers
  WHERE (customers.commercial_id = auth.uid())))));

ALTER POLICY "comptable_read_all_invoices" ON "public"."invoices"
    USING (public.has_rbac_permission('invoices.accounting.read'));

ALTER POLICY "admin_view_ip_geolocation" ON "public"."ip_geolocation_cache"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_read_migration_repair_audit" ON "public"."migration_repair_audit"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_notifications" ON "public"."notification_queue"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_templates" ON "public"."notification_templates"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_order_items" ON "public"."order_items"
    USING (public.has_rbac_permission('sales.backoffice'))
    WITH CHECK (public.has_rbac_permission('sales.backoffice'));

ALTER POLICY "client_view_own_order_items" ON "public"."order_items"
    USING ((public.has_rbac_permission('customer.portal') AND (order_id IN ( SELECT so.id
   FROM (sales_orders so
     JOIN customers c ON ((so.customer_id = c.id)))
  WHERE (c.user_id = auth.uid())))));

ALTER POLICY "comptable_read_all_order_items" ON "public"."order_items"
    USING (public.has_rbac_permission('invoices.accounting.read'));

ALTER POLICY "admin_full_access_payments" ON "public"."payments"
    USING (public.has_rbac_permission('sales.backoffice'))
    WITH CHECK (public.has_rbac_permission('sales.backoffice'));

DROP POLICY "commercial_manage_customer_payments" ON "public"."payments";

ALTER POLICY "comptable_read_all_payments" ON "public"."payments"
    USING (public.has_rbac_permission('invoices.accounting.read'));

ALTER POLICY "admin_manage_categories" ON "public"."product_categories"
    USING (public.has_rbac_permission('catalog.manage'))
    WITH CHECK (public.has_rbac_permission('catalog.manage'));

ALTER POLICY "accountant_read_active_invoice_products" ON "public"."products"
    USING ((( SELECT public.has_rbac_permission('customers.accounting') AS is_comptable) AND is_active));

ALTER POLICY "admin_full_access_products" ON "public"."products"
    USING (public.has_rbac_permission('catalog.manage'))
    WITH CHECK (public.has_rbac_permission('catalog.manage'));

ALTER POLICY "b2b_customer_view_active_products" ON "public"."products"
    USING ((public.has_rbac_permission('customer.portal') AND (is_active = true)));

ALTER POLICY "commercial_view_products" ON "public"."products"
    USING (public.has_rbac_permission('catalog.read'));

ALTER POLICY "warehouse_staff_read_active_products" ON "public"."products"
    USING ((( SELECT public.has_rbac_permission('purchases.receive') AS is_warehouse_staff) AND is_active));

ALTER POLICY "purchase_items_admin_acheteur_manage" ON "public"."purchase_items"
    USING ((public.has_rbac_permission('purchases.manage') OR public.has_rbac_permission('purchases.manage')))
    WITH CHECK ((public.has_rbac_permission('purchases.manage') OR public.has_rbac_permission('purchases.manage')));

ALTER POLICY "purchase_receipts_read" ON "public"."purchase_receipts"
    USING ((public.has_rbac_permission('purchases.cost.read') OR public.has_rbac_permission('purchases.receive')));

ALTER POLICY "purchases_admin_acheteur_manage" ON "public"."purchases"
    USING ((public.has_rbac_permission('purchases.manage') OR public.has_rbac_permission('purchases.manage')))
    WITH CHECK ((public.has_rbac_permission('purchases.manage') OR public.has_rbac_permission('purchases.manage')));

ALTER POLICY "read_return_units_audit" ON "public"."return_units_audit"
    USING ((public.has_rbac_permission('returns.review') OR public.has_rbac_permission('returns.review') OR public.has_rbac_permission('returns.review')));

ALTER POLICY "roles_admin_read" ON "public"."roles"
    USING (( SELECT public.has_rbac_permission('users.manage_roles') AS is_admin));

ALTER POLICY "admin_full_access_rule_actions" ON "public"."rule_actions"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_rule_conditions" ON "public"."rule_conditions"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_execution_history" ON "public"."rule_execution_history"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_orders" ON "public"."sales_orders"
    USING (public.has_rbac_permission('sales.backoffice'))
    WITH CHECK (public.has_rbac_permission('sales.backoffice'));

ALTER POLICY "client_insert_own_orders" ON "public"."sales_orders"
    WITH CHECK ((public.has_rbac_permission('customer.portal') AND (customer_id IN ( SELECT customers.id
   FROM customers
  WHERE (customers.user_id = auth.uid())))));

ALTER POLICY "client_view_own_orders" ON "public"."sales_orders"
    USING ((public.has_rbac_permission('customer.portal') AND (customer_id IN ( SELECT customers.id
   FROM customers
  WHERE (customers.user_id = auth.uid())))));

ALTER POLICY "commercial_insert_orders" ON "public"."sales_orders"
    WITH CHECK ((public.has_rbac_permission('orders.assigned') AND (customer_id IN ( SELECT customers.id
   FROM customers
  WHERE (customers.commercial_id = auth.uid())))));

ALTER POLICY "comptable_read_all_orders" ON "public"."sales_orders"
    USING (public.has_rbac_permission('invoices.accounting.read'));

ALTER POLICY "admin_view_all_screen_views" ON "public"."screen_views"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_anomalies" ON "public"."security_anomalies"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_all_anomalies" ON "public"."security_anomalies"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_security_thresholds" ON "public"."security_thresholds"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "acheteur_read_stock_movements" ON "public"."stock_movements"
    USING (public.has_rbac_permission('purchases.manage'));

ALTER POLICY "acheteur_stock_entries" ON "public"."stock_movements"
    WITH CHECK ((public.has_rbac_permission('purchases.manage') AND (movement_type = ANY (ARRAY['in'::stock_movement_type, 'return'::stock_movement_type]))));

ALTER POLICY "admin_full_access_movements" ON "public"."stock_movements"
    USING (public.has_rbac_permission('stock.manage'))
    WITH CHECK (public.has_rbac_permission('stock.manage'));

ALTER POLICY "depot_manage_movements" ON "public"."stock_movements"
    USING (public.has_rbac_permission('stock.manage'))
    WITH CHECK (public.has_rbac_permission('stock.manage'));

ALTER POLICY "read_supplier_bill_payments" ON "public"."supplier_bill_payments"
    USING (public.has_rbac_permission('purchases.settle'));

ALTER POLICY "read_supplier_bills" ON "public"."supplier_bills"
    USING (public.has_rbac_permission('purchases.cost.read'));

ALTER POLICY "suppliers_admin_acheteur_manage" ON "public"."suppliers"
    USING ((public.has_rbac_permission('purchases.manage') OR public.has_rbac_permission('purchases.manage')))
    WITH CHECK ((public.has_rbac_permission('purchases.manage') OR public.has_rbac_permission('purchases.manage')));

ALTER POLICY "suppliers_procurement_read" ON "public"."suppliers"
    USING (public.has_rbac_permission('purchases.cost.read'));

ALTER POLICY "support_tickets_admin_manage" ON "public"."support_tickets"
    USING (public.has_rbac_permission('documents.admin'))
    WITH CHECK (public.has_rbac_permission('documents.admin'));

ALTER POLICY "support_tickets_sales_rep_view_assigned_customer" ON "public"."support_tickets"
    USING ((public.has_rbac_permission('customers.assigned') AND (customer_id IN ( SELECT customers.id
   FROM customers
  WHERE (customers.commercial_id = auth.uid())))));

ALTER POLICY "admin_manage_system_config" ON "public"."system_configuration"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_full_access_blocking_records" ON "public"."user_blocking_records"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_all_permissions" ON "public"."user_permissions"
    USING (public.has_rbac_permission('users.manage_roles'))
    WITH CHECK (public.has_rbac_permission('users.manage_roles'));

ALTER POLICY "admin_manage_all_profiles" ON "public"."user_profiles"
    USING (public.has_rbac_permission('users.manage_roles'))
    WITH CHECK (public.has_rbac_permission('users.manage_roles'));

ALTER POLICY "users_view_own_profile" ON "public"."user_profiles"
    USING (((id = auth.uid()) OR public.has_rbac_permission('users.manage_roles')));

ALTER POLICY "admin_manage_risk_scores" ON "public"."user_risk_scores"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_view_all_risk_scores" ON "public"."user_risk_scores"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "user_roles_owner_or_admin_read" ON "public"."user_roles"
    USING (((user_id = ( SELECT auth.uid() AS uid)) OR ( SELECT public.has_rbac_permission('users.manage_roles') AS is_admin)));

ALTER POLICY "admin_view_all_sessions" ON "public"."user_sessions"
    USING (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_manage_warehouses" ON "public"."warehouse_locations"
    USING (public.has_rbac_permission('warehouses.manage'))
    WITH CHECK (public.has_rbac_permission('warehouses.manage'));

ALTER POLICY "admin_manage_workflow_states" ON "public"."workflow_states"
    USING (public.has_rbac_permission('security.admin'))
    WITH CHECK (public.has_rbac_permission('security.admin'));

ALTER POLICY "admin_access_all_documents" ON "storage"."objects"
    USING (((bucket_id = 'erp-documents'::text) AND public.has_rbac_permission('documents.admin')))
    WITH CHECK (((bucket_id = 'erp-documents'::text) AND public.has_rbac_permission('documents.admin')));

ALTER POLICY "b2b_download_own_document" ON "storage"."objects"
    USING (((bucket_id = 'erp-documents'::text) AND ( SELECT public.has_rbac_permission('customer.portal') AS is_b2b_customer) AND (EXISTS ( SELECT 1
   FROM document_attachments a
  WHERE ((a.file_path = objects.name) AND (a.entity_type = ANY (ARRAY['invoice'::attachment_entity_type, 'delivery'::attachment_entity_type])))))));

ALTER POLICY "procurement_read_purchase_document_files" ON "storage"."objects"
    USING (((bucket_id = 'erp-documents'::text) AND ( SELECT public.has_rbac_permission('purchases.cost.read') AS can_read_procurement) AND (EXISTS ( SELECT 1
   FROM document_attachments
  WHERE ((document_attachments.entity_type = 'purchase_order'::attachment_entity_type) AND (document_attachments.file_path = objects.name))))));

ALTER POLICY "product_images_delete_unused" ON "storage"."objects"
    USING (((bucket_id = 'product-images'::text) AND ( SELECT public.has_rbac_permission('catalog.manage') AS is_admin) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text) AND (NOT (EXISTS ( SELECT 1
   FROM products product
  WHERE (product.image_url = ('product-images/'::text || objects.name)))))));

ALTER POLICY "product_images_read" ON "storage"."objects"
    USING (((bucket_id = 'product-images'::text) AND (( SELECT public.has_rbac_permission('catalog.manage') AS is_admin) OR (EXISTS ( SELECT 1
   FROM products product
  WHERE (product.image_url = ('product-images/'::text || objects.name)))))));

ALTER POLICY "product_images_upload" ON "storage"."objects"
    WITH CHECK (((bucket_id = 'product-images'::text) AND ( SELECT public.has_rbac_permission('catalog.manage') AS is_admin) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text)));

-- Fail if a protected policy was missed. This also catches drift on a target.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname IN ('public','storage')
          AND concat(qual, with_check) ~* '(current_user_role|is_admin|is_system_admin|is_comptable|is_sales_rep|is_warehouse_staff|is_acheteur|is_b2b_customer|is_delivery_agent|can_read_finance|can_read_procurement|has_module_permission)[[:space:]]*[(]'
    ) THEN
        RAISE EXCEPTION 'Unmigrated role predicate in an application RLS policy';
    END IF;
END;
$$;

COMMIT;
