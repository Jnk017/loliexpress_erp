BEGIN;
CREATE TEMP TABLE expected_phase1(result text);
DO $$
DECLARE admin_id uuid; manager_id uuid; accountant_id uuid; other_accountant uuid:=gen_random_uuid(); cashier_a uuid:=gen_random_uuid();
 cashier_b uuid:=gen_random_uuid(); site_manager_id uuid:=gen_random_uuid(); keeper uuid:=gen_random_uuid();
 site_a uuid; site_b uuid; register_a uuid; register_b uuid; sid_a uuid:=gen_random_uuid();
 sid_b uuid:=gen_random_uuid(); dep uuid:=gen_random_uuid(); inter uuid:=gen_random_uuid();
 disputed uuid:=gen_random_uuid(); st uuid:=gen_random_uuid(); output_count integer;
 product uuid; bank uuid; bank_dep uuid:=gen_random_uuid();
 usd_session_a uuid:=gen_random_uuid(); usd_session_b uuid:=gen_random_uuid();
 usd_a uuid; usd_b uuid; usd_inter uuid:=gen_random_uuid();
 direct_cash uuid:=gen_random_uuid(); approved_cash uuid:=gen_random_uuid(); dual_cash uuid:=gen_random_uuid();
 direct_bank uuid:=gen_random_uuid(); approved_bank uuid:=gen_random_uuid(); dual_bank uuid:=gen_random_uuid();
 direct_manager uuid:=gen_random_uuid();
 n10 jsonb:='[{"denomination":10,"quantity":1}]'; n5 jsonb:='[{"denomination":5,"quantity":1}]';
 d date:=public.daily_control_day();
