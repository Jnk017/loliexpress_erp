BEGIN;
DO $check$
DECLARE
 admin_id uuid := (SELECT user_id FROM public.user_roles WHERE role_code='admin' LIMIT 1);
 manager_id uuid := gen_random_uuid();
 cashier_id uuid := gen_random_uuid();
 site uuid := gen_random_uuid();
 other_site uuid := gen_random_uuid();
 usd uuid := gen_random_uuid();
 cdf uuid := gen_random_uuid();
 other_usd uuid := gen_random_uuid();
 other_cdf uuid := gen_random_uuid();
 buy_id uuid;
 sell_id uuid;
 rejected uuid;
 usd_notes jsonb := '[{"denomination":100,"quantity":1}]';
 buy_notes jsonb := '[{"denomination":20000,"quantity":11},{"denomination":5000,"quantity":1}]';
 sell_notes jsonb := '[{"denomination":20000,"quantity":11},{"denomination":10000,"quantity":1}]';
 before_spread numeric;
 after_spread numeric;
BEGIN
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 INSERT INTO public.warehouse_locations(id,name,is_active) VALUES
  (site,'QA Change '||site,true),(other_site,'QA Change '||other_site,true);
 INSERT INTO auth.users(id,email,email_confirmed_at) VALUES
  (manager_id,'qa-change-'||manager_id||'@example.test',now()),
  (cashier_id,'qa-change-'||cashier_id||'@example.test',now());
 PERFORM public.admin_update_user_access(manager_id,'QA Manager',NULL,NULL,NULL,ARRAY['manager'],ARRAY[]::uuid[]);
 PERFORM public.admin_update_user_access(cashier_id,'QA Caissier',NULL,NULL,NULL,ARRAY['cashier'],ARRAY[site]);
 INSERT INTO public.cash_registers(id,name,currency,opening_balance,current_balance,is_active,warehouse_id)
 VALUES (usd,'QA USD','USD',0,0,true,site),
        (cdf,'QA CDF','CDF',1000000,1000000,true,site),
        (other_usd,'QA USD hors site','USD',0,0,true,other_site),
        (other_cdf,'QA CDF hors site','CDF',1000000,1000000,true,other_site);
 INSERT INTO public.exchange_rates(currency_pair,rate,buyer_rate,seller_rate,effective_at)
 VALUES('USD/CDF',2275,2250,2300,now())
 ON CONFLICT(currency_pair) DO UPDATE SET rate=excluded.rate,buyer_rate=excluded.buyer_rate,
   seller_rate=excluded.seller_rate,effective_at=excluded.effective_at;

 EXECUTE 'SET LOCAL ROLE authenticated';
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_id,'role','authenticated')::text,true);
 buy_id := public.submit_forex_cash_request(true,usd_notes,buy_notes);
 sell_id := public.submit_forex_cash_request(false,sell_notes,usd_notes);
 rejected := public.submit_forex_cash_request(false,sell_notes,usd_notes);
 BEGIN
   PERFORM public.approve_forex_cash_request(buy_id,usd,cdf);
   RAISE EXCEPTION 'Cashier approved a request';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
   PERFORM public.reject_forex_cash_request(rejected,'Motif');
   RAISE EXCEPTION 'Cashier rejected a request';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;

 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_id,'role','authenticated')::text,true);
 before_spread := (public.get_accounting_dashboard(now()-interval '1 day',now()+interval '1 day','CDF',false)
                  ->>'counterForexSpreadCdf')::numeric;
 IF (SELECT count(*) FROM public.forex_cash_requests WHERE id IN (buy_id,sell_id,rejected)
      AND warehouse_id=site AND executed_at IS NULL AND rejected_at IS NULL)<>3 THEN
   RAISE EXCEPTION 'Pending requests not visible to manager';
 END IF;
 BEGIN
   PERFORM public.approve_forex_cash_request(buy_id,other_usd,other_cdf);
   RAISE EXCEPTION 'Wrong request site was accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM public.approve_forex_cash_request(buy_id,usd,cdf);
 PERFORM public.approve_forex_cash_request(buy_id,usd,cdf);
 PERFORM public.approve_forex_cash_request(sell_id,usd,cdf);
 PERFORM public.approve_forex_cash_request(sell_id,usd,cdf);
 PERFORM public.reject_forex_cash_request(rejected,'Billetage à refaire');
 PERFORM public.reject_forex_cash_request(rejected,'Billetage à refaire');
 BEGIN
   PERFORM public.approve_forex_cash_request(rejected,usd,cdf);
   RAISE EXCEPTION 'Rejected request was executed';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 after_spread := (public.get_accounting_dashboard(now()-interval '1 day',now()+interval '1 day','CDF',false)
                 ->>'counterForexSpreadCdf')::numeric;
 EXECUTE 'RESET ROLE';
 IF (SELECT current_balance FROM public.cash_registers WHERE id=usd) IS DISTINCT FROM 0
 OR (SELECT current_balance FROM public.cash_registers WHERE id=cdf) IS DISTINCT FROM 1005000
 OR (SELECT result_cdf FROM public.treasury_fx_results WHERE source_type='forex_usd' AND source_id=sell_id) IS DISTINCT FROM 5000
 OR after_spread-before_spread IS DISTINCT FROM 5000
 OR (SELECT count(*) FROM public.operational_treasury_postings WHERE operation_id IN (buy_id,sell_id))<>4
 OR EXISTS(SELECT FROM public.operational_treasury_postings WHERE operation_id=rejected)
 OR NOT EXISTS(SELECT FROM public.forex_cash_requests WHERE id=rejected AND rejected_by=manager_id
               AND rejection_reason='Billetage à refaire' AND executed_at IS NULL)
 THEN RAISE EXCEPTION 'FX postings, spread, rejection or idempotency did not reconcile'; END IF;

 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 PERFORM public.execute_dashboard_cash_exchange(gen_random_uuid(),true,2250,100,usd_notes,buy_notes,usd,cdf);
 EXECUTE 'RESET ROLE';
END;
$check$;
SELECT 'Caissier → Manager, 4 écritures, gain 5 000 CDF affiché, rejet sans écriture, rejeux et exécution Admin validés' AS result;
ROLLBACK;
