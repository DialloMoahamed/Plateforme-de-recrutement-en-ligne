# Suivi des exigences backend

Grille de traçabilité REC-01 à REC-17 (cahier des charges §12).
Statuts : **terminé**, **partiel**, **manquant**, **attente décision client**,
**frontend** (reste à réaliser en phase interface).

Un module n'est « terminé » que si ses tests ont été exécutés avec succès.
Dernière mise à jour : module A.

## Matrice REC

| ID | Fonctionnalité | Implémentation existante | Fichiers / migrations | Tests | Statut |
|---|---|---|---|---|---|
| REC-01 | Consulter une offre, télécharger l'avis PDF | API publique (liste, détail, téléchargement par lien signé de 60 s) ; frontend restant. | 002, 008, 015 | module M : `module_m_public_portal.sql` (à exécuter en local) | partiel (+ frontend) |
| REC-02 | Compte, vérification séparée e-mail/téléphone | Profil, rôle candidat, contrôle à la soumission. | 001, 003 | manuel (local) | partiel (+ frontend) |
| REC-03 | Détection e-mail/téléphone déjà utilisé | À vérifier (module K). | — | aucun | partiel |
| REC-04 | Soumission complète, reçu horodaté | Soumission et snapshots ; reçu automatique à référence unique, immuable, PDF à la demande. Frontend restant. | 003, 009, 016 | module E : `module_e_receipts.sql` (à exécuter en local) | partiel (+ frontend) |
| REC-05 | Candidature immuable après soumission | Trigger d'immutabilité ; le candidat ne change ni statut, ni snapshots, ni ne retire sa candidature ; un profil modifié ne change pas le snapshot. | 003 | sécurité : S03b, S04a–f | terminé (base de données) ; frontend à venir |
| REC-06 | Chevauchement bloqué côté serveur | Contrainte `EXCLUDE gist` ; un brouillon ne bloque pas ; périodes disjointes acceptées. | 003 | sécurité : S03c–g | terminé pour `[)` ; attente décision client (D02) |
| REC-07 | Hors période refusé | Brouillon refusé avant ouverture ; soumission refusée après clôture. | 003 | sécurité : S01b, S03a | terminé (base de données) |
| REC-08 | Consulter, télécharger, PDF consolidé | **Accès aux dossiers selon l'affectation corrigé et testé (module A).** Dossier PDF consolidé et téléchargement contrôlé des pièces ajoutés (module E, non testés en HTTP) ; prévisualisation, export et audit des consultations restent à faire. | 003, 007, 013 | module A : T05 | partiel |
| REC-09 | Notes et observations non visibles du candidat | RLS vérifiée : le candidat ne voit ni évaluations, ni notes, ni observations, ni décisions internes, ni historique interne. API de saisie absente (module C). | 004, 007 | sécurité : S05, S06r–t | partiel (lecture protégée testée) |
| REC-10 | Filtrage sans décision automatique | Filtres enregistrés par offre, critères ad hoc, 6 opérateurs, ET/OU, tri, pagination, recherche texte, résultats limités aux dossiers visibles de l'appelant, aucun statut modifié. | 014 | module B : 69 vérifications | terminé côté base et API ; attente décisions D17–D19 ; interface à venir |
| REC-11 | Statuts journalisés et notifiés | Historique et file de notifications. | 003, 006 | manuel | attente décision client (D01) |
| REC-12 | Historique des notifications | Tentatives enregistrées. | 006, 010 | manuel | partiel |
| REC-13 | Permissions : accès refusé aux profils non autorisés | Candidat, évaluateur affecté / non affecté, observateur, administrateur, super administrateur et anonyme testés sur candidatures, évaluations, observations, décisions, journal, rôles, affectations. Reste : fichiers Storage, exports, PDF. | 001, 007, 012, 013 | module A : T01–T10 ; sécurité : S01–S10 | partiel |
| REC-14 | Actions sensibles dans le journal | Offres, statuts, rôles, observations, évaluations, **affectations (activation/désactivation distinctes), comptes du personnel**. Pas de lectures ni d'exports. | 006, 012 | module A : T06, T08 | partiel |
| REC-15 | Sauvegarde restaurable | Absent (module L). | — | — | manquant |
| REC-16 | Parcours de démonstration par le client | Dépend de l'interface. | — | — | frontend |
| REC-17 | Environnement de démonstration séparé | Pas de procédure ni de `.env.example`. | — | — | manquant |

