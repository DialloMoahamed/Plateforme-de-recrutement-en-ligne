# Module F — Versionnement des offres : diagnostic et proposition

État : **proposition, en attente de validation (D14, D37 à D39)**. Aucune migration n'est ajoutée avant cette validation.

## 1. Ce que demande le cahier des charges

- §5.4 : « modifier avant ou pendant la période autorisée » et « conserver chaque version publiée de l'offre afin de rattacher chaque candidature à la version en vigueur au moment de sa soumission ».
- §5.6 : « la référence de l'offre et la version de l'offre sont conservées dans un instantané non modifiable ».
- §8.2 : « une offre possède une ou plusieurs versions » ; « une candidature se rattache à une version précise de l'offre ».
- Le cahier ne précise pas **quels éléments** sont modifiables pendant la période ni **jusqu'à quand** (c'est la décision D14).

## 2. Ce que fait la base aujourd'hui

| Sujet | Constat |
|---|---|
| Modification après publication | **Interdite** : `guard_offer_immutability` (migration 008) refuse toute modification de référence, titre, résumé, description, instructions, critères d'éligibilité, lieu, dates dès que l'offre n'est plus en brouillon, y compris la prolongation d'une date de clôture. |
| Éléments associés | `offer_documents`, `offer_required_documents`, `offer_form_fields` et `evaluation_criteria` ne sont modifiables qu'en brouillon (`guard_offer_child_draft`). |
| Historique des versions | **Absent** : aucune table de versions, aucune notion de numéro de version. |
| Lien candidature → version | **Par valeur seulement** : à la soumission, `offer_snapshot`, `required_documents_snapshot`, `form_fields_snapshot` et les critères d'évaluation sont copiés dans la candidature. Il n'y a pas d'identifiant de version : on ne peut ni retrouver « la version n° 2 » ni lister les candidatures d'une version. |
| Reçu | Contient la référence de l'offre, pas de numéro de version. |
| API publique | Affiche l'offre courante, sans date de dernière modification. |

**Divergence** : le cahier prévoit des modifications pendant la période et un historique des versions ; la base interdit la modification et n'a pas d'historique. Le snapshot par candidature garantit l'intégrité du dossier (point déjà couvert), mais ne constitue pas un versionnement des offres.

Précision utile : comme l'offre est aujourd'hui immuable, **toutes les candidatures soumises correspondent exactement au contenu actuel de leur offre**. La reprise des données existantes est donc sûre (voir §6).

## 3. Options étudiées

| | Principe | Avantages | Inconvénients |
|---|---|---|---|
| **A. Statu quo** | Offre figée, snapshots seuls | Aucun développement | Ne répond ni à « modifier pendant la période » ni à « conserver chaque version » ; écart assumé avec le cahier |
| **B. Table de versions (recommandée)** | Table `offer_versions` immuable (contenu complet + empreinte), fonction contrôlée de modification, `applications.offer_version_id` | Répond au cahier mot pour mot ; aucune URL ni référence d'offre qui change ; ne touche pas aux tables existantes | Une fonction d'amendement et un contrôle d'accès à écrire |
| **C. Une ligne d'offre par version** | Dupliquer `recruitment_offers` à chaque modification | Aucune nouvelle table | Références et contraintes d'unicité à contourner, URL publiques qui changent, chevauchement de périodes et candidatures à rattacher à plusieurs « offres » : fragile |

**Recommandation : option B**, en deux étapes.

