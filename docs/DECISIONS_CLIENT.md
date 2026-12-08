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
| D07 | Formats, tailles, nombre de pièces, photo | §5.3, §15.2 | PROVISOIRE | PDF/JPEG/PNG, 10 Mio par pièce, avis PDF 20 Mio, image 20 mégapixels au plus, 30 objets Storage au plus par brouillon, nombre de pages PDF non plafonné. | Valeurs définitives, dimensions de photo. |
| D08 | Fournisseurs e-mail / SMS | §10.2, §15.2 | OUVERT | E-mail : SMTP (Mailpit en local). SMS : simulation uniquement. | Fournisseur, coût, pays desservis, contrat. |
| D09 | Hébergement et résidence des données | §9.3, §15.2 | OUVERT | Supabase local ; Vercel envisagé. | Prestataire, pays, sauvegardes, souveraineté. |
| D10 | Durées de conservation | §5.9, §9.3 | OUVERT | Aucune purge. Le journal d'audit est immuable (migration 017) : toute purge future devra passer par une migration dédiée, après décision. Un compte ayant des entrées dans le journal ne peut pas être supprimé, seulement désactivé. | Candidatures, pièces, journaux, notifications ; procédure de suppression d'un compte (droit à l'effacement vs conservation du journal). |
| D11 | Formalités HAPDP et responsable du traitement | §9.3 | OUVERT | Hors développement. | Désignation et formalités avant tout vrai dossier. |
| D12 | Matrice finale des permissions | §4, §15.2 | PROVISOIRE | Matrice des migrations 001, 003, 004. | Validation de la matrice par rôle. |
| D13 | Politique MFA des administrateurs | §9.2, §7.2 | OUVERT | **Module K :** MFA TOTP activée dans la configuration locale (enrôlement et vérification possibles). Mécanisme prêt, **aucune exigence par défaut** : `mfa_policy` par rôle, appliquée par `has_permission` (sans aal2, le rôle n'ouvre aucun droit). Activation par un super administrateur en aal2 seulement, journalisée. | Obligatoire pour quels rôles (super administrateur seul ? tout le personnel ?), moment d'application, procédure de perte du second facteur. |
| D14 | Versionnement des offres et modification après publication | §5.4, §8.1 | OUVERT (écart) | Migration 008 : offre figée après publication ; pas de table de versions. Le cahier prévoit « modifier avant ou pendant la période autorisée ». | Quels champs modifiables, jusqu'à quand, et effet sur les candidatures déjà soumises. |
| D15 | Correction exceptionnelle par l'administration | §6.3 | OUVERT | Non implémentée. | Autorisée ou non, procédure. |
| D16 | Candidatures multiples sur une même offre | §6.2 | PROVISOIRE | `unique (candidate_id, offer_id)` : une seule candidature par offre. | Confirmer. |
| D17 | Sens de « correspondance » dans le filtrage | §5.6 | PROVISOIRE | Implémentée comme **texte contenu** (insensible à la casse). Les autres opérateurs : égalité, choix dans une liste, seuil minimal et maximal, intervalle (bornes incluses). | Confirmer le sens (texte contenu, expression exacte, autre). |
| D18 | Champs autorisés pour le filtrage et la recherche | §5.6 | PROVISOIRE | Tous les champs **actifs** du formulaire de l'offre ; recherche texte dans le nom du candidat et les champs texte, zone de texte et listes. Courriel et téléphone ne sont pas cherchés. | Liste des champs réellement filtrables, champs sensibles à exclure. |
| D19 | Bornes d'un intervalle de filtrage | §5.6 | PROVISOIRE | Inclusives (min et max compris). | Confirmer. |
| D20 | Archives publiques des offres clôturées | §5.1 | OUVERT | Le catalogue public ne montre que les offres publiées **et** ouvertes ; les offres closes ou archivées ne sont pas exposées par l'API publique. | Rubrique d'archives publique : oui/non, durée de visibilité, avis téléchargeable ou non. |
| D21 | Conservation de l'adresse IP dans le journal d'audit | §5.9, §9.3 | PROVISOIRE | Adresse IP tronquée (IPv4 /24, IPv6 /48) et user-agent, uniquement pour les accès du personnel et leurs connexions. | Confirmer la troncature, ou IP complète, ou aucune IP ; durée de conservation. |
| D22 | Périmètre des événements tracés | §5.9 | PROVISOIRE | Tracés : consultation de la liste des pièces, téléchargements de pièce, de reçu et de dossier PDF, connexions du personnel, plus les écritures déjà couvertes. Non tracés : exports (module G), tentatives de connexion échouées, accès du candidat à son propre dossier. | Liste définitive des événements à tracer. |
| D23 | Analyse anti-malware des pièces | §9.2 | OUVERT | Contrôle structurel uniquement (signature, structure, contenu actif, empreinte SHA-256) ; aucune analyse par signatures. | Choix du moteur (ClamAV auto-hébergé, service tiers), hébergement, coût, sort d'un fichier détecté. |
| D24 | Règle de mot de passe | §5.2, §9.2 | PROVISOIRE | Le cahier n'en fixe aucune. 10 caractères au moins, minuscule + majuscule + chiffre, 72 octets au plus (config Supabase + `lib/auth/password-policy.ts`). | Longueur et complexité retenues. |
| D25 | Durée de validité des codes et délai avant renvoi | §5.2 | PROVISOIRE | Validité 15 min pour les codes et liens e-mail (`otp_expiry` 900) ; délai de renvoi 60 s (e-mail et SMS). La durée du code SMS dépend du fournisseur (D08). | Valeurs définitives. |
| D26 | Seuils de limitation des tentatives | §5.2, §9.2 | PROVISOIRE | Connexion : 5 / 15 min par compte, 30 / 15 min par IP. Récupération : 3 / h par compte, 10 / h par IP. Contrôle de coordonnées : 10 / 10 min par IP. Config Supabase : connexions 15 / 5 min, vérifications de code 10 / 5 min, SMS 10 / h par IP (valeurs locales). Aucun verrouillage définitif. | Seuils et durée de blocage ; procédure de déblocage. |
| D27 | Contrôle « déjà utilisé » et énumération de comptes | §5.2, §6.1 | PROVISOIRE | REC-03 oblige à orienter vers la connexion : la route `contact-availability` révèle donc l'existence d'un compte, limitée par IP. La connexion et la récupération, elles, ne révèlent rien. | Accepter ce compromis ou ajouter un CAPTCHA (hCaptcha/Turnstile) avant la production. |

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
