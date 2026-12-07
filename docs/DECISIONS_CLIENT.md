# Suivi des décisions client

Ce fichier recense les points que le cahier des charges (v0.2, 4 décembre 2026)
laisse à la décision du client. **Aucun n'est tranché par le développement.**
Quand une valeur provisoire existe dans le code, elle est indiquée comme telle.

Statuts : `OUVERT` (aucune décision), `PROVISOIRE` (valeur technique en place,
à confirmer), `DÉCIDÉ`.

| # | Sujet | Réf. cahier | État | Situation actuelle dans le code | Décision attendue |
|---|---|---|---|---|---|
| D01 | Nomenclature officielle des statuts et transitions | §5.7, §15.2 | PROVISOIRE | Base : `draft, submitted, under_review, shortlisted, waitlisted, accepted, rejected`. Absents : **Admissible**, **Non admissible**. Pas de transition `submitted → shortlisted`. | Liste définitive, transitions autorisées, notification associée à chacune. |
| D02 | Inclusivité des bornes de période | §6.2, §15.2 | PROVISOIRE (écart) | `enforce_application_state` fige la période en `[)` (clôture **exclue**). Le cahier indique début A ≤ fin B (bornes **inclusives par défaut**). Conséquence : deux offres dont la clôture de l'une égale l'ouverture de l'autre ne sont pas bloquées. | Confirmer inclusive `[]` ou semi-ouverte `[)`, et l'heure exacte de clôture. |
| D03 | Critères et barèmes d'évaluation | §5.6, §15.2 | OUVERT | Critères par offre avec `max_points`. | Critères types, barèmes, règles de validation. |
| D04 | Méthode de calcul (somme, moyenne, pondération) | §5.6 | PROVISOIRE | La vue `evaluation_results` fait une somme brute par évaluateur. Aucune formule d'agrégation entre évaluateurs. | Formule officielle. |
| D05 | Nombre d'évaluateurs par dossier | §15.2 | OUVERT | Aucune limite imposée. | Minimum / maximum, règle en cas de désaccord. |
| D06 | Champs de formulaire et pièces justificatives | §5.3, §15.2 | OUVERT | Configurables par offre. | Liste réelle par type d'offre. |
| D07 | Formats, tailles, nombre de pièces, photo | §5.3, §15.2 | PROVISOIRE | PDF/JPEG/PNG, 10 Mio par pièce, avis PDF 20 Mio. | Valeurs définitives, dimensions de photo. |
| D08 | Fournisseurs e-mail / SMS | §10.2, §15.2 | OUVERT | E-mail : SMTP (Mailpit en local). SMS : simulation uniquement. | Fournisseur, coût, pays desservis, contrat. |
| D09 | Hébergement et résidence des données | §9.3, §15.2 | OUVERT | Supabase local ; Vercel envisagé. | Prestataire, pays, sauvegardes, souveraineté. |
| D10 | Durées de conservation | §5.9, §9.3 | OUVERT | Aucune purge. | Candidatures, pièces, journaux, notifications. |
| D11 | Formalités HAPDP et responsable du traitement | §9.3 | OUVERT | Hors développement. | Désignation et formalités avant tout vrai dossier. |
| D12 | Matrice finale des permissions | §4, §15.2 | PROVISOIRE | Matrice des migrations 001, 003, 004. | Validation de la matrice par rôle. |
| D13 | Politique MFA des administrateurs | §9.2, §7.2 | OUVERT | MFA TOTP disponible dans la configuration Supabase, non imposée. | Obligatoire pour quels rôles. |
| D14 | Versionnement des offres et modification après publication | §5.4, §8.1 | OUVERT (écart) | Migration 008 : offre figée après publication ; pas de table de versions. Le cahier prévoit « modifier avant ou pendant la période autorisée ». | Quels champs modifiables, jusqu'à quand, et effet sur les candidatures déjà soumises. |
| D15 | Correction exceptionnelle par l'administration | §6.3 | OUVERT | Non implémentée. | Autorisée ou non, procédure. |
| D16 | Candidatures multiples sur une même offre | §6.2 | PROVISOIRE | `unique (candidate_id, offer_id)` : une seule candidature par offre. | Confirmer. |
| D17 | Sens de « correspondance » dans le filtrage | §5.6 | PROVISOIRE | Implémentée comme **texte contenu** (insensible à la casse). Les autres opérateurs : égalité, choix dans une liste, seuil minimal et maximal, intervalle (bornes incluses). | Confirmer le sens (texte contenu, expression exacte, autre). |
| D18 | Champs autorisés pour le filtrage et la recherche | §5.6 | PROVISOIRE | Tous les champs **actifs** du formulaire de l'offre ; recherche texte dans le nom du candidat et les champs texte, zone de texte et listes. Courriel et téléphone ne sont pas cherchés. | Liste des champs réellement filtrables, champs sensibles à exclure. |
| D19 | Bornes d'un intervalle de filtrage | §5.6 | PROVISOIRE | Inclusives (min et max compris). | Confirmer. |

## Garde-fous ajoutés par le module A (à confirmer)

Ces règles ne figurent pas dans le cahier. Elles ont été ajoutées par prudence
et peuvent être retirées sur décision du client.

| # | Garde-fou | Où |
|---|---|---|
| G01 | Un agent ne peut pas être affecté à **sa propre candidature**. | `admin_assign_application`, `admin_set_assignment_active` |
| G02 | Un motif (3 à 500 caractères) est obligatoire pour désactiver une affectation ou un compte. | fonctions `admin_set_*` |
| G03 | Une affectation n'est jamais supprimée, seulement désactivée (historique conservé). Les écritures directes sur la table sont retirées aux utilisateurs. | migration 012 |
| G04 | La désactivation d'un compte ne réactive pas ses affectations : chaque réactivation est une décision explicite. | `admin_set_staff_account_active` |
| G05 | Un administrateur ne peut pas désactiver son propre compte. | `admin_set_staff_account_active` |

## Garde-fous ajoutés par le module B (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G06 | Le filtrage ne modifie aucun statut ni aucune candidature ; il retourne un indicateur de correspondance et le détail critère par critère. | `search_applications` |
| G07 | Une réponse absente ne correspond jamais à un critère. | `criterion_matches` |
| G08 | Au plus 20 critères par filtre et 50 filtres par offre. | `validate_filter_criteria`, `admin_save_offer_filter` |
| G09 | Un appelant sans gestion d'offres et sans dossier visible sur l'offre reçoit un résultat vide. | `search_applications` |