- **F-1** : table de versions, version 1 à la publication, rattachement des candidatures, modifications des champs de texte et prolongation de la date de clôture (cas les plus fréquents, sans effet sur l'équité entre candidats).
- **F-2** (après validation de D37) : remplacement de l'avis PDF, modification des pièces exigées et des champs de formulaire avant la première candidature.

## 4. Modèle proposé (F-1)

```
offer_versions (immuable)
  id, offer_id, version_number (1, 2, 3…), valid_from,
  content jsonb        -- titre, résumé, description, instructions, éligibilité, lieu, dates,
                       -- documents (identifiants, titres, public ou non), pièces exigées,
                       -- champs de formulaire, critères d'évaluation
  content_hash         -- SHA-256 du contenu
  change_reason        -- motif obligatoire dès la version 2
  created_by, created_at
  unique (offer_id, version_number)
```

- `valid_to` n'est pas stocké : une version est valable jusqu'à `valid_from` de la suivante (aucune mise à jour, donc aucune modification possible).
- Version 1 créée automatiquement au passage « brouillon → publiée ».
- `applications.offer_version_id` : renseigné **à la soumission** avec la version en vigueur à cet instant (verrou sur l'offre, déjà utilisé à la soumission : `for share`) et immuable ensuite.
- Les **brouillons ne sont pas rattachés** à une version : ils se soumettent contre la version en vigueur au moment de la soumission (formulation du cahier). Les contrôles de pièces et de champs de la soumission lisent déjà l'offre courante.
- Modification d'une offre publiée **uniquement** par la fonction `admin_amend_offer(offer_id, changements, motif)` : permission `offers.manage`, vérifie la matrice du §5, crée la version suivante, journalise (`offer.amended`, liste des champs modifiés, motif). Le garde d'immuabilité (migration 008) ne laisse passer que cette fonction, au moyen d'un contexte transactionnel interne qu'un utilisateur ne peut pas créer lui-même.
- Le contenu de chaque version est immuable (aucune mise à jour ni suppression, même pour un rôle privilégié) ; les fichiers PDF d'une version déjà utilisée ne peuvent plus être supprimés de Storage.

Compléments :

- Le **reçu** reçoit le numéro de version (nouveaux reçus uniquement ; les reçus existants sont inchangés).
- L'**API publique** renvoie la version en vigueur et sa date.
- API d'administration : `POST /api/admin/offers/{id}/amend`, `GET /api/admin/offers/{id}/versions`, `GET /api/admin/offers/{id}/versions/{n}` (avec la liste des candidatures rattachées, via les droits de lecture existants).
- Sauvegarde : `offer_versions` est dans le schéma `public`, donc automatiquement sauvegardée et vérifiée (module L).

## 5. Règles de modification proposées (D37, provisoires)

| Élément | Brouillon | Publiée, pas encore ouverte | Ouverte, aucune candidature soumise | Ouverte, au moins une candidature soumise | Clôturée / archivée |
|---|---|---|---|---|---|
| Référence | libre | interdit | interdit | interdit | interdit |
| Titre, résumé, description, instructions, lieu | libre | autorisé (nouvelle version) | autorisé | autorisé (correction, motif obligatoire) | interdit |
| Critères d'éligibilité | libre | autorisé | autorisé | **interdit** (change qui peut postuler) | interdit |
| Date de clôture | libre | autorisé | prolongation seulement | prolongation seulement (voir §7) | interdit |
| Date d'ouverture | libre | autorisé | interdit | interdit | interdit |
| Avis PDF, pièces exigées, champs de formulaire (F-2) | libre | autorisé | autorisé | **interdit** | interdit |
| Critères d'évaluation (F-2) | libre | autorisé | autorisé | **interdit** (équité : chaque candidature fige les critères à sa soumission) | interdit |

Principe : tout ce qui change **ce que doit fournir ou remplir un candidat**, ou **la grille avec laquelle il sera jugé**, est verrouillé dès la première candidature soumise ; les corrections de texte et la prolongation restent possibles avec motif et historique.

## 6. Reprise des données existantes

- Pour chaque offre non brouillon, création de la version 1 avec le contenu actuel, `valid_from = published_at`. Pour chaque candidature soumise, vérifier que `offer_snapshot`, `required_documents_snapshot`, `form_fields_snapshot` et les critères d'évaluation figés correspondent à cette version. En cas d'écart, la migration s'arrête avec la liste des candidatures concernées ; aucun rattachement ne doit être effectué silencieusement.
- Rattachement de chaque candidature soumise à la version 1 de son offre, **après vérification** que son `offer_snapshot` correspond au contenu de la version 1. En cas d'écart, la migration s'arrête avec la liste des candidatures concernées (aucun écart attendu).

## 7. Cas limites et risques

| Cas | Traitement proposé |
|---|---|
| Soumission et modification simultanées | L'amendement prend un verrou exclusif sur l'offre, la soumission un verrou partagé : l'un attend l'autre ; la candidature reçoit la version validée avant elle. |
| Brouillon en cours quand une modification survient | Pas de rattachement : le candidat soumet selon la version en vigueur ; des champs devenus obligatoires seraient détectés à la soumission. Notification des détenteurs de brouillon : option (D39). |
| Prolongation et chevauchement de périodes | Une candidature conserve la période enregistrée à sa soumission ; une prolongation ne doit pas réécrire ce fait historique. Avant d'accepter la prolongation, vérifier les chevauchements avec les autres candidatures des candidats concernés. En présence d'un conflit, refuser et lister les conflits. Sans conflit, conserver les snapshots et périodes historiques intacts ; définir dans la conception F le mécanisme opérationnel permettant de contrôler les candidatures futures sur la période étendue. À confirmer (D38). |
| Raccourcir la clôture | Interdit une fois l'offre ouverte (déjà proposé §5). |
| Bornes de période | Règle actuelle : intervalle semi-ouvert `[)` (écart D-bornes toujours à trancher) ; inchangée. |
| Avis PDF remplacé (F-2) | Nouveau document ; l'ancien reste en base et en Storage (référencé par la version) mais n'est plus public. |
| Évaluateurs et critères | Aucun changement de critères après la première candidature : pas de grille différente entre candidats d'une même offre. |

## 8. Décisions à valider

| # | Question | Proposition par défaut |
|---|---|---|
| D14 | Option retenue | B, en deux étapes (F-1 puis F-2) |
| D37 | Matrice des modifications (§5) | Telle que proposée |
| D38 | Prolongation de clôture et chevauchement (§7) | Refuser et lister les conflits en cas de chevauchement avec une autre candidature du même candidat ; sinon autoriser la prolongation sans réécrire les périodes historiques. Définir le mécanisme de contrôle des candidatures futures sur la période étendue. |
| D39 | Visibilité de l'historique | Public : numéro de version et date de dernière modification seulement ; motifs et contenus des versions réservés à l'administration ; pas de notification automatique aux détenteurs de brouillon (à ajouter si souhaité) |

## 9. Tests prévus (fichier `supabase/tests/module_f_offer_versions.sql`)

Version 1 créée à la publication, contenu et empreinte ; modification directe refusée (y compris par l'administrateur recrutement) ; amendement autorisé/refusé selon la matrice ; motif obligatoire ; numérotation continue ; versions immuables (mise à jour, suppression, TRUNCATE) ; candidature rattachée à la version en vigueur, ancienne candidature conservant sa version après un amendement ; soumission concurrente simulée par verrou ; prolongation avec et sans conflit de période ; rôles (anonyme, candidat, évaluateur affecté et non affecté, observateur, administrateur recrutement, super administrateur) ; reprise des données existantes ; reçu avec version ; API publique ; audit ; idempotence (deux exécutions).

Après validation, je prépare la migration, les routes, les tests et la mise à jour de `docs/SUIVI_EXIGENCES.md`.
