BEGIN;
DO $test$
DECLARE
  admin_id uuid; accountant uuid; manager uuid;
  requester uuid:=gen_random_uuid(); shipper uuid:=gen_random_uuid();
  source_id uuid:=gen_random_uuid(); destination_id uuid:=gen_random_uuid();
  fixture_product uuid:=gen_random_uuid(); request_id uuid:=gen_random_uuid();
  source_session uuid:=gen_random_uuid(); destination_session uuid:=gen_random_uuid();
BEGIN
  SELECT user_id INTO STRICT admin_id FROM public.user_roles WHERE role_code='admin' LIMIT 1;
  SELECT user_id INTO STRICT accountant FROM public.user_roles WHERE role_code='comptable' LIMIT 1;
  SELECT user_id INTO STRICT manager FROM public.user_roles WHERE role_code='manager' LIMIT 1;
  PERFORM set_config('request.jwt.claim.sub',admin_id::text,true);
  INSERT INTO public.warehouse_locations(id,name,is_active,stock_purpose)
  VALUES (source_id,'8f source '||source_id,true,'resale'),
         (destination_id,'8f destination '||destination_id,true,'resale');
  INSERT INTO auth.users(id,email,email_confirmed_at)
  VALUES (requester,requester||'@example.test',now()),(shipper,shipper||'@example.test',now());
  PERFORM public.admin_update_user_access(requester,'Demandeur 8f',NULL,NULL,'warehouse_staff',ARRAY['site_manager','warehouse_staff'],ARRAY[destination_id]);
  PERFORM public.admin_update_user_access(shipper,'Expéditeur 8f',NULL,NULL,'warehouse_staff',ARRAY['warehouse_staff'],ARRAY[source_id]);
  INSERT INTO public.products(id,name,sku,unit_price,cost_price,is_active)
  VALUES(fixture_product,'Produit 8f','8F-'||fixture_product,100,50,true);
  PERFORM set_config('request.jwt.claim.sub',shipper::text,true);
  PERFORM public.submit_daily_control_opening(source_session,'stock',source_id,'{}');
  PERFORM set_config('request.jwt.claim.sub',requester::text,true);
  PERFORM public.submit_daily_control_opening(destination_session,'stock',destination_id,'{}');
  PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
  PERFORM public.review_daily_control_opening(source_session,true);
  PERFORM public.review_daily_control_opening(destination_session,true);
  INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,created_by)
  VALUES(fixture_product,source_id,'in',10,accountant);

  PERFORM set_config('request.jwt.claim.sub',requester::text,true);
  PERFORM public.request_inter_site_stock(request_id,fixture_product,source_id,destination_id,3,'Réassort');
  PERFORM public.request_inter_site_stock(request_id,fixture_product,source_id,destination_id,3,'Réassort');
  IF (SELECT quantity FROM public.inventory_stock WHERE inventory_stock.product_id=fixture_product AND warehouse_id=source_id)<>10 THEN
    RAISE EXCEPTION 'La demande a touché le stock';
  END IF;
  BEGIN
    PERFORM public.decide_inter_site_stock(request_id,true);
    RAISE EXCEPTION 'Auto-approbation autorisée';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM set_config('request.jwt.claim.sub',accountant::text,true);
  PERFORM public.decide_inter_site_stock(request_id,true);
  IF (SELECT quantity FROM public.inventory_stock i WHERE i.product_id=fixture_product AND warehouse_id=source_id)<>10 THEN
    RAISE EXCEPTION 'L’approbation a touché le stock';
  END IF;

  UPDATE public.user_profiles SET is_active=false WHERE id=shipper;
  IF NOT EXISTS (SELECT FROM public.list_inter_site_stock_requests() x
       WHERE x.request->>'id'=request_id::text AND (x.request->>'missing_shipper')::boolean) THEN
    RAISE EXCEPTION 'L’alerte expéditeur manquant est absente';
  END IF;
  UPDATE public.user_profiles SET is_active=true WHERE id=shipper;
  PERFORM set_config('request.jwt.claim.sub',requester::text,true);
  PERFORM public.revise_inter_site_stock(request_id,4,'Besoin actualisé');
  PERFORM set_config('request.jwt.claim.sub',shipper::text,true);
  BEGIN
    PERFORM public.ship_inter_site_stock(request_id,4);
    RAISE EXCEPTION 'La révision non approuvée a été expédiée';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  PERFORM set_config('request.jwt.claim.sub',manager::text,true);
  PERFORM public.decide_inter_site_stock(request_id,true);
  PERFORM set_config('request.jwt.claim.sub',requester::text,true);
  PERFORM public.revise_inter_site_stock(request_id,3,'Quantité confirmée');
  PERFORM set_config('request.jwt.claim.sub',admin_id::text,true);
  PERFORM public.decide_inter_site_stock(request_id,true);
  PERFORM set_config('request.jwt.claim.sub',requester::text,true);
  BEGIN
    PERFORM public.ship_inter_site_stock(request_id,3);
    RAISE EXCEPTION 'Le demandeur a expédié';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM set_config('request.jwt.claim.sub',shipper::text,true);
  BEGIN
    PERFORM public.ship_inter_site_stock(request_id,2);
    RAISE EXCEPTION 'Expédition partielle autorisée';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  PERFORM public.ship_inter_site_stock(request_id,3);
  PERFORM public.ship_inter_site_stock(request_id,3);
  IF (SELECT quantity FROM public.inventory_stock i WHERE i.product_id=fixture_product AND warehouse_id=source_id)<>7 THEN
    RAISE EXCEPTION 'Le débit attendu est de 3 unités';
  END IF;
  PERFORM set_config('request.jwt.claim.sub',requester::text,true);
  PERFORM public.receive_inter_site_stock(request_id,2,'Une unité non reçue');
  IF NOT EXISTS (SELECT FROM public.inter_site_stock_requests WHERE id=request_id
      AND status='disputed' AND requested_by=requester AND received_by=requester AND received_quantity=2)
     OR NOT EXISTS (SELECT FROM public.operation_journal j WHERE j.source_id=request_id AND event='disputed:3'
       AND metadata->>'requested_by'=requester::text AND metadata->>'received_by'=requester::text)
     OR (SELECT quantity FROM public.inventory_stock i WHERE i.product_id=fixture_product AND warehouse_id=destination_id)<>3 THEN
    RAISE EXCEPTION 'Audit ou stabilité du stock à la réception incorrect';
  END IF;
END
$test$;
SELECT 'Demande sans débit, garde-fous, expédition idempotente, litige et audit' AS scenario;
ROLLBACK;
