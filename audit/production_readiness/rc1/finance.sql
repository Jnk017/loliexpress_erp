-- Gate only. Fixtures are rolled back; generated document sequences may advance.
DO $qa$
DECLARE
  admin uuid; accountant uuid; supplier uuid:=gen_random_uuid(); product uuid:=gen_random_uuid();
  purchase uuid:=gen_random_uuid(); cash uuid:=gen_random_uuid(); customer uuid:=gen_random_uuid();
  rebate uuid:=gen_random_uuid(); salary uuid:=gen_random_uuid(); employee uuid; salary_category uuid; sale public.sales_orders;
  month_start date:=date_trunc('month',current_date)::date;
  label text:='QA RC1 '||substr(gen_random_uuid()::text,1,10);
  rebate_proof text; salary_proof text; rebate_before numeric; rebate_after numeric;
BEGIN
  SELECT id INTO STRICT admin FROM public.user_profiles
    WHERE role='admin' AND is_active AND NOT must_change_password LIMIT 1;
  SELECT id INTO STRICT accountant FROM public.user_profiles
    WHERE role='comptable' AND is_active AND NOT must_change_password LIMIT 1;
  PERFORM set_config('request.jwt.claim.sub',admin::text,true);
  INSERT INTO public.suppliers(id,company_name,is_active) VALUES (supplier,label,true);
  INSERT INTO public.products(id,sku,name,unit_price,currency,is_active,supplier_id)
  VALUES(product,product::text,label,375,'CDF',true,supplier);
  INSERT INTO public.customers(id,company_name,contact_person,email,phone,is_active)
  VALUES(customer,label,label,customer||'@example.invalid','000',true);
  INSERT INTO public.purchases(id,purchase_number,supplier_id,total_amount,currency,exchange_rate,status,created_by)
  VALUES(purchase,label,supplier,10000,'CDF',1,'received',admin);
  INSERT INTO public.cash_registers(id,name,currency,opening_balance,current_balance,is_active)
  VALUES(cash,label,'CDF',0,0,true);
  rebate_proof:=admin||'/'||rebate||'.pdf';
  salary_proof:=accountant||'/'||salary||'.pdf';
  INSERT INTO storage.objects(bucket_id,name)
  VALUES ('supplier-rebate-proofs',rebate_proof),('personnel-payment-proofs',salary_proof);
  SET LOCAL ROLE authenticated;
  sale:=public.create_order_with_items(customer,jsonb_build_array(jsonb_build_object('product_id',product,'quantity',1)));
  PERFORM public.activate_supplier_rebate(supplier,month_start);
  PERFORM public.register_supplier_bill_with_tax_details(purchase,label,current_date,13000,current_date,10000,2000);
  rebate_before:=(public.get_admin_total_report(now()-interval '1 day',now())
     #>> '{finance,supplier_rebates_received_cdf}')::numeric;
  PERFORM public.receive_supplier_rebate(rebate,supplier,month_start,'CDF',500,rebate_proof,'cash',cash);
  PERFORM public.receive_supplier_rebate(rebate,supplier,month_start,'CDF',500,rebate_proof,'cash',cash);
  rebate_after:=(public.get_admin_total_report(now()-interval '1 day',now())
     #>> '{finance,supplier_rebates_received_cdf}')::numeric;
  employee:=public.create_personnel_employee(label,label);
  SELECT id INTO STRICT salary_category FROM public.personnel_payment_categories c WHERE c.label='Salaire';
  PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
  PERFORM public.submit_personnel_payment(salary,employee,salary_category,100,'CDF',salary_proof);
  PERFORM set_config('request.jwt.claim.sub',admin::text,true);
  UPDATE public.expenses SET status='pending_payment',approved_by=admin,approved_at=now() WHERE id=salary;
  IF NOT FOUND THEN RAISE EXCEPTION 'Approval unavailable'; END IF;
  PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
  PERFORM public.pay_expense_from_account(salary,'cash',cash);
  IF NOT EXISTS (SELECT 1 FROM public.personnel_payment_history(employee)
    WHERE expense_id=salary AND amount=100 AND category='Salaire' AND status='paid' AND paid_at IS NOT NULL)
  THEN RAISE EXCEPTION 'Salary missing from timeline'; END IF;
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.supplier_rebate_monthly_due(month_start) d
      WHERE d.supplier_id=supplier AND d.net_basis=10000 AND d.expected=500)
     OR (SELECT count(*) FROM public.operational_treasury_postings WHERE source_type='supplier_rebate' AND source_id=rebate)<>1
     OR (SELECT current_balance FROM public.cash_registers WHERE id=cash) IS DISTINCT FROM 400
     OR rebate_after-rebate_before IS DISTINCT FROM 500
     OR (SELECT unit_price FROM public.products WHERE id=product) IS DISTINCT FROM 375
     OR (SELECT unit_price FROM public.order_items WHERE order_id=sale.id) IS DISTINCT FROM 375
  THEN RAISE EXCEPTION 'Rebate, cash or historical price mismatch'; END IF;
  RAISE SQLSTATE 'P9999';
EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
END;
$qa$;
