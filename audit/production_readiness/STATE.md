# État de reprise — 25 novembre 2026

**NOT_READY — REMAINING_BLOCKERS**

Gate initial `6a98532ebf5217c802cdab953c2af9201f5afe72`. Main `5a68a99`. PR #13 ouverte, Draft, état de fusion signalé UNSTABLE.

| ID | Priorité | État | Cause / dépendance | Fichiers et correction | Tests et preuves | Commit |
|---|---|---|---|---|---|---|
| DB-001 | P0 | BLOCKED_EXTERNAL | Production refuse la lecture métadonnées HTTP 403 | Collecteur et capture Gate, 2 701 objets sur 20 catégories | [Résumé](gate_catalog_summary.json) | Lot courant |
| DB-002 | P0 | BLOCKED_EXTERNAL | Gate déjà provisionné et cible vierge non confirmée | Rejeu à effectuer sans effacer Gate | 56 réussites, un contrôle à rejouer avant fixtures, neuf historiques non exécutés | `9ff342b` |
| DB-003 | P0 | TODO | Dépend du drift détaillé et d’une copie isolée | Migration à préparer | Répétition requise | — |
| SEC-001 | P0 | IN_PROGRESS | Revue par routine à terminer | Signatures inventoriées | [Catalogue](gate_catalog_summary.json) | Lot courant |
| SEC-002 | P0 | TEST_PASSED | Tables fermées en accès direct | Aucun ajout de privilèges | [Contrôle SQL](verify_rpc_only_tables.sql) sur Gate | Lot courant |
| SEC-003 | P0 | IN_PROGRESS | Matrice multi-rôles incomplète | Migration 025 resserre les droits de notification | [Contrôle SQL](verify_notification_grants.sql), lecture, préférences, trésorerie PASS | Lot courant |
| SEC-004 | P0 | TODO | Inventaire secrets et dépendances à qualifier | Contrôle anti-fuite du lot | Git ignore vérifié avant push | Lot courant |
| SEC-005 | P0 | TEST_PASSED | Advisors actualisés, constats à analyser | Aucun effacement d’alerte | [Advisors Gate](gate_advisors.json) | Lot courant |
| AUTH-001 | P0 | TODO | Boîte et transport de test requis pour la réception réelle | Supabase Auth, fonctions et redirections à vérifier | Connexions existantes, réception non testée | `9ff342b` |
| ERP-001–011 | P0 | TODO | Rejeu depuis l’interface et rapprochement complet à fournir | Services, écrans, migrations 001–024 | Suites transactionnelles partielles | `ad59a4d` |
| EDGE-001–002 | P0 | TODO | Dispatch Gate non configuré | Inventaire Edge et file de notifications | Deux fonctions vérifiées depuis Chromium | `9ff342b` |
| WEB-001 | P0 | TODO | Suite métier à construire | Preuves de connexion conservées | 7 connexions, magasinier et actions métier à couvrir | `9ff342b` |
| MOB-001–003 | P0 | TODO | NDK local interrompu, artefact et téléphone nécessaires | Workflows Appcircle et Codemagic | Voir passation Android | — |
| AI-001, OPS-001, PERF-001–003, UX-001, DOC-001, REL-001 | P0/P1 | TODO | Couverture à compléter selon la matrice | Voir plan maître | Aucune clôture déduite des archives | — |

## Lot de clôture 026

| ID | Priorité | État | Cause, correction et fichiers | Tests et preuves | Commit |
|---|---|---|---|---|---|
| SEC-001-A | P0 | DONE | Privilèges d’écriture directe hérités sur les comptes et journaux. Migration 026. | Six signatures examinées et validées, 49 refus par rôle, deux suites de régression financière. [Matrice](RPC_SECURITY_MATRIX.md) | `ed4b52d` |
| SEC-001-B | P0 | TODO | Revue des 35 signatures restantes, en commençant par commandes et factures. | Tests par RPC à compléter. | — |
| REL-001-A | P0 | DONE | [Orchestrateur](run_release_gate.py) et statuts explicites. | [Rapport](release_gate_results.json) produit, le gate sort en erreur tant que des contrôles restent non exécutés. | `ed4b52d` |
| DB-002-A | P0 | IMPLEMENTED | [Rejeu](replay_baseline.py) de la baseline, du registre numéroté et des suites SQL. | Garde de refus de Gate testée localement. Rejeu complet bloqué sur une cible vierge autorisée. | Lot de preuves 026 |
| SEC-002-A | P0 | TEST_PASSED | Contrôles REST et recherche de vues dépendantes. | 12/12 lectures directes sans données pour trois rôles, zéro vue dépendante. Revue des fonctions indirectes à achever. | Lot de preuves 026 |
| PERF-003-A | P0 | DONE | Deux transferts de six unités sur un stock de dix. Le premier nettoyage a nécessité l’identité d’audit. Le script la définit désormais. | [Preuve multisession](concurrent_transfer.json), un transfert réussi, un refus, solde conservé, nettoyage confirmé. | Lot de concurrence `test_concurrent_transfer.py` |

