# LoliExpress ERP · Recette technique avant RC1

**Décision du 8 décembre 2026 — recette bloquée.** Les validations ont été effectuées sur Supabase Gate et sur un build Flutter Web de la branche `gate/final-verification`, intégrant les corrections de design ci-dessous. Le tag `v1.0.0-RC1` attend la résolution des blocages et le rejeu de la recette. Les vérifications Android doivent couvrir le prochain APK candidat.

| Parcours | Résultat | Preuve de recette |
|---|---|---|
| Connexion et déconnexion | Validé depuis Flutter Web jusqu’à Supabase Auth | Mot de passe valide HTTP 200, incorrect HTTP 400 avec retour au formulaire. La déconnexion répond HTTP 204 et ramène au login. |
| Expiration du jeton | Validé au redémarrage Web avec un jeton local marqué expiré | Supabase répond HTTP 200 au rafraîchissement et l’administrateur retrouve son accueil. La révocation du jeton de rafraîchissement et l’expiration pendant une opération restent à tester. |
| Catalogue et réception | Validé en SQL pour la transaction. Le formulaire Web d’achat et le calcul des stocks sont vérifiés séparément. | Un article conditionné en paquets de 12 et en palettes de 1 680 est créé avec le rôle admin. La réception d’une palette de 500 000 CDF donne 1 680 bouteilles en stock. |
| Vente de deux paquets | **Bloqué** | Le formulaire de vente ne propose pas de conditionnement. La RPC ignore le champ de test destiné à exprimer le paquet et enregistre une quantité de 2. Le scénario témoin saisi à 24 bouteilles laisse 1 656 en stock après livraison, avec un CMP de 297,62 CDF par bouteille et un coût de sortie de 7 142,86 CDF. |
| Restaurant | Écran Web HTTP 200. Transaction et contrôles métier validés en SQL. | Sans stock, la préparation est refusée avec le code métier `P4302`. Après réception de 1 000 g de viande et de 10 pains, une brochette laisse 850 g et 9 pains. Le coût de préparation est de 1 600 CDF et la caisse reçoit 4 500 CDF. |
| Ristournes | Écran Web HTTP 200. Transaction validée en SQL. | 10 000 CDF HT de marchandises produisent 500 CDF de ristourne. Le total financier augmente de 500 CDF et la relance n’ajoute pas une seconde écriture. Le prix du produit et le prix de la vente historique restent à 375 CDF. |
| Personnel | Écran Web HTTP 200. Transaction validée en SQL. | Création d’un employé, soumission du salaire par le comptable, approbation admin et paiement comptable. La caisse diminue de 100 CDF et l’historique de l’employé indique « payé » avec la date de paiement. |
| Écran d’erreur et retour | Widget Flutter et parcours d’accès refusé Web validés | L’écran d’erreur affiche l’emblème et le bouton « Retour au tableau de bord ». Le retour remet à zéro la pile de navigation et repasse par la vérification de session. Depuis un écran interdit, le rôle commercial retrouve son accueil. |
| Espace de travail et rapports | Design validé. Filtre métier des rapports bloqué. | Espacement uniforme mesuré sur plusieurs lignes de cartes et défilement à fort agrandissement. Le test vérifie aussi le fondu à droite quand des filtres sont hors champ et la sélection par défilement. Les icônes informatives de la grille et les onglets de rapports utilisent des teintes neutres. Le clic sur « Aujourd’hui » change la sélection locale, sans requête de filtrage ni recalcul des métriques. |

Les [scripts SQL de recette](.) exécutent les RPC avec les droits de session correspondants et vérifient les lignes en base. Les fixtures sont annulées. Les séquences de numéros générés par les RPC peuvent avancer. Les justificatifs SQL sont des objets de test simulés, donc les parcours de dépôt de fichiers par l’interface restent à rejouer avec le prochain candidat.

Le build Web compile, l’analyse statique passe et les **31 tests Flutter** réussissent. La recette navigateur n’a relevé aucune réponse HTTP 5xx ni erreur critique ciblée (`NullPointerException`, vérification de nullité Flutter ou contrainte de clé étrangère). Les assertions SQL finales ne remontent aucune erreur de clé étrangère. Ces observations couvrent les scénarios exécutés et ne constituent pas une vérification exhaustive des journaux Gate.

## Avant le feu vert UAT

1. Câbler l’unité de vente et son facteur jusqu’à la livraison, au stock et au coût, puis rejouer l’achat d’une palette et la vente de deux paquets depuis l’interface.
2. Relier la période de rapports au chargement des métriques et vérifier le résultat sur deux plages distinctes.
3. Rejouer l’ensemble des écritures Restaurant, Ristournes et Personnel depuis leurs écrans, avec fichiers réels de recette, puis comparer les écritures et les soldes à la base.
4. Rejouer ces scénarios ainsi que la perte de session et la sortie d’erreur sur l’APK candidat.

## Rejeu après les correctifs

- La migration Gate `20261208190810` convertit la quantité saisie avec le facteur du catalogue et enregistre le conditionnement de vente sur la ligne. Le prix contractuel reste un prix par unité de base. La livraison, les retours et le CMP utilisent la quantité normalisée.
- Le scénario a été rejoué sur Gate. L’achat d’une palette ajoute 1 680 bouteilles. La vente de deux paquets vaut 9 000 CDF et la livraison retire 24 bouteilles, avec un coût de sortie de 7 142,86 CDF et un CMP restant de 297,62 CDF. Modifier le paquet en catalogue après la commande ne modifie pas la quantité livrée. Une unité inconnue ou un facteur périmé est refusé. Les appels historiques sans unité restent compatibles.
- Depuis Flutter Web, la requête « Ce mois » a envoyé les bornes du 1er décembre au 1er janvier exclu et « Aujourd’hui » celles du 8 au 9 décembre exclu. Les deux réponses Gate étaient HTTP 200 et le rapport s’est affiché. Un test automatisé vérifie aussi que deux plages dont les réponses diffèrent recalculent deux totaux distincts. L’inventaire et l’encours de créances restent des états à date.
- L’analyse statique est passée et les 35 tests Flutter ont réussi. La recette sur téléphone physique et l’accord utilisateur restent requis pour le tag.
