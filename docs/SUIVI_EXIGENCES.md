# Suivi des exigences backend

Grille de traçabilité REC-01 à REC-17 (cahier des charges §12).
Statuts : **terminé**, **partiel**, **manquant**, **attente décision client**,
**frontend** (reste à réaliser en phase interface).

Un module n'est « terminé » que si ses tests ont été exécutés avec succès.
Dernière mise à jour : validations locales des modules G, H et L le 10 décembre 2026 ; proposition F rédigée, décisions client en attente.

## Matrice REC

| ID | Fonctionnalité | Implémentation existante | Fichiers / migrations | Tests | Statut |
|---|---|---|---|---|---|
| REC-01 | Consulter une offre, télécharger l'avis PDF | API publique (liste, détail, téléchargement par lien signé de 60 s) ; frontend restant. | 002, 008, 015 | module M : `module_m_public_portal.sql` (à exécuter en local) | partiel (+ frontend) |
| REC-02 | Compte, vérification séparée e-mail/téléphone | Profil, rôle candidat, contrôle à la soumission (les deux coordonnées vérifiées, testé) ; état de vérification exposé par `GET /api/auth/status` ; inscription et codes gérés par Supabase Auth (délai de renvoi 60 s, validité 15 min). SMS : fournisseur non choisi (D08), aucun envoi réel prouvé. | 001, 003, 018 | module K : K05 ; sécurité : S01 | partiel (+ frontend ; SMS réel non prouvé) |
| REC-03 | Détection e-mail/téléphone déjà utilisé | Unicité garantie par `auth.users` et, désormais, par index uniques sur `profiles` ; route `POST /api/auth/contact-availability` (limitée par IP) pour orienter vers connexion/récupération. Compromis d'énumération : D27. | 018 | module K : K01, K04 | terminé côté base et API ; attente décision (D27) ; frontend |
| REC-04 | Soumission complète, reçu horodaté | Soumission et snapshots ; reçu automatique à référence unique, immuable, PDF à la demande. Frontend restant. | 003, 009, 016 | module E : `module_e_receipts.sql` (à exécuter en local) | partiel (+ frontend) |
| REC-05 | Candidature immuable après soumission | Trigger d'immutabilité ; le candidat ne change ni statut, ni snapshots, ni ne retire sa candidature ; un profil modifié ne change pas le snapshot. | 003 | sécurité : S03b, S04a–f | terminé (base de données) ; frontend à venir |
| REC-06 | Chevauchement bloqué côté serveur | Contrainte `EXCLUDE gist` ; un brouillon ne bloque pas ; périodes disjointes acceptées. | 003 | sécurité : S03c–g | terminé pour `[)` ; attente décision client (D02) |
| REC-07 | Hors période refusé | Brouillon refusé avant ouverture ; soumission refusée après clôture. | 003 | sécurité : S01b, S03a | terminé (base de données) |
| REC-08 | Consulter, télécharger, PDF consolidé | Accès aux dossiers selon affectation corrigé et testé (module A). Dossier PDF et téléchargement contrôlé des pièces (module E) ; HTTP restant à exercer. Module G : fiche dossier, prévisualisation et exports XLSX/PDF ; migration locale, tests SQL et tests unitaires réussis ; routes HTTP et concurrence réelle restant à vérifier. | 003, 007, 013, 20261209110000 | Module A : T05 ; module G : tests SQL et unitaires réussis, HTTP à tester ; module E : HTTP à tester | partiel |
| REC-09 | Notes et observations non visibles du candidat | RLS vérifiée : le candidat ne voit ni évaluations, ni notes, ni observations, ni décisions internes, ni historique interne. API de saisie, de révision et de consultation fournie par le module C (routes non exercées en HTTP). | 004, 007 | sécurité : S05, S06r–t | partiel (lecture protégée et saisie testées en SQL ; HTTP non testé) |
| REC-10 | Filtrage sans décision automatique | Filtres enregistrés par offre, critères ad hoc, 6 opérateurs, ET/OU, tri, pagination, recherche texte, résultats limités aux dossiers visibles de l'appelant, aucun statut modifié. | 014 | module B : 69 vérifications | terminé côté base et API ; attente décisions D17–D19 ; interface à venir |
| REC-11 | Statuts journalisés et notifiés | Module D : machine à états en base (matrice unique), changement atomique par `change_application_status`, historique et décisions immuables, motifs internes protégés, audit (succès et refus), notifications par canal (idempotentes). 7 routes API. | 20261210090000 | `module_d_status_decisions.sql` (133 vérifications), `module_d_concurrency.sh` (concurrence réelle, 8), `lib/applications/status.test.ts` ; routes HTTP non exercées | terminé côté base ; routes écrites, tsc/lint OK, non exercées en HTTP ; attente confirmation des points D01 ; frontend |
| REC-12 | Historique des notifications | Tentatives, accusés de réception, mode live/simulé, version du modèle ; API d'historique avec adresses masquées. Tests SQL du module H exécutés avec succès sur Supabase local ; SMS réel en attente de D08. | 006, 010, module H | Tests SQL locaux H01-H08 ; tests unitaires dans la suite globale 40/40 | partiel (attente D08 pour le SMS réel) |
| REC-13 | Permissions : accès refusé aux profils non autorisés | Contrôles des rôles sur les candidatures, évaluations, observations, décisions, journal, rôles et affectations testés. Permission d'export du module G et contrôles SQL validés ; routes HTTP à exercer. MFA configurable par rôle (module K, désactivée par défaut, D13). | 001, 007, 012, 013, 20261209110000 | Modules A et G : tests SQL réussis ; sécurité : S01-S10 ; HTTP G restant à tester | partiel |
| REC-14 | Actions sensibles dans le journal | Écritures sensibles, consultations et téléchargements de dossier, pièces, reçu et PDF, connexions du personnel, journal immuable. Le module G journalise désormais la consultation de fiche directement dans le RPC `get_application_detail` ; succès et refus testés par SQL. Routes HTTP restant à exercer. | 006, 012, 017, 20261209110000 | Module I : 51 vérifications ; module G : tests SQL réussis, dont audit RPC ; HTTP restant à tester | partiel |
| REC-15 | Sauvegarde restaurable | Sauvegarde des données et fichiers ; restauration réelle testée dans une pile Supabase locale distincte. Comparaison identique : 33 tables, séquences, RLS et 1 fichier Storage. Les 23 migrations ont été appliquées depuis le dépôt ; elles ne sont pas encore archivées dans chaque sauvegarde. | module L | `npm run test:unit` : 40 tests réussis ; `npm run backup` ; `npm run restore:test -- --backup backups/20261210T074017Z` | validé en local ; décisions de production D34 à D36 et archivage des migrations à traiter |
| REC-16 | Parcours de démonstration par le client | Dépend de l'interface. | — | — | frontend |
| REC-17 | Environnement de démonstration séparé | `.env.example`, `APP_ENV`, règles de séparation et liste de contrôle avant démonstration ; le projet Supabase de démonstration reste à créer. | module L | tests unitaires (`environment.test.ts`) | partiel (création de l'environnement à faire) |

## Modules

| Module | Contenu | État | Preuve |
|---|---|---|---|
| A | Affectations et gestion des agents | **Terminé côté base et API, tests SQL exécutés** (voir limites) | `supabase/tests/module_a_assignments.sql` |
| B | Filtrage | **Terminé côté base et API, tests SQL exécutés** (voir limites du module A) | `supabase/tests/module_b_filtering.sql` |
| M | Portail public (backend) | **Code écrit ; tests SQL exécutés par le développeur (déclaré) ; ré-exécutés le 2026-12-07 sur PostgreSQL 16 avec stubs : 38 vérifications OK. À relancer sur Supabase local si le résultat n'est pas conservé** | `supabase/tests/module_m_public_portal.sql` |
| C | Évaluation et notation | **Backend développé : migration, 12 méthodes HTTP sur 8 fichiers de routes, tests SQL (165), concurrence réelle (4 scénarios), unitaires (19). Évaluation ouverte à `under_review` et `admissible`. Routes non exercées en HTTP ; tests exécutés sur PostgreSQL 16 avec couche de compatibilité Supabase (pas Supabase local) ; build bloqué par Google Fonts hors ligne. D03, D04, D05 restent ouvertes.** | `supabase/tests/module_c_evaluation.sql`, `supabase/tests/module_c_concurrency.sh`, `lib/evaluations/evaluations.test.ts`, `docs/MODULE_C_EVALUATION.md` |
| D | Décisions et statuts | **Backend développé : migration, 7 routes, tests SQL (133), concurrence réelle (8), unitaires. Routes non exercées en HTTP ; tests exécutés sur PostgreSQL 16 avec couche de compatibilité Supabase (pas Supabase local) ; build bloqué par Google Fonts hors ligne. Points de transition à confirmer (D01).** | `supabase/tests/module_d_status_decisions.sql`, `supabase/tests/module_d_concurrency.sh`, `lib/applications/status.test.ts`, `docs/MODULE_D_STATUTS.md` |
| E | Reçus et PDF | **Code écrit ; génération PDF exécutée sur données fictives ; tests SQL exécutés par le développeur (déclaré) ; ré-exécutés le 2026-12-07 sur PostgreSQL 16 avec stubs : 32 vérifications OK** | `supabase/tests/module_e_receipts.sql` |
| F | Versionnement des offres | Diagnostic et proposition rédigés ; aucune migration avant validation de D14 et D37 à D39. | `docs/VERSIONNEMENT_OFFRES.md` |
| G | Consultation et exports | **Migration appliquée sur Supabase local ; tests SQL réussis ; tests unitaires inclus dans la suite 40/40 ; routes HTTP et concurrence réelle restant à vérifier.** | `supabase/tests/module_g_consultation_export.sql`, `lib/export/export.test.ts` |
| H | Notifications | **Tests SQL exécutés avec succès sur Supabase local ; tests unitaires réussis dans la suite 40/40 ; SMS réel en attente de D08.** | `supabase/tests/module_h_notifications.sql`, `lib/notifications/notifications.test.ts` |
| I | Audit | **Terminé côté base et API, tests SQL exécutés sur PostgreSQL 16 avec stubs (51 OK) ; à relancer sur Supabase local** (voir limites) | `supabase/tests/module_i_audit.sql` |
| J | Sécurité documentaire | **Terminé côté base et API ; tests SQL (25) et unitaires (12) exécutés sur PostgreSQL 16 avec stubs ; à relancer sur Supabase local** (voir détail) | `supabase/tests/module_j_document_security.sql`, `lib/documents/inspection.test.ts` |
| K | Authentification et récupération | **Terminé côté base et API ; tests SQL (59) et unitaires (3) exécutés sur PostgreSQL 16 avec stubs ; routes non exercées en HTTP ; à relancer sur Supabase local** (voir détail) | `supabase/tests/module_k_authentication.sql`, `lib/auth/auth-helpers.test.ts` |
| L | Sauvegarde et exploitation | **Sauvegarde et restauration réelles validées sur une pile Supabase locale distincte : 33 tables, séquences, RLS et 1 fichier Storage comparés, résultat identique. Archivage des migrations dans chaque sauvegarde et mise en place de la stratégie de production restant à traiter.** | `scripts/backup/`, `docs/EXPLOITATION.md`, `docs/MIGRATIONS.md`, `.env.example` |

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

## Module I : détail (journal d'audit)

### Ce qui a été fait

- Migration `20261207100000_audit_hardening.sql` (017) :
  colonnes `outcome` (`success` / `denied`) et `context` (adresse IP tronquée,
  user-agent) sur `audit_logs` ; triggers refusant `UPDATE`, `DELETE` et
  `TRUNCATE` (même pour le propriétaire des tables) ; retrait à
  `service_role` des droits d'écriture directe sur le journal ;
  `record_access_event` (consultations et téléchargements, succès et refus) ;
  `record_staff_login` ; `admin_list_audit_logs` (filtres acteur, action,
  entité, résultat, période, pagination).
- Bibliothèque `lib/api/audit.ts` (troncature de l'IP, contexte, inscription
  avant service de la ressource, échec = refus de servir).
- Routes branchées : `documents` (liste), `documents/{id}/download`,
  `receipt`, `receipt/pdf`, `dossier/pdf`.
- Nouvelles routes : `GET /api/admin/audit-logs`,
  `POST /api/admin/session/login-event`.

### Garde-fous ajoutés par le module I (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G21 | Le candidat qui consulte son propre dossier n'est pas journalisé ; seuls les comptes ayant un rôle du personnel le sont (accès autorisé **et** refusé, y compris compte désactivé). Un compte sans rôle du personnel ne peut donc pas remplir le journal. | `record_access_event` |
| G22 | L'acteur est toujours `auth.uid()` ; le contexte fourni par l'application est filtré (clés `ip` et `user_agent`, tronquées à 45 et 200 caractères). | `record_access_event`, `record_staff_login` |
| G23 | L'inscription précède la livraison : si le journal ne peut pas être écrit, la ressource n'est pas servie (500). | `lib/api/audit.ts` |
| G24 | Adresse IP conservée tronquée : IPv4 en /24, IPv6 en /48. | `lib/api/audit.ts` (D21) |
| G25 | Doublon de connexion du personnel ignoré pendant 60 secondes. | `record_staff_login` |
| G26 | Un compte possédant des entrées dans le journal ne peut pas être supprimé de `auth.users` (la clé étrangère `actor_id` tenterait un `UPDATE`, refusé) : on le désactive. | trigger `audit_logs_no_update_delete` (D10) |

### Limites

- Tests exécutés sur **PostgreSQL 16 avec stubs** `auth` et `storage`, comme
  les modules A, B, E et M ; à relancer sur Supabase local. Résultats du
  7 décembre 2026 : module I 51, sécurité de base 77, A 10, B 69, E 32, M 38
  vérifications OK. Les routes API ont passé `tsc` et `eslint` mais n'ont pas
  été appelées en HTTP.
- **Connexions du personnel** : Supabase Auth traite la connexion hors de ce
  backend. Aucune trace n'existe tant que le frontend n'appelle pas
  `POST /api/admin/session/login-event` après chaque connexion réussie.
  Les tentatives de connexion échouées ne sont pas tracées.
- **Consultation de la fiche dossier** : seules les routes `documents`,
  `receipt` et `dossier/pdf` sont tracées. Un frontend qui lirait la table
  `applications` directement (RLS) ne laisserait aucune trace : la lecture de
  la fiche devra passer par une route qui appelle `record_access_event('viewed')`
  (module G).
- **Contexte technique** : l'IP et le user-agent sont transmis par le serveur
  Next.js et restent indicatifs ; `x-forwarded-for` n'est fiable que derrière
  un proxy de confiance (Vercel). Un compte du personnel qui appellerait
  directement la fonction SQL avec sa propre session pourrait y fournir un
  contexte inexact pour **ses propres** entrées ; l'acteur, l'action,
  l'objet et la date ne sont pas falsifiables.
- Un superutilisateur de la base peut encore désactiver les triggers ou
  modifier les droits : l'immuabilité protège contre les rôles applicatifs,
  pas contre l'administrateur de la base. Sauvegardes et accès d'exploitation
  relèvent du module L et de D09.
- Exports : non journalisés tant que le module G n'existe pas.
- Aucune purge ni archivage du journal (D10 ouverte).

## Module J : détail et revue du 8 décembre 2026

### Contenu

- Migrations `20261207090000_module_j_document_security.sql` et
  `20261207110000_module_j_storage_policy_fix.sql` : table
  `application_document_checks` (statut, SHA-256, identifiant et ETag de
  l'objet Storage vérifié), fonctions `get_document_storage_info` et
  `record_document_verification` réservées à `service_role`, soumission
  refusée si une pièce n'est pas vérifiée ou a été remplacée, plafond de
  30 objets par brouillon, lecture et nettoyage par le candidat de ses
  propres fichiers, lecture publique de Storage alignée sur le portail,
  contrôle du nom de fichier d'origine.
- Route `POST /api/applications/{id}/documents/{docId}/verify` et
  `lib/documents/inspection.ts` (signature binaire, structure PDF/JPEG/PNG,
  contenu actif PDF, dimensions d'image, SHA-256).

### Défauts trouvés à la revue et corrigés

| # | Défaut | Correction |
|---|---|---|
| J-R1 | Le contrôle de contenu actif des PDF cherchait `/JS`, `/AA`, etc. dans les **octets bruts**, flux compressés compris : 8 PDF légitimes sur 10 contenant 4 Mo de données binaires (cas d'un scan) étaient refusés à tort. | Analyse des seuls dictionnaires et tableaux de la structure PDF (flux compris, y compris les flux d'objets compressés) ; contrôle brut secondaire hors corps de flux. |
| J-R2 | `/OpenAction` et `/AA` étaient refusés même bénins (aller à une page), alors qu'ils sont courants (LaTeX, Acrobat). | Refus selon le type d'action (`/S` : JavaScript, Launch, ImportData, SubmitForm, GoToR, GoToE, Rendition, RichMediaExecute, Movie, Sound), les clés `JS`, `JavaScript`, `Launch`, `EmbeddedFiles`, `EF`, `RichMedia`, `XFA`, et les sous-types `FileAttachment`, `RichMedia`, `Screen`. |
| J-R3 | En-tête `%PDF-` accepté n'importe où dans les 1024 premiers octets : fichiers polyglottes possibles (script ou archive suivie d'un PDF). | En-tête exigé au premier octet. |
| J-R4 | `pdf-lib` lit `data.buffer` sans tenir compte de `byteOffset` : un `Buffer` issu du pool Node pouvait faire rejeter ou mal lire une image valide. | Copie dans un `Uint8Array` dont le tampon démarre à 0 avant `embedJpg` / `embedPng`. |
| J-R5 | JPEG valides avec octets nuls après l'EOI rejetés. | Remplissage nul final toléré (1 Kio au plus) ; toute autre donnée après l'EOI reste refusée. |
| J-R6 | Un PDF protégé par mot de passe était signalé comme « structure invalide ». | Code de refus `pdf_encrypted`. |
| J-R7 | Aucun code de refus renvoyé au frontend. | La réponse 422 contient `reason` (code non sensible). |
| J-R8 | Appels répétés : chaque appel retéléchargeait et analysait le fichier (coût CPU). | Réponse immédiate si le fichier est déjà vérifié et inchangé (même objet, même ETag). |
| J-R9 | Test SQL J07a : comptage d'objets erroné (30 réels pour 29 attendus), ce qui rendait la suite J07 incohérente. | 26 objets orphelins au lieu de 27. |
| J-R10 | Aucun test automatique de l'inspection. | `npm run test:unit` : 12 tests (PDF de scan, JavaScript direct et en flux d'objets, Launch, polyglotte, PNG CRC/bombe, JPEG réel, etc.). |

### Garde-fous (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G27 | Un dossier ne peut pas être soumis si une pièce n'a pas été vérifiée par le serveur, ou si son fichier a changé depuis (identifiant ou ETag Storage). | trigger de soumission (018) |
| G28 | Le résultat de vérification n'est écrit que par le serveur (`service_role`), après lecture des octets ; le navigateur n'envoie ni fichier ni résultat. | `record_document_verification` |
| G29 | Contenu actif ou embarqué refusé dans les PDF ; image au-delà de 20 mégapixels refusée. | `lib/documents/inspection.ts` |
| G30 | Plafond provisoire de 30 objets par brouillon (D07). | `private.draft_upload_allowed` |
| G31 | La lecture publique directe de Storage suit la règle du portail : offre publiée **et ouverte** (D20). | `offer_storage_public_read` |

### Limites et points restants

- **Aucun antivirus** : le contrôle est structurel (D23). Un fichier peut
  être structurellement valide et malveillant.
- **Fichiers déjà soumis avant le module J** : ils n'ont pas de contrôle
  de contenu (la règle ne s'applique qu'aux nouvelles soumissions).
- **Orphelins** : les objets Storage sans ligne `application_documents`
  restent ; le candidat peut les supprimer, mais aucune purge automatique
  n'existe (module L).
- **Parcours d'envoi** : le frontend doit appeler la route `verify` après
  chaque dépôt ; sans appel, le candidat ne pourra pas soumettre.
- **Nombre de pages PDF** : non plafonné (D07).
- **Téléchargement par lien signé de 60 secondes** : le chemin Storage
  figure dans l'URL, visible de la seule personne autorisée ; un
  téléchargement en flux par le serveur le masquerait (non fait).
- **Build** : `npm run build` n'a pas pu être exécuté dans l'environnement
  de revue (accès à Google Fonts impossible) ; `tsc` et `eslint` passent.

## Module K : détail

### Ce qui a été fait

- Migration `20261208090000_module_k_authentication.sql` (018) : index uniques
  sur `profiles` (e-mail insensible à la casse, téléphone) ; table
  `auth_attempts` et fonctions `auth_throttle_begin / release / purge`,
  `auth_record_throttled` (service_role seul) ; `check_contact_availability`
  (service_role seul) ; table `mfa_policy` (aucune exigence par défaut),
  `private.session_aal()`, `has_permission` qui tient compte de la politique,
  `admin_set_mfa_requirement` ; `my_account_status`.
- API : `POST /api/auth/login`, `logout`, `recovery`, `password`,
  `contact-availability`, `GET /api/auth/status`,
  `GET|PUT /api/admin/security/mfa-policy`.
- Configuration locale (`supabase/config.jsonc`) : mot de passe 10 caractères
  avec minuscule, majuscule, chiffre ; délai de renvoi 60 s ; validité des codes
  e-mail 15 min ; limites par IP resserrées ; MFA TOTP activée (enrôlement et
  vérification).

### Parcours (qui fait quoi)

| Étape | Mécanisme |
|---|---|
| Contrôle « déjà utilisé » | `POST /api/auth/contact-availability`, puis inscription |
| Inscription | `supabase.auth.signUp` côté client (Supabase Auth ; profil et rôle candidat créés par le déclencheur, aucun rôle administratif) |
| Vérification e-mail | lien/code Supabase → `/auth/callback` |
| Vérification téléphone | `updateUser({ phone })` puis `verifyOtp({ type: 'phone_change' })` côté client ; fournisseur SMS à choisir (D08) |
| Connexion | `POST /api/auth/login` (limitation, journal du personnel, indicateur `mfa_required`) |
| Récupération | `POST /api/auth/recovery` → lien → `/auth/callback?next=/reinitialiser-mot-de-passe` → `POST /api/auth/password` |
| Déconnexion | `POST /api/auth/logout` (`local`, `global`, `others`) |
| MFA du personnel | enrôlement et vérification TOTP via `supabase.auth.mfa.*` ; exigence par rôle via `mfa-policy` |

### Variables d'environnement à ajouter

`AUTH_THROTTLE_SECRET` (32 caractères au moins, secret serveur, jamais dans Git) ;
`NEXT_PUBLIC_SITE_URL` (facultative, adresse publique pour les liens de récupération).
Les pages `/connexion`, `/verification-telephone` et `/reinitialiser-mot-de-passe`
relèvent du frontend.

### Limites

- Tests SQL exécutés sur PostgreSQL 16 avec stubs, pas sur Supabase local ;
  les routes ont passé `tsc` et `eslint` mais n'ont **pas été appelées en HTTP**.
- La limitation applicative ne couvre que les connexions faites via
  `/api/auth/login`. Un client qui appelle directement l'API Supabase Auth
  n'est limité que par les plafonds de Supabase (par IP). Pour fermer ce
  contournement, le frontend ne doit utiliser que la route.
- Les tentatives de code (e-mail/SMS) et leur expiration sont gérées par
  Supabase Auth ; seul le plafond de vérifications par IP est configurable.
  Pas de compteur applicatif par code.
- La configuration est celle du **projet local**. Le projet Supabase distant
  doit recevoir les mêmes réglages (tableau de bord ou push de configuration),
  ce qui n'a pas été fait sans autorisation.
- L'envoi de SMS n'est pas prouvé (fournisseur factice dans la configuration).
- La MFA n'est exigée pour aucun rôle tant que D13 n'est pas tranchée. Si elle
  est exigée, un membre du personnel sans second facteur enrôlé n'a plus aucun
  droit : prévoir une procédure de récupération (D13).
- Les tentatives de connexion échouées ne sont pas inscrites une par une dans
  le journal (seuls les blocages le sont) ; la déconnexion n'est pas journalisée.
- Aucun CAPTCHA (D27).


## Module G : détail (consultation, recherche et export)

### Ce qui a été intégré au code

- Migration `20261209110000_module_g_consultation_export.sql` :
  permission `applications.export`, fonction `get_application_detail`,
  journalisation de la prévisualisation, autorisation et journalisation
  des exports.
- Routes :
  `GET /api/admin/applications/{id}` (fiche),
  `GET /api/applications/{id}/documents/{docId}/preview` (prévisualisation),
  `POST /api/admin/offers/{offerId}/applications/export` (XLSX ou PDF).
- La recherche et le filtrage réutilisent le module B, avec une validation
  partagée dans `lib/api/application-search.ts`.
- Générateurs XLSX et PDF ajoutés dans `lib/export/`.

### Points de sécurité à corriger avant validation

- **G34 — journalisation de la fiche :** le RPC
  `get_application_detail` appelle maintenant `record_access_event` avant
  la lecture. Les refus sont retournés comme résultat normal afin de ne pas
  annuler l'entrée d'audit. La route convertit ce résultat en HTTP 403.
  Tests SQL à exécuter.
- **G38 — plafond d'exports :** le contrôle final est maintenant effectué
  dans `record_application_export`, avec verrou transactionnel par utilisateur
  et inscription horodatée dans la même transaction. Le test direct du plafond
  est ajouté ; un test de concurrence reste à effectuer.
- **PDF :** les colonnes totalisent maintenant 760 points, sous la
  largeur utile d'environ 770 points sur A4 paysage. Le générateur vérifie
  aussi cette limite ; le rendu reste à contrôler.

### Limites et validations restantes

- Export synchrone, plafonné à 2 000 lignes selon la décision provisoire D31.
- Pas de CSV.
- Les exports ne contiennent ni e-mail ni téléphone (D32).
- Prévisualisation limitée aux PDF, JPEG et PNG vérifiés, avec lien
  temporaire de 60 secondes (D33).
- La migration SQL, les tests SQL, les tests unitaires et les routes HTTP
  doivent être exécutés et vérifiés sur l'environnement local.
- Le module G ne sera considéré comme terminé qu'après correction des
  points de sécurité ci-dessus et validation des tests.
