# Notifications — exploitation du module H

## Architecture

```
applications (changement de statut)
   └─ trigger  ─►  notification_jobs (une ligne par canal : email, sms)
                         │
   ordonnanceur ─► POST|GET /api/internal/notifications/dispatch
                         │  claim_notification_jobs (SKIP LOCKED, reprise des réservations expirées)
                         ▼
                  worker (lib/notifications/worker.ts)
                    1. modèle actif + rendu (notification_templates, variables autorisées)
                    2. adaptateur du canal (providers/registry.ts)
                    3. start_notification_send   ← marqueur « envoi démarré »
                    4. envoi
                    5. complete_notification_job | fail_notification_job
                         │
   fournisseur ─► POST /api/internal/notifications/receipts (accusés signés)
```

Chaque canal est une tâche indépendante : un échec SMTP n'empêche pas le SMS, et inversement.

## Variables d'environnement

| Variable | Rôle |
|---|---|
| `NOTIFICATION_WORKER_SECRET` | Secret du déclenchement (32 caractères minimum) |
| `NOTIFICATION_RECEIPT_SECRET` | Secret de signature des accusés (32 caractères minimum) |
| `EMAIL_PROVIDER` | `smtp` (défaut) |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_SECURE`, `SMTP_USER`, `SMTP_PASSWORD`, `EMAIL_FROM` | SMTP (Mailpit en local : hôte 127.0.0.1, port 54325) |
| `SMS_PROVIDER` | `mock` (simulation, interdite en production) ou `none` (défaut) |

Ne jamais commiter ces valeurs. Un modèle de fichier `.env.example` est prévu au module L.

## Déclenchement automatique

La route accepte `POST` et `GET` avec l'en-tête `Authorization: Bearer <NOTIFICATION_WORKER_SECRET>`.
Plusieurs appels simultanés sont sûrs. Un appel traite jusqu'à 5 lots de 20 tâches (40 s maximum).

- **Local / démonstration** : `npm run worker:loop` (appel toutes les 30 s ; `NOTIFICATION_LOOP_SECONDS` pour changer).
- **Production — choix ouvert (D30)** :
  - cron de l'hébergeur : à vérifier selon le plan (la fréquence minimale dépend de l'offre) ;
  - `pg_cron` + `pg_net` dans Supabase (extensions à activer, appel HTTP vers la route) ;
  - ordonnanceur externe (service de cron HTTP, ou tâche planifiée sur un serveur).
  Aucun de ces choix n'est fait ici ; ils dépendent de l'hébergement retenu.

## Envoi simulé

`SMS_PROVIDER=mock` ne contacte aucun opérateur. La tâche est marquée `delivery_mode = 'simulated'`,
fournisseur `mock-sms`, identifiant `mock-…`. Elle ne peut jamais passer à « delivered » ni recevoir d'accusé.
Pour la démonstration, filtrer l'historique avec `?mode=simulated`.

## Doubles envois et issue inconnue

- Avant d'appeler le fournisseur, le worker enregistre `send_started_at`. S'il ne peut pas l'enregistrer, il n'envoie rien.
- Si le worker s'arrête **avant** ce marqueur, la tâche est reprise automatiquement (aucun message n'est parti).
- S'il s'arrête **après**, le message a peut-être été envoyé : la tâche passe en `failed` / `outcome_unknown`, non rejouable.
  Une coupure SMTP en cours de transmission (délai dépassé, connexion réinitialisée) est traitée de la même façon.
- Pour traiter : `GET /api/admin/notifications?outcome_unknown=true`, vérifier la réception (Mailpit en local,
  tableau de bord du fournisseur en production), puis, si le message n'est pas parti, exécuter en `service_role` :

```sql
select public.requeue_notification_job('<id>', 'Vérifié : non reçu');
```

L'opération est journalisée (`notification.requeued`). Choix à confirmer : D29.

Identifiant stable : l'en-tête `Message-ID` des e-mails vaut `<id-tâche.n°-tentative@domaine>`.

## Accusés de réception

Format interne (indépendant du fournisseur), à envoyer en `POST /api/internal/notifications/receipts` :

```json
{ "provider": "smtp", "provider_message_id": "<…>", "event": "delivered|failed|bounced",
  "occurred_at": "2026-12-09T10:00:00Z", "reason": "facultatif", "metadata": {} }
```

En-têtes : `x-receipt-timestamp` (secondes Unix, ± 5 min) et `x-receipt-signature: sha256=<HMAC-SHA256(secret, "<timestamp>.<corps>")>`.
Un accusé reçu deux fois est accepté sans effet. SMTP ne fournit pas d'accusé de livraison : sans fournisseur
transactionnel, les e-mails restent à l'état « sent ». Un adaptateur par fournisseur (conversion de son webhook vers ce format)
sera à écrire une fois D08 tranchée.

## Modèles de messages

Table `notification_templates` : une version est immuable ; pour modifier un texte, insérer la version suivante puis
l'activer (service_role) :

```sql
insert into public.notification_templates (template_key, channel, version, subject, body_text, body_html)
values ('application.accepted', 'email', 2, '…', '…', '…');
select public.activate_notification_template('application.accepted', 'email', 2);
```

Variables autorisées : `{{message}}`, `{{offer_title}}`, `{{offer_reference}}`. Toute autre variable fait échouer le rendu
(tâche en échec définitif `TEMPLATE_RENDER_ERROR`). Les valeurs sont échappées dans la partie HTML.
Un SMS accentué en UCS-2 est limité à 70 caractères par segment (160 en GSM-7) : garder les SMS courts.

## SMS réel : éléments pour la décision D08

Aucun fournisseur n'est retenu. Points à demander à chaque candidat (informations de tiers recueillies le 9 décembre 2026,
**à vérifier directement auprès des fournisseurs**) :

| Question | Pourquoi |
|---|---|
| Opérateurs couverts au Niger (Airtel, Orange/Zamani, Moov, Niger Telecom/Sonitel) et taux de remise réels | Un fournisseur peut annoncer le pays sans route directe vers tous les opérateurs |
| Identifiant d'expéditeur alphanumérique : enregistrement exigé ou non | Les sources consultées se contredisent (« aucun enregistrement » chez certains, « obligatoire » chez d'autres) |
| Prix par SMS vers le Niger, devise, facturation minimale | Les comparatifs publics divergent fortement (de l'ordre de 0,03 à 0,37 USD par SMS selon la source) |
| Accusés de réception (webhook) et signature | Nécessaires pour l'état « delivered » |
| Hébergement des données et conformité (HAPDP, D-résidence) | Les numéros de téléphone sont des données personnelles |
| Passerelle d'un opérateur local (contrat direct) | Alternative aux agrégateurs internationaux, à étudier avec le ministère |

Les fournisseurs internationaux cités par les comparatifs consultés : Twilio, Plivo, Sinch, Infobip, Bird (MessageBird), D7.

## Vérifications

```bash
npm run test:unit
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -f supabase/tests/module_h_notifications.sql
```

Essai manuel complet (Mailpit à `http://127.0.0.1:54324`) : soumettre une candidature, `npm run worker:loop`,
vérifier l'e-mail reçu, puis `GET /api/admin/notifications`.