## Modules

| Module | Contenu | État | Preuve |
|---|---|---|---|
| A | Affectations et gestion des agents | **Terminé côté base et API, tests SQL exécutés** (voir limites) | `supabase/tests/module_a_assignments.sql` |
| B | Filtrage | **Terminé côté base et API, tests SQL exécutés** (voir limites du module A) | `supabase/tests/module_b_filtering.sql` |
| M | Portail public (backend) | **Code écrit, tests SQL non encore exécutés sur Supabase local** | `supabase/tests/module_m_public_portal.sql` |
| C | Évaluation et notation | à faire (attente D03, D04, D05) | — |
| D | Décisions et statuts | à faire (attente D01) | — |
| E | Reçus et PDF | **Code écrit ; génération PDF exécutée sur données fictives ; tests SQL non encore exécutés sur Supabase local** | `supabase/tests/module_e_receipts.sql` |
| F | Versionnement des offres | à faire (attente D14) | — |
| G | Consultation et exports | à faire | — |
| H | Notifications | à faire (attente D08) | — |
| I | Audit | à faire | — |
| J | Sécurité documentaire | à faire | — |
| K | Authentification | à faire | — |
| L | Sauvegarde et exploitation | à faire | — |

## Tests de sécurité des migrations 001 à 013

`supabase/tests/security_baseline_001_011.sql` : 77 vérifications (groupes S01 à S10),
parcours réel brouillon, soumission, examen, évaluation, décision. Non couverts :
bucket Storage, avis PDF, pièces justificatives, notifications, parcours OTP.

## Module A : détail

### Ce qui a été fait

- Migration `20261205150000_assignment_and_staff_management.sql` (012) :
  table `staff_account_status`, `has_permission` qui coupe les droits d'un compte
  désactivé, colonnes de traçabilité sur les affectations, retrait des écritures
  directes, journal d'audit distinguant création / désactivation / réactivation,
  désactivation automatique des affectations au retrait d'un rôle, fonctions
  `admin_assign_application`, `admin_set_assignment_active`,
  `admin_set_staff_account_active`, `admin_list_staff`,
  `admin_list_application_assignments`, `admin_assignment_consistency_report`.
- Migration `20261205150100_fix_assigned_application_read_policy.sql` (013) :
  correction d'un défaut de la migration 011.
- API : `app/api/admin/staff`, `app/api/admin/staff/[userId]/status`,
  `app/api/admin/applications/[applicationId]/assignments`,
  `app/api/admin/assignments/[assignmentId]`,
  `app/api/admin/assignments/consistency`.

### Défaut corrigé (migration 011)

La politique `applications_read_owner_or_authorized` comparait
`aa.application_id = id`. Dans la sous-requête, `id` désignait
`application_assignments.id` : la condition était toujours fausse et aucun
évaluateur ni observateur affecté ne pouvait lire un dossier. Détecté par le
test T05. Corrigé en `applications.id`.

### Limites

- Les tests SQL (`module_a_assignments.sql`, `security_baseline_001_011.sql`) ont été exécutés sur un **PostgreSQL 16 avec des stubs** des
  schémas `auth` et `storage`, pas sur Supabase local. À relancer sur votre
  base Supabase locale avant de considérer le module comme validé.
- Les routes API ont passé `tsc` et `eslint` mais **n'ont pas été appelées en
  HTTP** (pas de Supabase dans l'environnement de développement de l'assistant).
- Le blocage de connexion côté Supabase Auth (`ban_duration`) n'est pas testé.
- La désactivation d'un compte coupe immédiatement les permissions en base. Un
  jeton déjà émis reste valide jusqu'à son expiration mais n'ouvre plus aucun
  droit.
