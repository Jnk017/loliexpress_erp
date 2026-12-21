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
 PERFORM public.submit_daily_control_opening(cdf_session,'cash',site,jsonb_build_object(register_cdf,'[{"denomination":500,"quantity":1}]'::jsonb));
 PERFORM public.submit_daily_control_opening(usd_session,'cash',site,jsonb_build_object(register_usd,'[]'::jsonb));
 PERFORM public.submit_daily_control_opening(cdf_session,'cash',site,jsonb_build_object(register_cdf,'[{"denomination":500,"quantity":1}]'::jsonb));
 IF (SELECT count(*) FROM public.daily_control_cash_lines WHERE session_id=cdf_session)<>1
   OR (SELECT count(*) FROM public.list_site_cash_register_sessions(site))<>2
   OR (SELECT count(*) FROM public.list_cash_variance_responsibles(site))<>1
 THEN RAISE EXCEPTION 'Comptage individuel ou périmètre incorrect'; END IF;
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
 IF public.can_submit_site_forex() THEN
   RAISE EXCEPTION 'Le change est disponible avec une caisse USD en attente';
 END IF;
 rejected:=false;
 BEGIN
   INSERT INTO public.forex_cash_requests(requested_by,buy_usd,rate,usd_amount,cdf_amount,received_notes,given_notes)
   VALUES(cashier,true,2250,1,2250,'[]','[]');
 EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Demande de change acceptée avec USD en attente'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant,'role','authenticated')::text,true);
 PERFORM public.review_cash_register_opening(usd_session,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier,'role','authenticated')::text,true);
 IF NOT public.can_submit_site_forex() THEN RAISE EXCEPTION 'Les deux caisses approuvées ne permettent pas le change'; END IF;
 INSERT INTO public.forex_cash_requests(requested_by,buy_usd,rate,usd_amount,cdf_amount,received_notes,given_notes)
 VALUES(cashier,true,2250,1,2250,'[{"denomination":1,"quantity":1}]','[{"denomination":50,"quantity":45}]');
END
$$;
SELECT 'Change : rejet 55000 avec USD en attente puis soumission avec les deux caisses approuvées' AS scenario;
ROLLBACK;