Les autres scénarios de concurrence sont ouverts. Le test de transfert est raccordé au gate avec `--with-gate-fixtures` sur le projet Gate.

## Lot 027

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| SEC-003-B | P0 | DONE | Suppression de la mise à jour directe par le livreur. Lecture affectée, écriture refusée et régressions validées sur Gate. [Résultats](delivery_boundary_results.json) |
| SEC-001-B | P0 | IN_PROGRESS | Six signatures supplémentaires examinées sur les commandes, la livraison et le stock. Les tests d’autorisation individuels restent à compléter. |
| PERF-003-B | P0 | TEST_PASSED | Rejeu séquentiel après une remise réussie et rollback après une tentative avec stock insuffisant. Deux assertions de la [suite de remise](delivery_boundary_results.json). La confirmation multisession reste ouverte. |

| PERF-003-C | P0 | DONE | Confirmation simultanée sur deux sessions distinctes. Le second appel confirme la remise existante sans nouvelle sortie du stock. | [Preuve et nettoyage](concurrent_handover.json), cible Gate et code à `608d751`. |

La reprise de la concurrence porte sur les ventes, encaissements, réceptions fournisseur et avoirs. Le parcours Web transversal reste à exécuter depuis Flutter.

## Lot 028

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| WEB-001-A | P0 | DONE | Réception magasinier sur Flutter Web, HTTP 200, stock 2 et un mouvement. Analyse, 18 tests Flutter, build Web et [preuve Chromium](warehouse-web.json) au code `7350ad2`. |
| PERF-003-D | P0 | DONE | Deux réceptions du même achat et de la même requête sur deux connexions en parallèle. Une réception, un mouvement et stock final de deux. | [Preuve](concurrent_receipt.json). Fixtures retirées. |
| PERF-003-E | P0 | DONE | Deux encaissements de 7 CDF sur une facture de 10 CDF. Sept seulement comptabilisés. | [Preuve multisession](concurrent_payment.json), nettoyage confirmé. |
| PERF-003-F | P0 | DONE | Deux commandes expédiées de six unités se disputent dix unités. Une seule sortie, stock final de quatre. | [Preuve multisession](concurrent_sales.json), nettoyage confirmé. |

## Reprise de concurrence et parcours

Cinq scénarios multisessions sont démontrés. La répétition séquentielle et le rollback partiel ont des preuves séparées dans `delivery_boundary_results.json`. Le cas restant de double avoir doit utiliser des factures de test rattachées à un environnement jetable. Leurs lignes sont immuables, ce qui empêche le nettoyage normal par suppression sur le Gate partagé. Les autres audits et parcours restent indépendants.

La prochaine vérification côté Web prolonge l’achat et la réception vers la commande commerciale. Le harnais `test_warehouse_receipt_web.py` fournit la préparation ciblée et la connexion Flutter. La prochaine revue RPC couvre `create_order_with_items`, `issue_order_invoice` et les fonctions de prix qui les alimentent.

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| SEC-001-C | P0 | DONE | Quatre RPC supplémentaires validées par une fixture à deux clients et rôles distincts. [SQL reproductible](verify_order_invoice_scope.sql) et [résultat Gate](order_invoice_scope_results.json). |

Gate local `f7d70c3` : [22 contrôles réussis et 7 non lancés](release_gate_028_results.json). Prochaine étape exécutable : finir la création d’achat depuis l’interface acheteur. Le formulaire est atteint dans Chromium. Le test doit distinguer la sélection de rôle du menu fournisseur et vérifier la réponse de `create_purchase_with_items` avant de changer de session.

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| WEB-001-B | P0 | DONE | L’acheteur voyait un menu produit vide dans le formulaire. La migration 029 et le service achats utilisent une liste limitée aux références actives, sans coût. SQL et analyse passent. Le test de régression est répertorié ci-dessous. |

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| SEC-001-D | P0 | DONE | Onze prédicats de rôle, 110 évaluations et contrôles d’exécution. [Preuve](role_predicates_results.json). |
| SEC-001-E | P0 | DONE | Quatre signatures de configuration et reporting, droits client, refus et régression. [Preuve](admin_reporting_results.json). |
| SEC-001-F | P0 | TEST_PASSED | Dix signatures historiques supplémentaires passent les contrôles de grants et de refus. Validation individuelle à terminer. [Preuve](remaining_rpc_grants_results.json). |


