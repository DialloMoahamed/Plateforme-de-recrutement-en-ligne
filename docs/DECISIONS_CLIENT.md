# Suivi des décisions client

Ce fichier recense les points que le cahier des charges (v0.2, 4 décembre 2026)
laisse à la décision du client. **Aucun n'est tranché par le développement.**
Quand une valeur provisoire existe dans le code, elle est indiquée comme telle.

Statuts : `OUVERT` (aucune décision), `PROVISOIRE` (valeur technique en place,
à confirmer), `DÉCIDÉ`.

| # | Sujet | Réf. cahier | État | Situation actuelle dans le code | Décision attendue |
|---|---|---|---|---|---|
| D01 | Nomenclature officielle des statuts et transitions | §5.7, §15.2 | **VALIDÉ (nomenclature) ; transitions : points à préciser** | Neuf statuts officiels en base et dans l'API : `draft, submitted, under_review, admissible, non_admissible, shortlisted, waitlisted, accepted, rejected` (libellés français). Matrice de 11 transitions administratives dans `application_status_transitions` (module D, migration `20261210090000`), `submitted → shortlisted` refusée, aucun contournement indirect. Comportement SÛR pour les cas non précisés, voir `docs/MODULE_D_STATUTS.md` §6. | Confirmer : (1) `admissible → accepted` direct (refusé actuellement) ; (2) `waitlisted → shortlisted` (refusé) ; (3) `admissible → rejected` (autorisé) ; (4) motif interne obligatoire pour les six décisions (appliqué) ; (5) textes des messages (D28). |
| D02 | Inclusivité des bornes de période | §6.2, §15.2 | PROVISOIRE (écart) | `enforce_application_state` fige la période en `[)` (clôture **exclue**). Le cahier indique début A ≤ fin B (bornes **inclusives par défaut**). Conséquence : deux offres dont la clôture de l'une égale l'ouverture de l'autre ne sont pas bloquées. | Confirmer inclusive `[]` ou semi-ouverte `[)`, et l'heure exacte de clôture. |
| D03 | Critères et barèmes d'évaluation | §5.6, §15.2 | **OUVERT** | Critères par offre avec `max_points`, désactivables (`is_active`), verrouillés dès la première candidature soumise ; mécanisme générique (module C), aucun critère type ni barème imposé. | Critères types, barèmes, règles de validation. |
| D04 | Méthode de calcul (somme, moyenne, pondération) | §5.6 | **PROVISOIRE** | Total brut par évaluateur (somme des notes). Les routes de consultation ajoutent une moyenne simple des totaux, étiquetée PROVISOIRE, calculée à la lecture, jamais stockée, jamais présentée comme note finale ; aucun classement, aucune pondération, aucun seuil (module C). La vue historique `evaluation_results` est inchangée. | Formule officielle. |
| D05 | Nombre d'évaluateurs par dossier | §15.2 | **OUVERT** | Aucun minimum ni maximum imposé ; le nombre d'évaluateurs et les écarts sont affichés tels quels ; aucune règle de désaccord, aucune condition d'évaluation sur les transitions de statut (module C). | Minimum / maximum, règle en cas de désaccord. |
| D06 | Champs de formulaire et pièces justificatives | §5.3, §15.2 | OUVERT | Configurables par offre. | Liste réelle par type d'offre. |
| D07 | Formats, tailles, nombre de pièces, photo | §5.3, §15.2 | PROVISOIRE | PDF/JPEG/PNG, 10 Mio par pièce, avis PDF 20 Mio, image 20 mégapixels au plus, 30 objets Storage au plus par brouillon, nombre de pages PDF non plafonné. | Valeurs définitives, dimensions de photo. |
| D08 | Fournisseurs e-mail / SMS | §10.2, §15.2 | OUVERT | E-mail : SMTP (Mailpit en local), adaptateur interchangeable. SMS : simulation uniquement, identifiée comme telle ; aucun fournisseur réel choisi (comparatif et questions dans `docs/NOTIFICATIONS.md`). | Fournisseur, coût, pays desservis, contrat, enregistrement de l'identifiant d'expéditeur. |
| D09 | Hébergement et résidence des données | §9.3, §15.2 | OUVERT | Supabase local ; Vercel envisagé. | Prestataire, pays, sauvegardes, souveraineté. |
| D10 | Durées de conservation | §5.9, §9.3 | OUVERT | Aucune purge. Le journal d'audit est immuable (migration 017) : toute purge future devra passer par une migration dédiée, après décision. Un compte ayant des entrées dans le journal ne peut pas être supprimé, seulement désactivé. | Candidatures, pièces, journaux, notifications ; procédure de suppression d'un compte (droit à l'effacement vs conservation du journal). |
| D11 | Formalités HAPDP et responsable du traitement | §9.3 | OUVERT | Hors développement. | Désignation et formalités avant tout vrai dossier. |
| D12 | Matrice finale des permissions | §4, §15.2 | PROVISOIRE | Matrice des migrations 001, 003, 004. Module D : `applications.review.manage`, `applications.shortlist.manage`, `applications.history.read_internal` attribuées au super administrateur et à l'administrateur recrutement ; `applications.decision.manage` (existante) pour liste d'attente, acceptation et rejet. Module C : `evaluations.compare` (comparaison inter-évaluateurs et tableau de l'offre) attribuée au super administrateur et à l'administrateur recrutement seulement ; un évaluateur ne voit que ses propres évaluations. | Validation de la matrice par rôle. |
| D13 | Politique MFA des administrateurs | §9.2, §7.2 | OUVERT | **Module K :** MFA TOTP activée dans la configuration locale (enrôlement et vérification possibles). Mécanisme prêt, **aucune exigence par défaut** : `mfa_policy` par rôle, appliquée par `has_permission` (sans aal2, le rôle n'ouvre aucun droit). Activation par un super administrateur en aal2 seulement, journalisée. | Obligatoire pour quels rôles (super administrateur seul ? tout le personnel ?), moment d'application, procédure de perte du second facteur. |
| D14 | Versionnement des offres et modification après publication | §5.4, §8.1 | **VALIDÉ** — option B retenue | Module F à implémenter en deux étapes (F-1 puis F-2) selon `docs/VERSIONNEMENT_OFFRES.md`. Le module D n'ajoute aucune colonne de version et reste compatible (décisions et historiques immuables, jamais réécrits par un changement de version). | Aucune ; implémentation du module F. |
| D15 | Correction exceptionnelle par l'administration | §6.3 | OUVERT | Non implémentée. | Autorisée ou non, procédure. |
| D16 | Candidatures multiples sur une même offre | §6.2 | PROVISOIRE | `unique (candidate_id, offer_id)` : une seule candidature par offre. | Confirmer. |
| D17 | Sens de « correspondance » dans le filtrage | §5.6 | PROVISOIRE | Implémentée comme **texte contenu** (insensible à la casse). Les autres opérateurs : égalité, choix dans une liste, seuil minimal et maximal, intervalle (bornes incluses). | Confirmer le sens (texte contenu, expression exacte, autre). |
| D18 | Champs autorisés pour le filtrage et la recherche | §5.6 | PROVISOIRE | Tous les champs **actifs** du formulaire de l'offre ; recherche texte dans le nom du candidat et les champs texte, zone de texte et listes. Courriel et téléphone ne sont pas cherchés. | Liste des champs réellement filtrables, champs sensibles à exclure. |
| D19 | Bornes d'un intervalle de filtrage | §5.6 | PROVISOIRE | Inclusives (min et max compris). | Confirmer. |
| D20 | Archives publiques des offres clôturées | §5.1 | OUVERT | Le catalogue public ne montre que les offres publiées **et** ouvertes ; les offres closes ou archivées ne sont pas exposées par l'API publique. | Rubrique d'archives publique : oui/non, durée de visibilité, avis téléchargeable ou non. |
| D21 | Conservation de l'adresse IP dans le journal d'audit | §5.9, §9.3 | PROVISOIRE | Adresse IP tronquée (IPv4 /24, IPv6 /48) et user-agent, uniquement pour les accès du personnel et leurs connexions. | Confirmer la troncature, ou IP complète, ou aucune IP ; durée de conservation. |
| D22 | Périmètre des événements tracés | §5.9 | PROVISOIRE | Tracés : consultation de la fiche dossier via RPC, consultation de la liste des pièces, téléchargements de pièce, reçu et dossier PDF, exports via API (succès et refus), connexions du personnel, plus les écritures déjà couvertes. Restent non tracés : tentatives de connexion échouées et accès du candidat à son propre dossier. | Liste définitive des événements à tracer. |
| D23 | Analyse anti-malware des pièces | §9.2 | OUVERT | Contrôle structurel uniquement (signature, structure, contenu actif, empreinte SHA-256) ; aucune analyse par signatures. | Choix du moteur (ClamAV auto-hébergé, service tiers), hébergement, coût, sort d'un fichier détecté. |
| D24 | Règle de mot de passe | §5.2, §9.2 | PROVISOIRE | Le cahier n'en fixe aucune. 10 caractères au moins, minuscule + majuscule + chiffre, 72 octets au plus (config Supabase + `lib/auth/password-policy.ts`). | Longueur et complexité retenues. |
| D25 | Durée de validité des codes et délai avant renvoi | §5.2 | PROVISOIRE | Validité 15 min pour les codes et liens e-mail (`otp_expiry` 900) ; délai de renvoi 60 s (e-mail et SMS). La durée du code SMS dépend du fournisseur (D08). | Valeurs définitives. |
| D26 | Seuils de limitation des tentatives | §5.2, §9.2 | PROVISOIRE | Connexion : 5 / 15 min par compte, 30 / 15 min par IP. Récupération : 3 / h par compte, 10 / h par IP. Contrôle de coordonnées : 10 / 10 min par IP. Config Supabase : connexions 15 / 5 min, vérifications de code 10 / 5 min, SMS 10 / h par IP (valeurs locales). Aucun verrouillage définitif. | Seuils et durée de blocage ; procédure de déblocage. |
| D27 | Contrôle « déjà utilisé » et énumération de comptes | §5.2, §6.1 | PROVISOIRE | REC-03 oblige à orienter vers la connexion : la route `contact-availability` révèle donc l'existence d'un compte, limitée par IP. La connexion et la récupération, elles, ne révèlent rien. | Accepter ce compromis ou ajouter un CAPTCHA (hCaptcha/Turnstile) avant la production. |
| D28 | Textes des messages e-mail et SMS | §10.2 | PROVISOIRE | Version 1 des modèles : e-mail avec statut et message public ; SMS générique (« mise à jour, connectez-vous »), sans détail de décision. | Validation des textes, langues, signature, longueur des SMS. |
| D29 | Conduite en cas d'issue d'envoi inconnue | §10.2 | PROVISOIRE | Si le worker s'interrompt après avoir démarré un envoi, le message n'est **pas** renvoyé automatiquement (risque de doublon) : il passe en « outcome_unknown » pour décision humaine. | Préférer le risque de doublon (rejeu automatique) ou le risque de perte ? |
| D30 | Ordonnanceur du worker de notifications | §10.2, §15.2 | OUVERT | Route authentifiée prête (GET et POST) ; aucun ordonnanceur choisi (dépend de l'hébergement). | Voir options dans `docs/NOTIFICATIONS.md`. |
| D31 | Exports de listes : formats, colonnes, volume, droit | §5.5, §9.2, §12 | PROVISOIRE | XLSX et PDF ; colonnes : référence de réception, nom, prénom, statut, date de soumission, correspondance au filtre ; 2 000 lignes au plus ; 10 exports par utilisateur et par 10 minutes ; synchrone ; droit `applications.export` pour le super administrateur et l'administrateur recrutement. | Formats validés (CSV ?), colonnes, volume maximal, traitement asynchrone, rôles autorisés (matrice D12). |
| D32 | Coordonnées dans les exports | §5.5, §9.3 | PROVISOIRE | Aucune coordonnée (e-mail, téléphone) dans les exports : minimisation des données. | Faut-il des coordonnées, pour quels rôles, avec quelle justification ? |
| D33 | Prévisualisation des pièces | §5.5 | PROVISOIRE | PDF, JPEG et PNG dont le contenu est vérifié, lien de 60 secondes ; tout autre cas : téléchargement uniquement. | Confirmer les types et la durée du lien. |
| D34 | Objectifs de sauvegarde (fréquence, perte de données acceptable, délai de reprise) | §9.3, §15.2 | OUVERT | Proposition provisoire : sauvegarde avant chaque démonstration ; en production, quotidienne ; essai de restauration trimestriel. Aucun engagement de délai de reprise. | Fréquence, perte maximale acceptable, délai de reprise attendu. |
| D35 | Lieu, chiffrement et résidence des sauvegardes | §9.3, §15.2 | OUVERT | Sauvegardes locales, hors Git, à chiffrer avant tout stockage externe (procédure gpg indicative). | Où stocker, qui détient la phrase secrète, pays autorisé pour les données. |
| D36 | Durée de conservation des sauvegardes (lien avec D10) | §9.3 | OUVERT | Aucune purge automatique des sauvegardes. | Durée ; effet d'une suppression de données sur les anciennes sauvegardes. |
| D37 | Éléments modifiables après publication | §5.4 | **VALIDÉ** | Matrice du §5 de `docs/VERSIONNEMENT_OFFRES.md`, telle que validée par le client. Module C : la grille d'évaluation reste verrouillée dès la publication de l'offre (verrou existant, plus strict) ET dès la première candidature soumise ; l'assouplissement prévu par D37 relève du module F. | Aucune ; implémentation du module F. |
| D38 | Prolongation de clôture et chevauchement des périodes | §5.4, §6.1 | **VALIDÉ** | Prolongation refusée avec liste des conflits en cas de chevauchement ; sinon autorisée sans réécrire les périodes historiques ni les snapshots. | Aucune ; implémentation du module F. |
| D39 | Visibilité de l'historique des versions | §5.4, §9.3 | **VALIDÉ** | Public : numéro de version et date de dernière modification seulement ; motifs et contenus réservés à l'administration ; aucune notification automatique aux détenteurs de brouillon. | Aucune ; implémentation du module F. |
| D40 | Fenêtre d'évaluation : `under_review` ET `admissible` | §5.6 | **VALIDÉ** (décision client, numéro attribué par le développement, à confirmer) | Source unique `private.evaluation_open_statuses()` ; hors fenêtre, évaluations en lecture seule, conservées intégralement ; `non_admissible`, `submitted`, `draft` : aucune évaluation (module C). | Aucune. |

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

## Garde-fous ajoutés par le module M (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G10 | Le catalogue, le détail et le téléchargement publics n'exposent que les offres `published` avec `opens_at <= now() < closes_at` (même règle que le brouillon et la soumission). Offre brouillon, future, close ou archivée : réponse 404. | migration 015 |
| G11 | Les routes publiques utilisent un client anonyme sans session : un administrateur connecté voit la même chose qu'un visiteur. | `lib/supabase/public.ts` |
| G12 | Le chemin Storage n'est jamais renvoyé au visiteur ; le téléchargement redirige vers un lien signé de 60 secondes. Seuls les documents `is_public` sont concernés. | `resolve_public_offer_document` (service_role) |
| G13 | Pagination publique plafonnée à 50 résultats ; recherche limitée à 100 caractères. | route `GET /api/public/offers` |

## Garde-fous ajoutés par le module E (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G14 | Référence du reçu au format `RC-AAAA-NNNNNN` (année UTC de soumission + compteur continu, non remis à zéro chaque année). Le format n'est pas imposé par le cahier. | migration 016 |
| G15 | Le contenu du reçu est figé à la soumission et limité à : candidat (nom, e-mail), offre (référence, intitulé, lieu, période), liste des pièces déposées, empreinte SHA-256. Aucun statut ni donnée interne. Le reçu est immuable (aucune mise à jour possible, même par un rôle privilégié). | `application_receipts`, `build_receipt_payload` |
| G16 | Les candidatures déjà soumises avant la migration 016 ont reçu un reçu rétroactif, daté de leur soumission. | migration 016, section 7 |
| G17 | Le PDF du reçu est généré à la demande à partir du contenu figé (aucun fichier PDF conservé) ; la mention « ne préjuge d'aucune décision » est un texte provisoire à valider. | `lib/pdf/receipt.ts` |
| G18 | Le dossier PDF consolidé est disponible, avec le même contenu, pour le candidat propriétaire et pour les profils déjà autorisés à lire le dossier ; il ne contient ni statut, ni note, ni évaluation, ni observation, ni décision. Uniquement pour une candidature soumise. | `GET /api/applications/{id}/dossier/pdf` |
| G19 | Une pièce n'est intégrée au dossier que si sa signature binaire (PDF, PNG, JPEG) correspond au type déclaré et si elle est lisible ; sinon elle reste un fichier séparé, signalé dans l'index. Ce contrôle n'est pas un antivirus (module J). | `lib/pdf/dossier.ts` |
| G20 | Heures affichées dans les PDF en heure du Niger (WAT, UTC+1). Les caractères hors WinAnsi (alphabets non latins, emoji) sont remplacés par « ? » dans les PDF. | `lib/pdf/layout.ts` |

## Garde-fous ajoutés par le module K (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G21 | E-mail (insensible à la casse) et téléphone uniques aussi sur `public.profiles`, en plus de `auth.users`. La migration échoue avec un message clair si des doublons existent déjà. | migration 018 |
| G22 | Les tentatives sont comptées par empreinte HMAC (`AUTH_THROTTLE_SECRET`, 32 caractères au moins) : ni e-mail, ni téléphone, ni IP en clair en base. La table n'est accessible qu'au `service_role`. Échec fermé si la base ne répond pas. | `auth_attempts`, `lib/auth/throttle.ts` |
| G23 | Message de connexion identique pour compte inconnu et mot de passe faux ; réponse de récupération identique que le compte existe ou non. | `/api/auth/login`, `/api/auth/recovery` |
| G24 | Exiger la MFA demande une session déjà en aal2 (aucun auto-verrouillage possible). Le rôle candidat n'est jamais soumis à la MFA. | `admin_set_mfa_requirement` |
| G25 | Un blocage est journalisé (`auth.throttled`, système, refusé) sans donnée personnelle ; un changement de politique MFA l'est aussi (`security.mfa_policy_changed`). | migration 018 |

## Garde-fous ajoutés par le module H (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G26 | Un envoi simulé est marqué `delivery_mode = 'simulated'` ; il ne peut jamais passer à « delivered » (contrainte en base) ni recevoir d'accusé de livraison. La simulation est refusée en production. | migration module H, `sms-mock.ts` |
| G27 | Un marqueur « envoi démarré » est enregistré avant l'appel au fournisseur ; s'il est impossible, rien n'est envoyé. Une issue inconnue n'est jamais rejouée automatiquement ; la remise en file est explicite, motivée et journalisée. | `start_notification_send`, `requeue_notification_job` |
| G28 | Les modèles sont versionnés et immuables ; une seule version active par modèle et canal ; seules trois variables sont autorisées ; la version utilisée est conservée sur chaque tâche. | `notification_templates`, `templates.ts` |
| G29 | Les accusés de réception passent par un format interne signé (HMAC-SHA256 horodaté, `NOTIFICATION_RECEIPT_SECRET`), idempotent, avec historique immuable. Les adaptateurs propres à un fournisseur restent à écrire après D08. | route `receipts`, `apply_notification_delivery_receipt` |
| G30 | Les tâches de chaque canal sont indépendantes ; l'échec d'une tâche ou d'un canal n'interrompt jamais les autres. Les adresses sont masquées dans l'API d'historique. | `worker.ts`, `GET /api/admin/notifications` |

## Garde-fous ajoutés par le module L (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G31 | Une sauvegarde est une donnée sensible (comptes, empreintes de mots de passe, pièces) : dossier `backups/` ignoré par Git, droits restreints, chiffrement obligatoire avant stockage externe. Aucun secret n'y est écrit. | `scripts/backup`, `.gitignore` |
| G32 | Une restauration n'est acceptée que dans une instance fraîche (mêmes migrations, aucun compte ni candidature), en une seule transaction, et n'est réputée réussie qu'après comparaison des lignes et empreintes de chaque table, des séquences, de la RLS et des fichiers. | `restore.mjs`, `state.mjs` |
| G33 | `APP_ENV` (local, demo, production) distingue les environnements ; absent ou inconnu = production ; les envois simulés sont interdits en production. | `lib/config/environment.ts` |
| G34 | Limites assumées de la restauration : identifiants et etag des objets Storage modifiés (brouillons à re-vérifier, soumis garantis par l'empreinte SHA-256), dates des objets = date de restauration. | `docs/EXPLOITATION.md` |

## Garde-fous ajoutés par le module C (à confirmer)

| # | Garde-fou | Où |
|---|---|---|
| G35 | La fenêtre d'évaluation (`under_review`, `admissible`) est portée par une seule fonction PostgreSQL ; fonctions, déclencheurs, politiques RLS et API en dérivent. | `private.evaluation_open_statuses()` |
| G36 | Hors fenêtre, plus aucune saisie ni réouverture, pour tous ; les évaluations restent lisibles. La candidature est verrouillée pendant la saisie : un changement de statut concurrent est attendu puis la saisie est refusée. | `save_evaluation`, `reopen_evaluation` |
| G37 | Une évaluation soumise n'est jamais écrasée : la réouverture crée la révision n+1 et un instantané immuable de chaque soumission est conservé. | `evaluation_revisions` |
| G38 | Un agent n'évalue, ne commente ni ne consulte jamais les évaluations de sa propre candidature. | `can_evaluate_application` et fonctions du module |
| G39 | Les notes sont contrôlées sur la grille figée de la candidature, jamais sur la grille vivante de l'offre. | `validate_evaluation_score` |
| G40 | Les résultats sont bruts et expliqués ; la moyenne est provisoire, calculée à la lecture ; tri par ancienneté, jamais par note ; aucune note finale ni classement. | `get_application_evaluations`, `list_offer_evaluation_results` |
| G41 | Un évaluateur ne voit jamais les notes ni appréciations d'un autre évaluateur ; `evaluations.compare` est réservée aux administrateurs. | politiques RLS, `evaluations.compare` |
| G42 | Le journal d'audit ne reçoit jamais le texte des appréciations ni des observations ; les refus sont journalisés (`denied`) et retournés. | `private.eval_audit`, `private.eval_refuse` |
