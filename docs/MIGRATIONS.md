# Migrations Supabase

Fichiers dans `supabase/migrations/`, appliqués dans l'ordre de leur horodatage. Ne jamais modifier une migration déjà appliquée.

| N° | Fichier | Responsabilité |
|---|---|---|
| 1 | `20261205071318_initial_identity_and_access` | Profils, rôles, permissions, synchronisation avec Supabase Auth, RLS de base |
| 2 | `20261205084400_recruitment_offers` | Offres, documents d'offre, pièces exigées, champs, critères, bucket des avis |
| 3 | `20261205091046_applications_and_assignments` | Candidatures, pièces, réponses, snapshots, soumission, bucket privé des candidatures |
| 4 | `20261205093906_evaluation_and_decisions` | Grilles, évaluations, notes, décisions |
| 5 | `20261205095008_tighten_internal_history_access` | Protection des historiques internes |
| 6 | `20261205095358_notifications_and_audit_logs` | File de notifications, tentatives, journal d'audit initial |
| 7 | `20261205114737_access_management_hardening` | Renforcement de la gestion des accès |
| 8 | `20261205120329_offer_lifecycle_integrity` | Intégrité et cycle de vie des offres |
| 9 | `20261205120910_application_submission_integrity` | Validation renforcée des candidatures et formulaires |
| 10 | `20261205121718_notification_queue_reliability` | Réservation, reprise et finalisation fiables des notifications |
| 11 | `20261205130921_applications_returning_visibility` | Visibilité des candidatures (correction) |
| 12 | `20261205150000_assignment_and_staff_management` | Module A : affectations et comptes du personnel |
| 13 | `20261205150100_fix_assigned_application_read_policy` | Lecture des dossiers attribués (correction) |
| 14 | `20261205160000_application_filtering` | Module B : filtres de candidatures |
| 15 | `20261206090000_public_offers_portal` | Module M : fonctions du portail public |
| 16 | `20261206100000_application_receipts` | Module E : reçus de soumission, pièces du dossier |
| 17 | `20261207090000_module_j_document_security` | Module J : contrôle du contenu des pièces |
| 18 | `20261207100000_audit_hardening` | Module I : journal d'audit immuable, événements d'accès |
| 19 | `20261207110000_module_j_storage_policy_fix` | Module J : politiques Storage (correction) |
| 20 | `20261208090000_module_k_authentication` | Module K : authentification, limitation des tentatives, MFA |
| 21 | `20261209090000_module_h_notifications` | Module H : modèles versionnés, envois simulés, accusés, issue inconnue |
| 22 | `20261209100000_module_h_bounce_fix` | Module H : rebond après envoi (correction) |
| 23 | `20261209110000_module_g_consultation_export` | Module G : fiche de dossier, droit d'export, journalisation |
| 24 | `20261210090000_module_d_status_and_decisions` | Module D : statuts officiels, matrice de transitions, décisions, historiques immuables, changement de statut atomique |
| 25 | `20261211090000_module_c_evaluation` | Module C : fenêtre d'évaluation (`under_review` + `admissible`), révisions immuables, idempotence, consultation comparative, grille verrouillée, observations |

## Procédure

1. Créer le fichier avec l'horodatage courant (`npx supabase migration new <nom>`), SQL additif uniquement.
2. `npx supabase migration up` en local.
3. Tests du module (`psql … -f supabase/tests/<module>.sql`, deux fois pour l'idempotence), puis `npx supabase db lint --fail-on error` et `npx supabase db advisors --type security --level warn`.
4. Mettre à jour `docs/SUIVI_EXIGENCES.md` et `docs/DECISIONS_CLIENT.md`.
5. Vers un environnement hébergé : sauvegarde (`npm run backup`), puis `npx supabase db push --linked` **avec autorisation explicite**. Contrôle : `npx supabase migration list --linked`.

## Points d'attention pour la sauvegarde

- Toute nouvelle séquence ou table du schéma `private` est incluse dans les sauvegardes (schémas `public`, `auth`, `private`).
- Un nouveau schéma applicatif doit être ajouté à `DUMP_SCHEMAS` dans `scripts/backup/lib.mjs`, sinon ses données ne seront pas sauvegardées.
- Une nouvelle table métier est automatiquement vérifiée (lignes + empreinte) par le test de restauration.