La [preuve acheteur → magasinier](purchase-web.json) est rattachée au code `308435a` et vérifiée sur Gate. Les deux écritures ont été demandées depuis Flutter Web, avec deux sessions séparées et réconciliation PostgreSQL. Les références de préparation ont été insérées par le harnais. Le cycle transversal entier ne peut donc pas encore être validé.

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| SEC-001-F1 | P0 | DONE | Annulation d’achat par l’acheteur, répétition et refus après réception ou facturation. Grants et refus B2B répertoriés dans le lot F. [Preuve](rpc_boundary_followup.json) |
| SEC-001-B1 | P0 | TEST_PASSED | Cinq refus supplémentaires du livreur sur les RPC de stock et de transition. Contrôles positifs de remise, stock et commande rejoués. [Preuve](rpc_boundary_followup.json) |

Le groupe SEC-001-F dispose maintenant de la [correspondance des signatures aux preuves](RPC_SECURITY_MATRIX.md). Les régressions achats, retours et avoirs ajoutent 19 résultats positifs. Ne pas confondre cette couverture ciblée avec la validation de tous les cas d’isolement et de concurrence.

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| SEC-004-A | P0 | DONE | Migration 030. Limite la lecture REST des produits aux colonnes publiques du catalogue. Six requêtes réelles, trois suites SQL et 18 tests Flutter. [REST](product_catalog_rest_results.json) · [SQL](product_catalog_boundary_results.json). |
| WEB-001-C | P0 | DONE | Le formulaire de vente lit le stock visible par le rôle commercial au lieu d’afficher 999. Client B2B : stock non communiqué. Analyse, tests et build Web réussis. [Création et confirmation vérifiées](sales-web.json) dans Chromium. |

Le catalogue du formulaire vente ne dépend plus d’une ancienne structure de remises absente des produits. Analyse Flutter propre et 19 tests réussis, dont la régression stock masqué/visible et absence de remise obsolète. Le tarif est toujours résolu par l’appel serveur à l’ajout. Le scénario navigateur de vente est documenté ci-dessous.

Le formulaire de vente propose le suivi des commandes au commercial et à l’administrateur. Il utilise le service de transition existant pour la confirmation, la préparation et l’expédition. La remise reste traitée dans le module livraison. Analyse, 19 tests Flutter, build Web et 7 tests Deno passent. Le test Web de confirmation est réussi.

| ID | Priorité | État | Correction et preuve |
|---|---|---|---|
| SEC-001-F2 | P0 | DONE | Le magasinier retrouve deux unités sur la commande remise et voit le reliquat ramené à une après son inspection. Le magasinier ne peut pas déclarer une unité revendable. [Résultat](warehouse_return_lookup_results.json). |

La [preuve vente → confirmation](sales-web.json) utilise le code applicatif `58d76e2`, vérifié dans Chromium sur une filiation documentaire à `c220a2b`. Les références du scénario proviennent de fixtures. La suite requiert encore l’émission et l’encaissement depuis Flutter. La migration 031 et le suivi de commande permettent la planification par un administrateur. Le contrat SQL est validé sur Gate. La planification et la remise depuis Flutter Web sont vérifiées sur Gate. La recette Android reste ouverte. L’émission de factures de test avec lignes immuables doit être vérifiée sur une cible jetable pour éviter de laisser des fixtures non nettoyables sur Gate.

La tentative Chromium de planification sur `1bfc616` a confirmé la commande sur Gate (HTTP 200), puis a expiré avant la mise en préparation. Le nettoyage des fixtures a réussi. La compilation Web Release a réussi. [Tentative](delivery-planning-web-attempt.json). Reprise depuis la racine avec `python3 audit/production_readiness/test_sales_order_web.py --plan-delivery --evidence-dir /tmp/loli-plan-next` et un accès SQL Gate autorisé via `SUPABASE_PAT`. Le scénario distingue désormais l’ouverture du suivi, la sélection de la commande et la confirmation du statut.

Le scénario Chromium étendu a réussi sur le code `e7650ef` avec trois sessions isolées, commerciale, administrateur et livreur. Le navigateur ouvre la liste des livraisons sans la carte et propose un bouton de remise. Les données de test ont été nettoyées. [Résultats et empreintes](delivery-web.json).

### Recette Web des menus

