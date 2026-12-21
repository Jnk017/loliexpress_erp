BEGIN;
DO $test$
DECLARE
  reviewer uuid;
  accountant uuid;
  cashier uuid;
  site uuid;
  expense uuid;
  drawer uuid;
  category uuid;
  session uuid:=gen_random_uuid();
BEGIN
  SELECT user_id INTO STRICT reviewer FROM public.user_roles WHERE role_code='admin' LIMIT 1;
  SELECT user_id INTO STRICT accountant FROM public.user_roles WHERE role_code='comptable' LIMIT 1;
  SELECT r.user_id,p.warehouse_id INTO STRICT cashier,site FROM public.user_roles r
  JOIN public.user_profiles p ON p.id=r.user_id
  JOIN public.warehouse_locations w ON w.id=p.warehouse_id AND w.is_active
  WHERE r.role_code='cashier' AND p.is_active LIMIT 1;
  SELECT id INTO STRICT category FROM public.expense_categories LIMIT 1;
  PERFORM set_config('request.jwt.claim.sub',cashier::text,true);
  INSERT INTO public.cash_registers(name,currency,warehouse_id,opening_balance,current_balance)
  VALUES('APK 8e '||session,'CDF',site,1000,1000) RETURNING id INTO drawer;
  expense:=public.submit_expense_request(category,'Test décaissement 8e',500,'CDF','UAT','normal');
  PERFORM public.submit_cash_register_opening(session,site,
    jsonb_build_object(drawer,'[{"denomination":1000,"quantity":1}]'::jsonb),NULL,NULL,NULL);

  PERFORM set_config('request.jwt.claim.sub',reviewer::text,true);
  PERFORM public.review_expense_request(expense,true,NULL);
  BEGIN
    PERFORM public.pay_expense_from_account(expense,'cash',drawer,'CDF',NULL,500);
    RAISE EXCEPTION 'Admin a pu décaisser';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
  PERFORM public.review_cash_register_opening(session,true);
  PERFORM public.authorize_personnel_cash_payment(expense);
  IF (SELECT current_balance FROM public.cash_registers WHERE id=drawer)<>1000 THEN
    RAISE EXCEPTION 'La transmission a débité la caisse';
  END IF;

  PERFORM set_config('request.jwt.claim.sub',cashier::text,true);
  BEGIN
    PERFORM public.pay_expense_from_account(expense,'cash',drawer,'CDF',NULL,500);
    RAISE EXCEPTION 'Caissier a pu décaisser sans billetage';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM public.confirm_personnel_cash_payment(expense,drawer,'CDF',NULL,500,
    '[{"denomination":500,"quantity":1}]');
  PERFORM public.confirm_personnel_cash_payment(expense,drawer,'CDF',NULL,500,
    '[{"denomination":500,"quantity":1}]');
  IF (SELECT current_balance FROM public.cash_registers WHERE id=drawer)<>500
     OR (SELECT count(*) FROM public.operational_treasury_postings
         WHERE source_type='expense' AND source_id=expense)<>1 THEN
    RAISE EXCEPTION 'Le décaissement doit produire exactement un débit';
  END IF;
END
$test$;
SELECT '1/1 · Admin bloqué, Comptable transmet, Caissier confirme et rejeu idempotent' AS scenario;
ROLLBACK;
