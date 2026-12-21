BEGIN;
DO $$
DECLARE
 site uuid:=gen_random_uuid(); register_cdf uuid:=gen_random_uuid(); register_usd uuid:=gen_random_uuid();
 cdf_session uuid:=gen_random_uuid(); usd_session uuid:=gen_random_uuid();
 cashier uuid:=gen_random_uuid(); accountant uuid; rejected boolean; request record;
BEGIN
 SELECT user_id INTO STRICT accountant FROM public.user_roles WHERE role_code='comptable' LIMIT 1;
 INSERT INTO public.warehouse_locations(id,name,is_active) VALUES(site,'APK 8b test '||site,true);
 INSERT INTO auth.users(id,email) VALUES(cashier,cashier||'@example.test');
 UPDATE public.user_profiles SET warehouse_id=site,is_active=true,must_change_password=false WHERE id=cashier;
 INSERT INTO public.user_roles(user_id,role_code) VALUES(cashier,'cashier') ON CONFLICT DO NOTHING;
 INSERT INTO public.user_warehouses(user_id,warehouse_id) VALUES(cashier,site) ON CONFLICT DO NOTHING;
 INSERT INTO public.cash_registers(id,name,currency,warehouse_id,opening_balance,current_balance)
 VALUES(register_cdf,'Test CDF','CDF',site,1000,1000),(register_usd,'Test USD','USD',site,0,0);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier,'role','authenticated')::text,true);
 rejected:=false;
 BEGIN
   PERFORM public.submit_daily_control_opening(cdf_session,'cash',site,jsonb_build_object(register_cdf,'[]'::jsonb));
 EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Ouverture à zéro acceptée malgré un théorique positif'; END IF;
 PERFORM public.submit_daily_control_opening(cdf_session,'cash',site,jsonb_build_object(register_cdf,'[{"denomination":500,"quantity":1}]'::jsonb));
 PERFORM public.submit_daily_control_opening(usd_session,'cash',site,jsonb_build_object(register_usd,'[]'::jsonb));
 PERFORM public.submit_daily_control_opening(cdf_session,'cash',site,jsonb_build_object(register_cdf,'[{"denomination":500,"quantity":1}]'::jsonb));
 IF (SELECT count(*) FROM public.daily_control_cash_lines WHERE session_id=cdf_session)<>1
   OR (SELECT count(*) FROM public.list_site_cash_register_sessions(site))<>2
   OR (SELECT count(*) FROM public.list_cash_variance_responsibles(site))<>1
 THEN RAISE EXCEPTION 'Comptage individuel ou périmètre incorrect'; END IF;
 rejected:=false;
 BEGIN
   INSERT INTO public.sales_orders(id,order_number,sales_rep_id,warehouse_id,subtotal,total_amount,currency)
   VALUES(gen_random_uuid(),'TEST-8D-'||cdf_session,cashier,site,100,100,'CDF');
 EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Vente Caissier acceptée avant approbation CDF'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant,'role','authenticated')::text,true);
 rejected:=false;
 BEGIN
   PERFORM public.review_daily_control_opening(cdf_session,true);
 EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Écart d’ouverture approuvé sans responsable'; END IF;
 PERFORM public.review_cash_register_opening(cdf_session,true,NULL,'erreur_saisie',cashier,'Comptage contrôlé');
 PERFORM public.require_daily_control_open('cash',site,register_cdf);
 rejected:=false;
 BEGIN
   PERFORM public.require_daily_control_open('cash',site,register_usd);
 EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'La caisse USD en attente est utilisable'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier,'role','authenticated')::text,true);
 INSERT INTO public.sales_orders(id,order_number,sales_rep_id,warehouse_id,subtotal,total_amount,currency)
 VALUES(gen_random_uuid(),'TEST-8D-'||cdf_session,cashier,site,100,100,'CDF');
 rejected:=false;
 BEGIN
   PERFORM public.submit_cash_register_closing(cdf_session,
     jsonb_build_object(register_cdf,'[{"denomination":100,"quantity":1}]'::jsonb),'autre');
 EXCEPTION WHEN invalid_parameter_value THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Écart de clôture accepté sans responsable'; END IF;
 PERFORM public.submit_cash_register_closing(cdf_session,
   jsonb_build_object(register_cdf,'[{"denomination":100,"quantity":1}]'::jsonb),'autre',cashier,'Écart revérifié au comptage');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_closing(cdf_session,true);
 SELECT * INTO request FROM public.daily_control_sessions WHERE id=cdf_session;
 IF request.status<>'closed' OR request.opening_responsible_id<>cashier OR request.variance_responsible_id<>cashier
 THEN RAISE EXCEPTION 'Écarts ou responsables de la caisse non rapprochés'; END IF;
END
$$;
SELECT '1/1 · Deux caisses indépendantes, approbation, écarts et clôture' AS scenario;
ROLLBACK;