Les menus testés couvrent l’administrateur, le commercial, le comptable, l’acheteur, le magasinier, le livreur et deux comptes B2B. [Résultats](dashboard-menu-results.json). Les 37 contrôles couvrent les entrées listées dans le scénario et leurs réponses HTTP observées. Ils ne clôturent pas les formulaires et opérations internes de chaque écran.

La migration 032 autorise la lecture des articles actifs par le magasinier. Le prix d’achat reste exclu par la migration 030. Le code-barres saisi depuis Flutter produit HTTP 201 et un scan rattaché à l’article et à l’opérateur. Les essais B2B ont persisté deux lectures isolées et deux tickets privés. Les fixtures actives ont été retirées.

Restent notamment à vérifier les opérations de facturation, d’encaissement, de dépenses, de stock hors scan et les téléchargements B2B à partir de fixtures dédiées. Le contrôle caméra Android reste ouvert. L’historique visuel du scanner contient encore des exemples statiques. Les preuves antérieures d’achat, de commande commerciale et de remise restent référencées séparément.

### Opérations internes après 034

Les migrations 033 et 034 sont appliquées sur Gate. La première relie le téléchargement Flutter aux documents privés d’une facture ou livraison du client. La recette Chromium a utilisé deux bons de livraison de test et a contrôlé les octets reçus et l’isolation des métadonnées et objets. La seconde rend les dépenses approuvées lisibles par le comptable et conserve le paiement dans la RPC transactionnelle. La recette de 15 CDF est persistée et la caisse est rapprochée. Le transfert de trois unités et l’écart d’inventaire de moins une unité sont rapprochés avec le journal. Les fixtures opérationnelles ont été retirées. [Résultats](internal-operations-results.json).

L’émission de facture et l’encaissement client ont été rejoués avec des transactions SQL annulées. Leur recette Chromium reste à exécuter avec les lignes immuables sur une cible jetable. Les bons B2B ont été téléchargés depuis Chromium. La recette Android reste ouverte.

### Facturation et encaissement après 035

Le formulaire transmet désormais l’identifiant du client à la RPC de brouillon. La migration 035 permet au comptable de charger les clients et produits actifs. Les prix d’achat restent exclus du catalogue REST. Chromium confirme deux sauvegardes sur un seul brouillon contenant un article réel de test. La facture émise et payée partait d’une commande de test sans lignes. La caisse, la banque et le compte Mobile Money ont reçu respectivement 10, 5 et 10 CDF. La créance est passée de 25 à 15 puis à zéro. La validation Web de l’émission avec lignes immuables et du PDF correspondant reste ouverte. [Résultats](invoice-web-results.json).

PDF de brouillon Chromium vérifié par extraction de texte et empreinte, 19 tests Flutter et build Web réussis. Les quantités et les montants nets des factures émises viennent de `invoice_lines`. Validation SQL réussie. La recette Chromium du PDF émis avec lignes nécessite toujours une cible jetable. Les fixtures 035 et leurs écritures ont été retirées. [Résultats](invoice-pdf-results.json).

Le scénario Chromium de PDF émis peut maintenant utiliser une cible Supabase locale et des lignes réelles. La pile jetable `loli-invoice-pdf-qa` n’a pas démarré. Les deux registres ont téléchargé l’image PostgreSQL 17.6.1.095, puis Docker a échoué à enregistrer une couche faute d’espace. Aucun test Chromium de facture émise n’a été exécuté lors de cette tentative. Le scénario accepte `--phases issued_pdf --env-file <fichier-local>` après compilation Flutter pour la pile locale et application de la [fixture](seed_issued_pdf_local.sql). [État et preuves](invoice-pdf-results.json).

La reprise locale a libéré les caches Gradle régénérables et importé la même image PostgreSQL en une couche (1,23 Go). Docker a ensuite saturé le disque pendant la copie de la couche d’initialisation du conteneur avec son pilote `vfs`. L’image importée a été retirée pour rétablir l’espace de travail. La recette Chromium reste en attente d’une cible jetable autorisée ou d’un exécuteur Docker offrant assez d’espace pour les copies du pilote.

Recette Chromium du PDF émis réussie sur Gate. La maintenance réservée à Gate `20261201064001` a supprimé uniquement la fixture `QA-FACTURE-035`. Elle a verrouillé la table des lignes pendant la transaction et restauré le déclencheur avant validation. Une lecture indépendante confirme l’absence des références de recette et la présence du verrou. Le test SQL d’immuabilité a réussi après nettoyage. Cette entrée de maintenance figure dans l’historique distant de Gate et ne fait pas partie des migrations applicatives à rejouer. [Résultats](invoice-pdf-results.json).