BEGIN
 SELECT user_id INTO STRICT admin_id FROM public.user_roles WHERE role_code='admin' LIMIT 1;
 SELECT user_id INTO STRICT accountant_id FROM public.user_roles WHERE role_code='comptable' LIMIT 1;
 SELECT user_id INTO STRICT manager_id FROM public.user_roles WHERE role_code='manager' LIMIT 1;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 INSERT INTO public.warehouse_locations(name,is_active,stock_purpose)
 VALUES ('UAT jour A '||left(sid_a::text,8),true,'resale') RETURNING id INTO site_a;
 INSERT INTO public.warehouse_locations(name,is_active,stock_purpose)
 VALUES ('UAT jour B '||left(sid_b::text,8),true,'resale') RETURNING id INTO site_b;
 INSERT INTO auth.users(id,email,email_confirmed_at)
 SELECT fixture,fixture::text||'@daily-fixture.test',now() FROM unnest(ARRAY[cashier_a,cashier_b,site_manager_id,keeper,other_accountant]) fixture;
 PERFORM public.admin_update_user_access(cashier_a,'Caissier A',NULL,NULL,NULL,ARRAY['cashier'],ARRAY[site_a]);
 PERFORM public.admin_update_user_access(cashier_b,'Caissier B',NULL,NULL,NULL,ARRAY['cashier'],ARRAY[site_b]);
 PERFORM public.admin_update_user_access(site_manager_id,'Gérant A',NULL,NULL,NULL,ARRAY['site_manager'],ARRAY[site_a]);
 PERFORM public.admin_update_user_access(other_accountant,'Comptable distinct',NULL,NULL,'comptable',ARRAY['comptable'],ARRAY[]::uuid[]);
 PERFORM public.admin_update_user_access(keeper,'Magasinier A',NULL,NULL,'warehouse_staff',ARRAY['warehouse_staff'],ARRAY[site_a]);
 BEGIN
   INSERT INTO public.user_roles(user_id,role_code) VALUES(cashier_a,'comptable');
   RAISE EXCEPTION 'Cumul Caissier / Comptable autorisé';
 EXCEPTION WHEN check_violation THEN NULL; END;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
  VALUES('UAT CDF A','CDF',1000,1000,true,site_a) RETURNING id INTO register_a;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
  VALUES('UAT CDF B','CDF',100,100,true,site_b) RETURNING id INTO register_b;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
  VALUES('UAT USD A','USD',100,100,true,site_a) RETURNING id INTO usd_a;
 INSERT INTO public.cash_registers(name,currency,opening_balance,current_balance,is_active,warehouse_id)
  VALUES('UAT USD B','USD',10,10,true,site_b) RETURNING id INTO usd_b;
 INSERT INTO public.treasury_usd_cost_basis(account_kind,account_id,usd_balance,cost_cdf)
  VALUES('cash',usd_a,100,225000),('cash',usd_b,10,23000);
 PERFORM public.create_central_vault('Coffre central UAT');
 BEGIN
   PERFORM public.create_central_vault('Interdit');
   RAISE EXCEPTION 'Deux coffres autorisés';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 EXECUTE 'SET LOCAL ROLE authenticated';
 SELECT count(*) INTO output_count FROM public.central_vault_balances;
 EXECUTE 'RESET ROLE';
 IF output_count<>2 THEN RAISE EXCEPTION 'soldes coffre CDF/USD manquants'; END IF;

 INSERT INTO public.products(sku,name,unit_price,is_active)
  VALUES('UAT-STOCK-'||left(st::text,8),'Produit test jour',100,true) RETURNING id INTO product;
 BEGIN
   INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,created_by)
   VALUES(product,site_a,'in',10,admin_id);
   RAISE EXCEPTION 'Stock autorisé sans ouverture';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL; END;
 INSERT INTO public.bank_accounts(account_name,bank_name,currency,current_balance,is_active,account_channel)
 VALUES('UAT Banque','GATE','CDF',0,true,'bank_transfer') RETURNING id INTO bank;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',site_manager_id,'role','authenticated')::text,true);
 BEGIN
   PERFORM * FROM public.get_central_vault_balances();
   RAISE EXCEPTION 'Gérant voit le solde du coffre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 EXECUTE 'SET LOCAL ROLE authenticated';
 BEGIN
   PERFORM * FROM public.central_vault_balances;
   RAISE EXCEPTION 'Gérant lit directement le coffre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 EXECUTE 'RESET ROLE';
 IF NOT EXISTS(SELECT FROM public.list_cash_deposit_destinations('CDF') WHERE destination_type='coffre')
 THEN RAISE EXCEPTION 'Destination coffre absente'; END IF;
 PERFORM public.submit_daily_cash_transfer(bank_dep,'banque',register_a,bank,25,NULL,NULL,'[{"denomination":25,"quantity":1}]','BORD-TEST');
 BEGIN
  PERFORM public.submit_daily_cash_transfer(gen_random_uuid(),'coffre',register_a,NULL,100,
      NULL,NULL,'[{"denomination":100,"quantity":1}]');
  RAISE EXCEPTION 'Un dépôt coffre sans bordereau a été accepté';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM public.submit_daily_cash_transfer(dep,'coffre',register_a,NULL,100,NULL,NULL,'[{"denomination":100,"quantity":1}]','COFFRE-123');

 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_a,'role','authenticated')::text,true);
 BEGIN
   UPDATE public.cash_registers SET current_balance=900 WHERE id=register_a;
   RAISE EXCEPTION 'Mouvement autorisé sans ouverture';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL; END;
 BEGIN
   PERFORM * FROM public.get_central_vault_balances();
   RAISE EXCEPTION 'Caissier voit le solde du coffre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM public.submit_daily_control_opening(sid_a,'cash',site_a,jsonb_build_object(register_a,'[{"denomination":25,"quantity":1},{"denomination":100,"quantity":3},{"denomination":50,"quantity":1},{"denomination":625,"quantity":1}]'::jsonb));
 PERFORM public.submit_daily_control_opening(usd_session_a,'cash',site_a,jsonb_build_object(usd_a,'[{"denomination":20,"quantity":5}]'::jsonb));
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_b,'role','authenticated')::text,true);
 PERFORM public.submit_daily_control_opening(sid_b,'cash',site_b,jsonb_build_object(register_b,'[{"denomination":100,"quantity":1}]'::jsonb));
 PERFORM public.submit_daily_control_opening(usd_session_b,'cash',site_b,jsonb_build_object(usd_b,'[{"denomination":10,"quantity":1}]'::jsonb));
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',keeper,'role','authenticated')::text,true);
 PERFORM public.submit_daily_control_opening(st,'stock',site_a,'{}');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_opening(sid_a,true);
 PERFORM public.review_daily_control_opening(usd_session_a,true);
 PERFORM public.review_daily_control_opening(sid_b,true);
 PERFORM public.review_daily_control_opening(usd_session_b,true);
 PERFORM public.review_daily_control_opening(st,true);
 INSERT INTO public.stock_movements(product_id,warehouse_id,movement_type,quantity,created_by)
   VALUES(product,site_a,'in',10,accountant_id);
 UPDATE public.inventory_valuations v SET value_cdf=1000
   FROM public.inventory_stock x WHERE v.stock_id=x.id AND x.product_id=product AND x.warehouse_id=site_a;
 PERFORM public.review_daily_cash_transfer(bank_dep,true);
 IF (SELECT current_balance FROM public.bank_accounts WHERE id=bank)<>25
    OR (SELECT count(*) FROM public.operational_treasury_postings WHERE operation_id=bank_dep)<>2
   OR (SELECT count(*) FROM public.cash_movements WHERE daily_transfer_id=bank_dep)<>1
   OR (SELECT count(*) FROM public.bank_transactions WHERE daily_transfer_id=bank_dep)<>1
 THEN RAISE EXCEPTION 'Banque non rapprochée'; END IF;
 PERFORM public.review_daily_cash_transfer(dep,true);
 PERFORM public.review_daily_cash_transfer(dep,true);
 IF (SELECT balance FROM public.get_central_vault_balances() WHERE currency='CDF')<>100
   OR (SELECT current_balance FROM public.cash_registers WHERE id=register_a)<>875
   OR (SELECT count(*) FROM public.central_vault_postings WHERE transfer_id=dep)<>1
   OR (SELECT notes->>'62500' FROM public.cash_drawer_denomination_state
       WHERE cash_register_id=register_a AND NOT needs_reconciliation) IS DISTINCT FROM '1'
 THEN RAISE EXCEPTION 'Dépôt coffre non rapproché'; END IF;
 PERFORM public.submit_daily_cash_transfer(inter,'inter_sites',register_a,register_b,200,'Réassort',current_date);
 PERFORM public.submit_daily_cash_transfer(usd_inter,'inter_sites',usd_a,usd_b,20,'Réassort USD',current_date);
 PERFORM public.submit_daily_cash_transfer(disputed,'inter_sites',register_a,register_b,50,'Réassort',current_date);
 BEGIN
   PERFORM public.review_daily_cash_transfer(inter,true);
   RAISE EXCEPTION 'Auto-approbation Comptable autorisée';
 EXCEPTION WHEN insufficient_privilege THEN
   IF SQLERRM NOT LIKE '%autre responsable%' THEN RAISE; END IF;
 END;
 BEGIN
   PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',other_accountant,'role','authenticated')::text,true);
   PERFORM public.approve_inter_site_cash_transfer_with_notes(inter,'[{"denomination":100,"quantity":2}]');
   IF NOT EXISTS(SELECT FROM public.daily_cash_transfers WHERE id=inter AND approved_by=other_accountant)
   THEN RAISE EXCEPTION 'Un autre Comptable doit pouvoir approuver'; END IF;
   RAISE EXCEPTION USING ERRCODE='P8801',MESSAGE='Décision Comptable vérifiée et annulée';
 EXCEPTION WHEN SQLSTATE 'P8801' THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_id,'role','authenticated')::text,true);
 PERFORM public.approve_inter_site_cash_transfer_with_notes(inter,'[{"denomination":100,"quantity":2}]');
 PERFORM public.approve_inter_site_cash_transfer_with_notes(disputed,'[{"denomination":50,"quantity":1}]');
 PERFORM public.approve_inter_site_cash_transfer_with_notes(usd_inter,'[{"denomination":20,"quantity":1}]');
 IF NOT EXISTS(SELECT FROM public.treasury_usd_cost_basis b WHERE b.account_id=usd_b
    AND b.usd_balance=30 AND b.cost_cdf=68000 AND NOT b.needs_reconciliation)
   OR NOT EXISTS(SELECT FROM public.treasury_usd_cost_basis b WHERE b.account_id=usd_a
    AND b.usd_balance=80 AND b.cost_cdf=180000 AND NOT b.needs_reconciliation)
 THEN RAISE EXCEPTION 'Coût USD non transmis'; END IF;
 IF (SELECT count(*) FROM public.operational_treasury_postings WHERE operation_id=inter)<>2
    OR (SELECT sum(signed_amount) FROM public.operational_treasury_postings WHERE operation_id=inter)<>0
    OR (SELECT count(*) FROM public.cash_movements WHERE daily_transfer_id=inter)<>2
 THEN RAISE EXCEPTION 'Deux écritures équilibrées requises'; END IF;
 BEGIN
   UPDATE public.cash_registers SET current_balance=249 WHERE id=register_b;
   RAISE EXCEPTION 'Fonds réservés dépensables';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_b,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF NOT EXISTS(SELECT FROM public.list_cash_transfers_to_receive() id WHERE id=inter)
    OR NOT EXISTS(SELECT FROM public.operation_journal WHERE source_id=inter AND warehouse_id=site_b AND direction='in')
    OR EXISTS(SELECT FROM public.operation_journal WHERE source_id=inter AND warehouse_id=site_a)
 THEN RAISE EXCEPTION 'Cloisonnement réception ou journal destinataire incorrect'; END IF;
 EXECUTE 'RESET ROLE';
 IF NOT EXISTS(SELECT FROM public.notification_queue WHERE recipient_id=cashier_b AND related_entity_id=inter)
 THEN RAISE EXCEPTION 'Notification réception absente'; END IF;
 IF public.daily_cash_reserved(register_b)<>250 THEN RAISE EXCEPTION 'Réservation source erronée'; END IF;
 PERFORM public.receive_daily_cash_transfer_with_notes(inter,'[{"denomination":100,"quantity":2}]');
 PERFORM public.receive_daily_cash_transfer_with_notes(inter,'[{"denomination":100,"quantity":2}]');
 PERFORM public.receive_daily_cash_transfer(usd_inter,20);
 PERFORM public.receive_daily_cash_transfer(disputed,40,'Billet manquant');
 IF (SELECT status FROM public.daily_cash_transfers WHERE id=inter)<>'received'
    OR (SELECT status FROM public.daily_cash_transfers WHERE id=disputed)<>'disputed'
 THEN RAISE EXCEPTION 'Statuts de réception incorrects'; END IF;
 IF public.daily_cash_reserved(register_b)<>50
    OR (SELECT notes->>'10000' FROM public.cash_drawer_denomination_state
         WHERE cash_register_id=register_b AND NOT needs_reconciliation) IS DISTINCT FROM '3'
 THEN
   RAISE EXCEPTION 'Réception confirmée n’a pas libéré le montant attendu';
 END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_a,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF NOT EXISTS(SELECT FROM public.operation_journal WHERE source_id=inter AND warehouse_id=site_a
      AND direction='out' AND actor_user_id=manager_id)
    OR EXISTS(SELECT FROM public.operation_journal WHERE source_id=inter AND warehouse_id=site_b)
 THEN RAISE EXCEPTION 'Cloisonnement ou traçabilité du débit source incorrect'; END IF;
 EXECUTE 'RESET ROLE';
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_b,'role','authenticated')::text,true);
 BEGIN
   UPDATE public.cash_registers SET current_balance=49 WHERE id=register_b;
   RAISE EXCEPTION 'Fonds litigieux dépensables';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_a,'role','authenticated')::text,true);
 PERFORM public.submit_cash_register_closing(sid_a,jsonb_build_object(register_a,'[{"denomination":100,"quantity":5},{"denomination":25,"quantity":3}]'::jsonb),'erreur_saisie',cashier_a,'Écart revérifié au comptage');
 BEGIN
   UPDATE public.cash_registers SET current_balance=649 WHERE id=register_a;
   RAISE EXCEPTION 'Mouvement autorisé pendant la clôture';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_closing(sid_a,true);
 PERFORM public.review_daily_control_closing(sid_a,true);
 IF (SELECT current_balance FROM public.cash_registers WHERE id=register_a)<>575
    OR (SELECT count(*) FROM public.expenses e WHERE e.requested_by=cashier_a AND e.amount=50 AND e.status='executed')<>1
    OR (SELECT count(*) FROM public.operation_journal j WHERE j.reference_document=sid_a::text
        AND j.operation_type='perte_caisse' AND j.actor_user_id=cashier_a)<>1
 THEN RAISE EXCEPTION 'Clôture et perte non rapprochées'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',keeper,'role','authenticated')::text,true);
 IF public.is_daily_stock_open(site_a) IS DISTINCT FROM true
   OR public.is_daily_stock_open(site_b) IS DISTINCT FROM false
 THEN RAISE EXCEPTION 'État du stock incorrect pour le Magasinier'; END IF;
 PERFORM public.submit_stock_session_count(st,site_a,false,jsonb_build_object(product,8),'casse',keeper);
 IF public.is_daily_stock_open(site_a) IS DISTINCT FROM false
 THEN RAISE EXCEPTION 'Stock encore ouvert pendant la clôture'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 IF NOT EXISTS (SELECT FROM public.list_stock_approval_totals(ARRAY[st]) t
   WHERE t.product_count=1 AND t.theoretical_cdf=1000 AND t.counted_cdf=800 AND t.variance_cdf=-200) THEN
   RAISE EXCEPTION 'Résumé CMP de la file Stock incohérent';
 END IF;
 PERFORM public.review_daily_control_closing(st,true);
 IF (SELECT quantity FROM public.inventory_stock WHERE product_id=product AND warehouse_id=site_a)<>8
   OR (SELECT count(*) FROM public.expenses WHERE requested_by=keeper AND amount=200)<>1
   OR (public.get_daily_control_z(st)->'lines'->0->>'closing_quantity')::integer<>8
   OR (public.get_daily_control_z(st)->'lines'->0->>'opening_variance_value_cdf')::numeric IS DISTINCT FROM 0::numeric
   OR (public.get_daily_control_z(st)->'lines'->0->>'variance_value_cdf')::numeric IS DISTINCT FROM -200::numeric
 THEN RAISE EXCEPTION 'Clôture du stock ou résultat Z incohérent'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',keeper,'role','authenticated')::text,true);
 IF (public.get_daily_control_z(st)->'lines'->0->>'variance_value_cdf')::numeric IS DISTINCT FROM -200::numeric
 THEN RAISE EXCEPTION 'La valorisation de sa session manque pour le Magasinier'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_b,'role','authenticated')::text,true);
 -- Vault outflows: direct, accountant and dual accounting-management requesters.
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 PERFORM public.submit_central_vault_outflow(direct_cash,'caisse',register_b,'CDF',10,n10,d,'Fournisseur');
 PERFORM public.submit_central_vault_outflow(direct_cash,'caisse',register_b,'CDF',10,n10,d,'Fournisseur');
 PERFORM public.submit_central_vault_outflow(direct_bank,'banque',bank,'CDF',10,n10,d,NULL,'BANK-01');
 BEGIN
   PERFORM public.submit_central_vault_outflow(gen_random_uuid(),'banque',bank,'CDF',5,n5,d,NULL,NULL);
   RAISE EXCEPTION 'Le bordereau banque aurait dû être requis';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 BEGIN
   PERFORM public.submit_central_vault_outflow(gen_random_uuid(),'caisse',register_b,'CDF',100,n10,d,'Fournisseur');
   RAISE EXCEPTION 'Billetage incohérent accepté';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 BEGIN
   PERFORM public.submit_central_vault_outflow(gen_random_uuid(),'caisse',register_b,'CDF',1000,'[{"denomination":1000,"quantity":1}]',d,'Fournisseur');
   RAISE EXCEPTION 'Dépassement du solde coffre';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 BEGIN
   PERFORM public.submit_central_vault_outflow(gen_random_uuid(),'fournisseur',register_b,'CDF',5,n5,d,'Facture');
   RAISE EXCEPTION 'Paiement direct fournisseur accepté';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 PERFORM public.submit_central_vault_outflow(approved_cash,'caisse',register_b,'CDF',10,n10,d,'Fournisseur');
 PERFORM public.submit_central_vault_outflow(approved_bank,'banque',bank,'CDF',5,n5,d,NULL,'BANK-02');
 IF (SELECT count(*) FROM public.central_vault_debits WHERE transfer_id IN (approved_cash,approved_bank))<>0
 THEN RAISE EXCEPTION 'Le Comptable a exécuté sans approbation'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_id,'role','authenticated')::text,true);
 PERFORM public.review_central_vault_outflow(approved_cash,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 PERFORM public.review_central_vault_outflow(approved_bank,true);
 INSERT INTO public.user_roles(user_id,role_code) VALUES(accountant_id,'manager') ON CONFLICT DO NOTHING;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 PERFORM public.submit_central_vault_outflow(dual_cash,'caisse',register_b,'CDF',5,n5,d,'Fournisseur');
 PERFORM public.submit_central_vault_outflow(dual_bank,'banque',bank,'CDF',5,n5,d,NULL,'BANK-03');
 BEGIN
  PERFORM public.review_central_vault_outflow(dual_cash,true);
  RAISE EXCEPTION 'Auto-approbation autorisée';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_id,'role','authenticated')::text,true);
 BEGIN
  PERFORM public.review_central_vault_outflow(dual_bank,true);
  RAISE EXCEPTION 'Manager autorisé pour Comptable cumulé';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',admin_id,'role','authenticated')::text,true);
 PERFORM public.review_central_vault_outflow(dual_cash,true);
 PERFORM public.review_central_vault_outflow(dual_bank,true);
 IF (SELECT balance FROM public.get_central_vault_balances() WHERE currency='CDF')<>55
    OR (SELECT count(*) FROM public.central_vault_debits WHERE transfer_id IN(direct_cash,direct_bank,approved_cash,approved_bank,dual_cash,dual_bank))<>6
    OR (SELECT count(*) FROM public.cash_movements WHERE vault_outflow_id IN(direct_cash,approved_cash,dual_cash))<>3
    OR (SELECT count(*) FROM public.bank_transactions WHERE vault_outflow_id IN(direct_bank,approved_bank,dual_bank))<>3
    OR (SELECT count(*) FROM public.operation_journal WHERE source_table='central_vault_outflows'
       AND source_id IN(direct_cash,direct_bank,approved_cash,approved_bank,dual_cash,dual_bank))<>6
 THEN RAISE EXCEPTION 'Sorties coffre non rapprochées'; END IF;
 IF (SELECT count(*) FROM jsonb_array_elements(public.get_accounting_dashboard(now()-interval '1 day',now()+interval '1 day','CDF',true)->'accounts') a
       WHERE a->>'channel'='coffre')<>2 THEN RAISE EXCEPTION 'Coffre absent de la position globale'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_id,'role','authenticated')::text,true);
 PERFORM public.submit_central_vault_outflow(direct_manager,'banque',bank,'CDF',5,n5,d,NULL,'BANK-04');
 IF NOT EXISTS(SELECT FROM public.central_vault_debits WHERE transfer_id=direct_manager AND amount=5) OR
    (SELECT count(*) FROM jsonb_array_elements(public.get_accounting_dashboard(now()-interval '1 day',now()+interval '1 day','CDF',true)->'accounts') a
       WHERE a->>'channel'='coffre')<>2 THEN RAISE EXCEPTION 'Sortie directe Manager ou coffre consolidé manquant'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 DELETE FROM public.user_roles WHERE user_id=accountant_id AND role_code='manager';
 IF (SELECT count(*) FROM jsonb_array_elements(public.get_accounting_dashboard(now()-interval '1 day',now()+interval '1 day','CDF',true)->'accounts') a
       WHERE a->>'channel'='coffre')<>2 THEN RAISE EXCEPTION 'Coffre absent de la position Comptable'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',site_manager_id,'role','authenticated')::text,true);
 BEGIN
  PERFORM * FROM public.list_central_vault_outflow_destinations('CDF');
  RAISE EXCEPTION 'Gestionnaire de site voit le formulaire coffre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_b,'role','authenticated')::text,true);
 BEGIN
   PERFORM * FROM public.list_central_vault_outflow_destinations('CDF');
   RAISE EXCEPTION 'Caissier voit le formulaire coffre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
   PERFORM public.get_accounting_dashboard(now()-interval '1 day',now()+interval '1 day','CDF',true);
   RAISE EXCEPTION 'Caissier voit la position globale';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM public.submit_cash_register_closing(sid_b,jsonb_build_object(register_b,'[{"denomination":100,"quantity":3},{"denomination":25,"quantity":1}]'::jsonb));
 IF NOT EXISTS(SELECT FROM public.daily_control_cash_lines WHERE session_id=sid_b
     AND theoretical_amount=325 AND funds_in_transit=50 AND variance=0)
 THEN RAISE EXCEPTION 'Le comptage inclut des fonds indisponibles'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 PERFORM public.review_daily_control_closing(sid_b,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_id,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF (SELECT count(*) FROM public.central_vault_balances)<>2 THEN RAISE EXCEPTION 'Coffre Manager'; END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',accountant_id,'role','authenticated')::text,true);
 IF (SELECT count(*) FROM public.central_vault_balances)<>2 THEN RAISE EXCEPTION 'Coffre Comptable'; END IF;
 EXECUTE 'RESET ROLE';
 INSERT INTO public.user_roles(user_id,role_code) VALUES(cashier_a,'admin') ON CONFLICT DO NOTHING;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cashier_a,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF EXISTS(SELECT FROM public.bank_accounts WHERE id=bank) THEN RAISE EXCEPTION 'Caissier cumulé lit le solde bancaire'; END IF;
 IF (public.get_admin_total_report(now()-interval '1 day',now()+interval '1 day')
        #>>'{operations,bank_balance_cdf}')::numeric IS DISTINCT FROM 0 THEN
   RAISE EXCEPTION 'Caissier cumulé lit le solde bancaire agrégé';
 END IF;
 BEGIN
   PERFORM * FROM public.central_vault_balances;
   RAISE EXCEPTION 'Caissier cumulé lit directement le coffre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 EXECUTE 'RESET ROLE';
 INSERT INTO expected_phase1 VALUES
 ('Coffre unique, 2 devises, refus 42501 Gérant/Caissier, choix de destination Gérant et dépôt idempotent'),
 ('Cumuls Comptable interdits avec Caissier, ouverture Comptable et verrou caisse vérifiés'),
 ('Deux écritures inter-sites, réservation, réception idempotente et statut disputed'),
 ('Déficit de 50 CDF, perte unique et responsable inscrit au Journal'),
 ('Dépôt bancaire équilibré, ouverture de stock obligatoire et perte de 2 unités pour 200 CDF avec rapport Z'),
 ('Clôture destination: fonds litigieux séparés du comptage physique'),
 ('Transfert de 20 USD: coût CDF transféré sans invalider le coût moyen des deux caisses'),
 ('Les trois circuits coffre, les six autorisations, le Journal, le refus fournisseur et le solde sont vérifiés');
END $$;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path TO public,extensions;
SELECT plan(8);
SELECT ok(result<>'',result) FROM expected_phase1;
SELECT * FROM finish();

ROLLBACK;
