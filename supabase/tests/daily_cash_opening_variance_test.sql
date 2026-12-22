BEGIN;
CREATE TEMP TABLE expected_opening(result text);
DO $$
DECLARE
 reopened uuid:=gen_random_uuid(); aid uuid; acct uuid; keeper uuid:=gen_random_uuid(); ca uuid:=gen_random_uuid();
 sa uuid; cdf uuid; usd uuid; st uuid:=gen_random_uuid(); cs uuid:=gen_random_uuid(); rejected uuid:=gen_random_uuid(); usd_session uuid:=gen_random_uuid();
BEGIN
 SELECT user_id INTO STRICT aid FROM public.user_roles WHERE role_code='admin' LIMIT 1;
 SELECT user_id INTO STRICT acct FROM public.user_roles WHERE role_code='comptable' LIMIT 1;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',aid,'role','authenticated')::text,true);
 INSERT INTO public.warehouse_locations(name,is_active,stock_purpose)
 VALUES('UAT ouverture '||left(cs::text,8),true,'resale') RETURNING id INTO sa;
 INSERT INTO auth.users(id,email,email_confirmed_at)
 SELECT x,x::text||'@opening-proof.test',now() FROM unnest(ARRAY[keeper,ca]) x;
 PERFORM public.admin_update_user_access(keeper,'Magasinier preuve',NULL,NULL,'warehouse_staff',ARRAY['warehouse_staff'],ARRAY[sa]);
 PERFORM public.admin_update_user_access(ca,'Caissier preuve',NULL,NULL,NULL,ARRAY['cashier'],ARRAY[sa]);
 BEGIN
   INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
    VALUES('Interdit sans site','CDF',0,0,true,NULL);
   RAISE EXCEPTION 'Caisse sans site autorisée';
 EXCEPTION WHEN not_null_violation THEN NULL; END;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
 VALUES('CDF preuve','CDF',100,100,true,sa) RETURNING id INTO cdf;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
 VALUES('USD preuve','USD',10,10,true,sa) RETURNING id INTO usd;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',ca,'role','authenticated')::text,true);
 BEGIN
  PERFORM public.submit_daily_control_opening(cs,'cash',sa,jsonb_build_object(
       cdf,'[{"denomination":50,"quantity":1}]'::jsonb,usd,'[{"denomination":20,"quantity":1}]'::jsonb));
  RAISE EXCEPTION 'Comptage groupé accepté';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM public.submit_daily_control_opening(rejected,'cash',sa,jsonb_build_object(cdf,
    '[{"denomination":50,"quantity":1}]'::jsonb));
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',acct,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_opening(rejected,false,'Comptage à reprendre');
 IF EXISTS(SELECT FROM public.expenses WHERE requested_by=ca) THEN RAISE EXCEPTION 'Le rejet a comptabilisé une perte'; END IF;
 BEGIN
  PERFORM public.require_daily_control_open('cash',sa,cdf);
  RAISE EXCEPTION 'Ouverture rejetée déverrouille la caisse';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',ca,'role','authenticated')::text,true);
 PERFORM public.submit_daily_control_opening(cs,'cash',sa,jsonb_build_object(cdf,
   '[{"denomination":50,"quantity":1}]'::jsonb));
 PERFORM public.submit_daily_control_opening(usd_session,'cash',sa,jsonb_build_object(usd,
   '[{"denomination":20,"quantity":1}]'::jsonb));
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',acct,'role','authenticated')::text,true);
 PERFORM public.review_cash_register_opening(cs,true,NULL,'erreur_saisie',ca);
 PERFORM public.review_cash_register_opening(usd_session,true,NULL,'erreur_saisie',ca);
 IF NOT EXISTS(SELECT FROM public.expenses WHERE requested_by=ca AND amount=50 AND status='executed' AND currency='CDF')
  OR (SELECT current_balance FROM public.cash_registers WHERE id=cdf)<>50
  OR (SELECT current_balance FROM public.cash_registers WHERE id=usd)<>20
  OR NOT EXISTS(SELECT FROM public.operation_journal WHERE reference_document=usd_session::text AND operation_type='ajustement_caisse')
 THEN RAISE EXCEPTION 'Écarts d’ouverture non rapprochés'; END IF;

 -- Simulate an opened session before midnight without relying on the real wall clock.
 UPDATE public.daily_control_sessions SET session_date=public.daily_control_day()-1,
    opened_at=now()-interval '1 day' WHERE id=cs;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',ca,'role','authenticated')::text,true);
 BEGIN
   PERFORM public.submit_daily_control_opening(gen_random_uuid(),'cash',sa,jsonb_build_object(cdf,
     '[{"denomination":50,"quantity":1}]'::jsonb));
   RAISE EXCEPTION 'Une session non clôturée autorise J+1';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM public.submit_cash_register_closing(cs,jsonb_build_object(cdf,
    '[{"denomination":50,"quantity":1}]'::jsonb));
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',acct,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_closing(cs,true);
 IF NOT EXISTS(SELECT FROM public.daily_control_sessions WHERE id=cs AND status='closed'
      AND session_date=public.daily_control_day()-1)
 THEN RAISE EXCEPTION 'La date J a changé à la clôture'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',ca,'role','authenticated')::text,true);
 PERFORM public.submit_cash_register_opening(reopened,sa,jsonb_build_object(cdf,
    '[{"denomination":50,"quantity":1}]'::jsonb),NULL,NULL,NULL);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',acct,'role','authenticated')::text,true);
 PERFORM public.review_cash_register_opening(reopened,true);
 IF NOT EXISTS (SELECT FROM public.daily_control_sessions WHERE id=reopened
      AND status='open' AND session_date=public.daily_control_day())
 THEN RAISE EXCEPTION 'Nouvelle session J+1 non ouverte après clôture'; END IF;
 INSERT INTO expected_opening VALUES ('Déficit et surplus par caisse, motif Comptable, rejet et verrou avant approbation'),
 ('J+1 bloqué tant que J reste ouvert, puis autorisé après clôture'),
 ('Création d’une caisse sans site refusée');
END $$;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path TO public,extensions;
SELECT plan(3);
SELECT ok(result<>'',result) FROM expected_opening;
SELECT * FROM finish();

ROLLBACK;
