# Module C : évaluation et notation (backend)

Backend uniquement : aucun frontend n'est développé tant que le backend n'est pas validé.
Migration : `supabase/migrations/20261211090000_module_c_evaluation.sql` (additive).

**Le module C ne change jamais un statut et n'enregistre aucune décision.** Les notes sont
une aide ; la décision reste humaine (cahier §5.6 et §6.5). Aucun seuil, aucune
présélection calculée, aucune condition d'évaluation dans `application_status_transitions`
ni dans `change_application_status`.

## 1. Fenêtre d'évaluation (décision client, source unique)

| Statut de la candidature | Évaluation (création, modification, révision) |
|---|---|
| `under_review` | **autorisée** |
| `admissible` | **autorisée** |
| `draft`, `submitted`, `non_admissible` | refusée |
| `shortlisted`, `waitlisted`, `accepted`, `rejected` | **lecture seule** pour tous ; évaluations conservées intégralement |

La liste est portée par **une seule fonction** : `private.evaluation_open_statuses()`.
Tout en dérive : `private.can_evaluate_application`, `private.can_evaluate_offer`, les
déclencheurs de validation, les politiques RLS et les fonctions du module. Une candidature
qui passe de `under_review` à `admissible` conserve ses évaluations (rien n'est recréé).
Pour changer la fenêtre, on ne modifie que cette fonction.

Dans toute la base, seules trois fonctions citent encore `under_review` : la source unique,
les notifications de statut et la recherche du module B (sans rapport avec l'évaluation) ;
le test `C01b` le vérifie.

## 2. Modèle de données

Réutilisé (module existant) : `evaluation_criteria`, `evaluations`, `evaluation_scores`,
`internal_comments` (observations internes), `applications.evaluation_criteria_snapshot`
(grille figée à la soumission), vue `evaluation_results` (conservée, brute).

Ajouté :

| Objet | Rôle |
|---|---|
| `evaluation_criteria.is_active` | désactivation d'un critère ; seuls les critères actifs sont figés sur une candidature |
| `evaluations.revision_no` | numéro de révision (1, 2, …), géré par la base |
| `evaluation_revisions` | **historique immuable** : un instantané (notes, appréciations, total) à CHAQUE soumission ; aucune lecture ni écriture directe |
| `evaluation_requests` | idempotence des demandes (`request_id`) ; aucun accès direct |
| `private.evaluation_open_statuses()`, `private.is_evaluation_window_open()` | source unique de la fenêtre |
| `private.eval_*` | audit, refus retournés, rejeu, vérifications communes d'écriture |

Les évaluations déjà soumises avant la migration reçoivent leur révision 1 (rétro-remplissage,
aucune donnée modifiée).

Fonctions existantes **patchées** (définition réelle extraite par `pg_get_functiondef`) :
`can_evaluate_application` (fenêtre + pas d'auto-évaluation), `can_evaluate_offer` (fenêtre),
`validate_evaluation` (réouverture contrôlée), `validate_evaluation_score` (critère et
barème pris dans la **grille figée** de la candidature), `snapshot_application_evaluation_criteria`
(critères actifs seulement). Les politiques de lecture de `evaluations` et `evaluation_scores`
sont remplacées : auteur **ou** permission `evaluations.compare`.

## 3. Comportement

- **Une note par critère** (0 ≤ note ≤ maximum du critère, deux décimales au plus) et une
  appréciation interne par critère et générale. Contrôle sur la grille figée : un changement
  ultérieur de la grille de l'offre n'a aucun effet rétroactif.
- **Brouillon puis soumission.** La soumission exige toutes les notes (refus `incomplete`,
  sans écriture partielle).
- **Révision** : `POST …/evaluation/reopen` rouvre l'évaluation soumise (révision n+1) tant
  que la fenêtre est ouverte ; la version soumise reste dans `evaluation_revisions`. Aucun
  écrasement silencieux. Après sortie de fenêtre : plus de saisie ni de réouverture.
- **Verrous** : la candidature est verrouillée `FOR SHARE` pendant la saisie ; un changement
  de statut concurrent (`FOR UPDATE`) attend, puis la saisie voit le nouveau statut et est
  refusée (`window_closed`). Création d'évaluation idempotente (`ON CONFLICT`), ligne
  d'évaluation verrouillée `FOR UPDATE`.
- **Idempotence** : `request_id` (corps) ou en-tête `Idempotency-Key`. Même identifiant et même
  contenu = même réponse (`replayed: true`) ; même identifiant, contenu différent = 409.
  Sans identifiant, une seconde soumission est refusée explicitement (`evaluation_submitted`).
- **Auto-évaluation** : un agent ne note, ne commente ni ne consulte jamais les évaluations de
  sa propre candidature.
- **Refus** : retournés (`{ok:false, code, message}`) et journalisés `outcome = 'denied'` ;
  erreurs de forme et d'authentification levées. Un dossier non accessible renvoie le **même
  404** qu'un dossier inexistant.
- Aucun appel réseau dans une transaction.

## 4. Routes API (`app/api/admin/…`)

| Route | Fonction SQL | Droit |
|---|---|---|
| `GET …/applications/{id}/evaluation` | `get_my_evaluation` | ma propre évaluation, grille figée, état de la fenêtre |
| `PUT …/applications/{id}/evaluation` | `save_evaluation` | évaluateur affecté ou administrateur (`applications.evaluate`) |
| `POST …/applications/{id}/evaluation/reopen` | `reopen_evaluation` | idem |
| `GET …/applications/{id}/evaluation-history` | `list_evaluation_revisions` | mes révisions ; toutes avec `evaluations.compare` |
| `GET …/applications/{id}/evaluations` | `get_application_evaluations` | `evaluations.compare` |
| `GET …/offers/{id}/evaluation-results?limit=&offset=` | `list_offer_evaluation_results` | `evaluations.compare` |
| `GET/POST …/offers/{id}/evaluation-criteria` | `list_/save_evaluation_criterion` | lecture : évaluateurs de l'offre ; écriture : `offers.manage` |
| `PATCH/DELETE …/offers/{id}/evaluation-criteria/{criterionId}` | `save_/delete_evaluation_criterion` | `offers.manage` |
| `GET/POST …/applications/{id}/observations` | `list_/add_application_observation` | lecture : relecteurs du dossier ; écriture : `applications.comment` |

Corps JSON stricts (champs inconnus refusés). Codes : 200 ; 201 (création de critère) ;
400 (forme) ; 401 ; 403 (`forbidden`, `own_application`) ; 404 (`not_found`,
`evaluation_not_found`) ; 409 (`window_closed`, `evaluation_submitted`, `stale_revision`,
`request_id_conflict`, `criteria_locked`, `duplicate_key`, `criterion_in_use`) ;
422 (`score_out_of_range`, `unknown_criterion`, `incomplete`).

Logique pure et testable : `lib/evaluations/evaluations.ts` ; enveloppe serveur :
`lib/evaluations/evaluation-routes.ts`.

## 5. Autorisations par rôle (D12 provisoire)

| Action | Super admin / Admin recrutement | Évaluateur affecté | Évaluateur non affecté | Observateur affecté | Candidat | Anonyme |
|---|---|---|---|---|---|---|
| Saisir / réviser sa note (fenêtre ouverte) | oui (accès global) | oui | 404 | 403 | 404 | refusé |
| Lire sa propre évaluation | oui | oui | 404 | dossier visible, aucune évaluation | 404 | refusé |
| Lire les évaluations des autres / comparatif | **oui** (`evaluations.compare`) | non (403) | 404 | non (403) | 404 | refusé |
| Gérer la grille (avant verrou) | oui (`offers.manage`) | non | non | non | non | refusé |
| Observations : lire | oui | oui | 404 | oui | 404 | refusé |
| Observations : écrire | oui | oui | 404 | non | 404 | refusé |

`evaluations.compare` (nouvelle) est attribuée au super administrateur et à l'administrateur
recrutement seulement (moindre privilège). Un évaluateur ne voit jamais les notes d'un autre
évaluateur du même dossier (pas d'ancrage).

## 6. Résultats : bruts, explicables, sans classement

- Par candidature : notes par critère et par évaluateur (**dernière version soumise**), total par
  évaluateur, nombre d'évaluateurs, écarts par critère, brouillons en cours (nombre seul).
- Par offre : tableau paginé (totaux par évaluateur, écart), **trié par ancienneté de la
  candidature, jamais par note**, sans appréciations.
- Chaque réponse porte un bloc `method` qui rappelle que ces résultats sont bruts.
- La **moyenne des totaux** est fournie uniquement comme indicateur **PROVISOIRE** (D04),
  calculée à la lecture, jamais stockée, jamais présentée comme note finale officielle.
- Aucun minimum ni maximum d'évaluateurs n'est imposé (D05) : un dossier évalué par un seul
  évaluateur est affiché tel quel.
- Une évaluation rouverte et non encore resoumise reste comptée avec sa dernière version soumise.
- La vue historique `evaluation_results` est conservée telle quelle (non utilisée par les
  nouvelles routes).

## 7. Grille d'évaluation et D37

Verrous cumulés : (1) existant : critères modifiables uniquement quand l'offre est en
`draft` ; (2) ajouté : refus dès qu'une candidature non brouillon existe pour l'offre.
Le verrou (1), plus strict que D37 (« modifiable jusqu'à la première candidature soumise »),
est **conservé** ; son assouplissement relève du module F (non développé). La copie figée de la
grille sur la candidature est immuable ; une évaluation enregistrée n'est jamais réécrite
rétroactivement. Les modifications de grille sont journalisées par le mécanisme existant
(`offer.evaluation_criteria.*`) ; les refus par `evaluation.criterion_refused`.

## 8. Audit (module I)

Mécanismes existants uniquement. Actions : `evaluation.draft_saved`, `evaluation.submitted`
(déclencheur existant), `evaluation.revision_submitted`, `evaluation.reopened`,
`evaluation.comparison_viewed`, `evaluation.offer_results_viewed`, `evaluation.history_viewed`,
`application.internal_comment_created` (existant) ; refus (`outcome = 'denied'`) :
`evaluation.save_refused`, `.reopen_refused`, `.comparison_refused`, `.offer_results_refused`,
`.criterion_refused`, `.read_refused`, `.history_refused`, `.criteria_read_refused`,
`.request_refused`, `observation.create_refused`, `observation.read_refused`.
Le journal ne contient **jamais** le texte des appréciations ni des observations (identifiants
et codes seulement) ; testé.

## 9. Points à préciser (rien n'est tranché par supposition)

1. **D03** : critères types, barèmes, règles de validation : OUVERT. Mécanisme générique en place.
2. **D04** : méthode de calcul : PROVISOIRE (somme brute par évaluateur ; moyenne indicative).
3. **D05** : nombre d'évaluateurs, règle en cas de désaccord : OUVERT ; aucune contrainte.
4. **D12** : `evaluations.compare` réservée aux administrateurs : provisoire.
5. Les résultats ne conditionnent aucune transition de statut.
6. Les notifications ne portent jamais de note, d'appréciation ni d'observation (testé).
7. Intégration avec le module B (filtrage) : **non faite**, pas naturelle sans classement ;
   aucune modification du module B.

## 10. Tests

- SQL : `supabase/tests/module_c_evaluation.sql` (165 vérifications, transactionnel, annulé).
- Concurrence réelle : `supabase/tests/module_c_concurrency.sh` (valide ses données ; base
  locale jetable uniquement).
- Unitaires : `lib/evaluations/evaluations.test.ts` (19 tests, client **simulé**, pas HTTP).
