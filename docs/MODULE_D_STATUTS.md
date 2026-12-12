# Module D : décisions administratives et gestion des statuts

Migration : `supabase/migrations/20261210090000_module_d_status_and_decisions.sql`
(additive ; aucune donnée supprimée ni convertie).

## 1. Statuts officiels (D01)

| Code | Libellé | Terminal |
|---|---|---|
| `draft` | Brouillon | non |
| `submitted` | Soumise | non |
| `under_review` | En cours d'examen | non |
| `admissible` | Admissible | non |
| `non_admissible` | Non admissible | **oui** |
| `shortlisted` | Présélectionné | non |
| `waitlisted` | Liste d'attente | non |
| `accepted` | Accepté | **oui** |
| `rejected` | Rejeté | **oui** |

Table `application_status_definitions`. `non_admissible` (recevabilité non
satisfaite) et `rejected` (admissible mais non retenu) ne se confondent jamais :
`rejected` n'est atteignable que depuis `admissible`, `shortlisted` ou `waitlisted`.

## 2. Matrice des transitions (source de vérité : `application_status_transitions`)

| De | Vers | Permission | Motif interne |
|---|---|---|---|
| draft | submitted | candidat, via `submit_application` (hors matrice) | — |
| submitted | under_review | `applications.review.manage` | facultatif |
| under_review | admissible | `applications.review.manage` | obligatoire |
| under_review | non_admissible | `applications.review.manage` | obligatoire |
| admissible | shortlisted | `applications.shortlist.manage` | obligatoire |
| admissible | waitlisted | `applications.decision.manage` | obligatoire |
| admissible | rejected | `applications.decision.manage` | obligatoire |
| shortlisted | waitlisted / accepted / rejected | `applications.decision.manage` | obligatoire |
| waitlisted | accepted / rejected | `applications.decision.manage` | obligatoire |

`submitted → shortlisted` est refusée, ainsi que tout chemin qui évite
`admissible` (testé par parcours récursif du graphe, test D02d).

## 3. Autorisations par rôle (D12 provisoire)

| Rôle | Instruire | Présélectionner | Liste d'attente / accepter / rejeter | Motifs internes |
|---|---|---|---|---|
| super_admin, recruitment_admin | oui | oui | oui | oui |
| evaluator, observer (affectés) | non | non | non | non (historique sans motif) |
| candidate | non (refus journalisé) | non | non | non (chronologie publique seulement) |

Un agent ne statue jamais sur sa propre candidature (`own_application`).
`applications.status.update` est conservée mais n'ouvre plus aucune transition.

## 4. Fonctionnement

`public.change_application_status(application, nouveau_statut, motif_interne,
message_public, statut_attendu, request_id, contexte)` :
verrou `FOR UPDATE` sur la candidature, rejeu idempotent par `request_id`,
contrôle du statut attendu (deux administrateurs), matrice, permission, motif,
puis, dans la même transaction : statut, historique, décision, audit,
notification candidat et tâches e-mail/SMS. Aucun appel réseau en base.

Les refus métier sont **retournés** `{ok:false, code, message}` et journalisés
(`application.status_change_refused`, outcome `denied`) ; ils ne sont pas levés,
sinon l'annulation de la transaction effacerait la trace. Un dossier invisible
pour l'appelant renvoie `not_found` sans journalisation (aucune fuite d'existence).

Garde-fous en base, indépendants de l'API : le déclencheur
`applications_status_workflow_guard` refuse tout changement hors fonction
dédiée ou hors matrice ; `UPDATE (status, status_message)` est retiré à
`authenticated` ; historiques et décisions sont immuables (UPDATE, DELETE,
TRUNCATE refusés, y compris pour le propriétaire) ; `changed_by`/`decided_by`
passent en `ON DELETE RESTRICT` (compte désactivé, jamais supprimé, cf. D10).

## 5. Routes API

| Route | Rôle |
|---|---|
| `POST /api/admin/applications/{id}/status` | changement générique (mise en examen…) |
| `POST /api/admin/applications/{id}/admissibility` | `decision` : `admissible` / `non_admissible` |
| `POST /api/admin/applications/{id}/decision` | `shortlisted`, `waitlisted`, `accepted`, `rejected` |
| `GET /api/admin/applications/{id}/status-history` | historique (motifs si droit) |
| `GET /api/admin/applications/{id}/decisions` | décisions (motifs si droit) |
| `GET /api/applications/{id}/status-history` | chronologie du candidat (publique) |
| `GET /api/admin/application-status/transitions` | nomenclature et matrice, droits de l'appelant |

Corps : `{ new_status | decision, internal_reason?, public_message?, expected_status?, request_id? }`
(champs inconnus refusés ; `Idempotency-Key` accepté à la place de `request_id`).
Réponses : 200 (dont rejeu), 400, 401, 403, 404, 409 (`stale_status`,
`already_in_status`, `request_id_conflict`), 422 (`transition_not_allowed`, `reason_required`).

## 6. Points à préciser (comportement sûr adopté, rien supposé)

1. `admissible → accepted` direct : **refusé** (acceptation après présélection ou liste d'attente).
2. `waitlisted → shortlisted` : **refusé** (comme avant le module D).
3. `admissible → rejected` : autorisé (rejeté après avoir été admissible).
4. Réexamen d'un `non_admissible` : **non implémenté** (D15 ouvert).
5. Motif interne obligatoire pour les six statuts de décision (le cahier ne l'exige explicitement que pour l'admissibilité).
6. Textes des messages `admissible` / `non_admissible` : provisoires (D28).
7. Module C : l'évaluation couvre désormais `under_review` **et** `admissible` (décision client, source unique `private.evaluation_open_statuses()`) ; en lecture seule dès `shortlisted`, `waitlisted`, `accepted`, `rejected` ; aucune évaluation pour `non_admissible`, `submitted`, `draft`. Voir `docs/MODULE_C_EVALUATION.md`.
8. Anciennes transitions supprimées par D01 : `submitted → rejected`, `under_review → shortlisted/waitlisted/accepted/rejected`.

## 7. Compatibilité modules C et F

Aucun résultat d'évaluation n'est exigé ni inventé : le module C n'ajoute aucune condition à la matrice des transitions ni à `change_application_status`. Aucune colonne `offer_version_id`
n'est supposée ; une décision enregistrée (immuable) ne dépend d'aucune version d'offre.

## 8. Tests

- `psql … -f supabase/tests/module_d_status_decisions.sql` (133 vérifications, transactionnel).
- `DATABASE_URL=… bash supabase/tests/module_d_concurrency.sh` (deux sessions réelles ; **valide ses données**, base locale jetable).
- `npm run test:unit` (inclut `lib/applications/status.test.ts`).
- Tests existants adaptés au nouveau chemin : module B (B08), module H (H02b : 16 modèles), baseline sécurité (S06/S07).
- Les colonnes `internal_reason` ne sont lisibles que via les fonctions (SELECT direct limité aux colonnes non internes) ; la fiche de dossier (module G) a reçu une liste de colonnes explicite.
