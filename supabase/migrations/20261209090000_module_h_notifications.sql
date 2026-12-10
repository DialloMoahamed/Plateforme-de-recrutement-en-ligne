-- ============================================================
-- Migration — Module H : finalisation des notifications
--
-- 1. Envois simulés identifiés (delivery_mode) : un envoi simulé ne
--    peut jamais être « delivered ».
-- 2. Protection contre les doubles envois : marqueur d'envoi
--    démarré (send_started_at). Un envoi dont l'issue est inconnue
--    (worker interrompu après le début de l'envoi) n'est PAS rejoué
--    automatiquement : il passe en « outcome_unknown » pour décision
--    humaine (requeue_notification_job).
-- 3. Modèles de messages versionnés et immuables.
-- 4. Accusés de réception fournisseur (historique + idempotence).
--
-- Migration additive. Les fonctions de réservation et de
-- finalisation d'origine (migration 010) sont remplacées en
-- conservant leur signature, leurs contrôles et leurs droits.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Colonnes et contraintes des tâches
-- ------------------------------------------------------------
alter table public.notification_jobs
    add column delivery_mode text not null default 'live',
    add column send_started_at timestamptz,
    add column template_version integer;

update public.notification_jobs
set delivery_mode = 'simulated'
where lower(coalesce(provider, '')) like 'mock%';

alter table public.notification_jobs
    add constraint notification_jobs_delivery_mode_check
        check (delivery_mode in ('live', 'simulated')),
    add constraint notification_jobs_simulated_not_delivered_check
        check (delivery_mode <> 'simulated' or status <> 'delivered'),
    add constraint notification_jobs_template_version_check
        check (template_version is null or template_version >= 1);

create index notification_jobs_provider_message_idx
    on public.notification_jobs(provider, provider_message_id)
    where provider_message_id is not null;

create index notification_jobs_outcome_unknown_idx
    on public.notification_jobs(updated_at)
    where last_error_code = 'outcome_unknown';

comment on column public.notification_jobs.delivery_mode is
'live : envoi réel ; simulated : simulation (aucun message réellement émis).';
comment on column public.notification_jobs.send_started_at is
'Début de l''envoi de la tentative en cours. Sert à détecter une issue inconnue.';

-- ------------------------------------------------------------
-- 2. Modèles de messages versionnés
-- ------------------------------------------------------------
create table public.notification_templates (
    id uuid primary key default gen_random_uuid(),
    template_key text not null,
    channel text not null,
    version integer not null,
    subject text,
    body_text text not null,
    body_html text,
    is_active boolean not null default false,
    created_at timestamptz not null default now(),

    constraint notification_templates_unique_version
        unique (template_key, channel, version),
    constraint notification_templates_channel_check
        check (channel in ('email', 'sms')),
    constraint notification_templates_version_check
        check (version >= 1),
    constraint notification_templates_key_check
        check (template_key ~ '^[a-z][a-z0-9_.]{1,99}$'),
    constraint notification_templates_subject_check
        check (
            channel = 'sms'
            or (subject is not null and char_length(btrim(subject)) between 1 and 200)
        ),
    constraint notification_templates_html_check
        check (channel = 'email' or body_html is null),
    constraint notification_templates_body_check
        check (char_length(btrim(body_text)) between 1 and 5000)
);

create unique index notification_templates_one_active_idx
    on public.notification_templates(template_key, channel)
    where is_active;

-- Le contenu d'une version est immuable ; seul is_active change.
create function private.notification_templates_guard()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    if tg_op = 'DELETE' then
        raise exception 'Un modèle de notification ne peut pas être supprimé.';
    end if;

    if new.template_key is distinct from old.template_key
       or new.channel is distinct from old.channel
       or new.version is distinct from old.version
       or new.subject is distinct from old.subject
       or new.body_text is distinct from old.body_text
       or new.body_html is distinct from old.body_html
       or new.created_at is distinct from old.created_at then
        raise exception
            'Le contenu d''une version de modèle est immuable : créez une nouvelle version.';
    end if;

    return new;
end;
$function$;

revoke all on function private.notification_templates_guard()
    from public, anon, authenticated;

create trigger notification_templates_immutable
before update or delete on public.notification_templates
for each row
execute function private.notification_templates_guard();

alter table public.notification_templates enable row level security;

revoke all on table public.notification_templates from anon, authenticated;
grant select on table public.notification_templates to authenticated;

revoke insert, update, delete, truncate
    on table public.notification_templates from service_role;
grant select on table public.notification_templates to service_role;

create policy notification_templates_admin_read
on public.notification_templates
for select
to authenticated
using ((select private.has_permission('notifications.read')));

-- Activation atomique d'une version (désactive les autres).
create function public.activate_notification_template(
    p_template_key text,
    p_channel text,
    p_version integer
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if not exists (
        select 1
        from public.notification_templates
        where template_key = p_template_key
          and channel = p_channel
          and version = p_version
    ) then
        raise exception 'Version de modèle introuvable.';
    end if;

    update public.notification_templates
    set is_active = false
    where template_key = p_template_key
      and channel = p_channel
      and is_active
      and version <> p_version;

    update public.notification_templates
    set is_active = true
    where template_key = p_template_key
      and channel = p_channel
      and version = p_version;

    perform private.write_audit_log(
        'notification.template_activated',
        'notification_template',
        null,
        pg_catalog.jsonb_build_object(
            'template_key', p_template_key,
            'channel', p_channel,
            'version', p_version
        )
    );
end;
$function$;

revoke all on function public.activate_notification_template(text, text, integer)
    from public, anon, authenticated;
grant execute on function public.activate_notification_template(text, text, integer)
    to service_role;

-- Version 1 des modèles : reprend les textes qui étaient dans le worker.
-- Textes PROVISOIRES à faire valider par le client (D28).
insert into public.notification_templates
    (template_key, channel, version, subject, body_text, body_html, is_active)
select
    'application.' || s.status,
    'email',
    1,
    s.label || ' — {{offer_reference}}',
    E'Bonjour,\n\n{{message}}\n\nOffre : {{offer_title}}\nRéférence : {{offer_reference}}\n\n'
        || 'Ce message est envoyé automatiquement par la plateforme de recrutement.',
    '<!doctype html><html lang="fr"><head><meta charset="utf-8">'
        || '<meta name="viewport" content="width=device-width, initial-scale=1">'
        || '<title>' || s.label || '</title></head>'
        || '<body style="font-family: Arial, sans-serif; color: #222; line-height: 1.6;">'
        || '<main style="max-width: 600px; margin: 24px auto; padding: 24px;">'
        || '<h2>' || s.label || '</h2><p>Bonjour,</p><p>{{message}}</p>'
        || '<p><strong>Offre :</strong> {{offer_title}}</p>'
        || '<p><strong>Référence :</strong> {{offer_reference}}</p><hr>'
        || '<p style="font-size: 12px; color: #666;">Ce message est envoyé automatiquement '
        || 'par la plateforme de recrutement. Merci de ne pas répondre à cet e-mail.</p>'
        || '</main></body></html>',
    true
from (values
    ('submitted', 'Candidature reçue'),
    ('under_review', 'Dossier en cours d''examen'),
    ('shortlisted', 'Candidature présélectionnée'),
    ('waitlisted', 'Candidature sur liste d''attente'),
    ('accepted', 'Candidature retenue'),
    ('rejected', 'Décision concernant votre candidature')
) as s(status, label);

-- SMS : texte volontairement générique (aucun détail de décision par SMS).
insert into public.notification_templates
    (template_key, channel, version, subject, body_text, is_active)
select
    'application.' || s.status,
    'sms',
    1,
    null,
    case s.status
        when 'submitted' then
            'Recrutement : votre candidature {{offer_reference}} a bien été enregistrée.'
        else
            'Recrutement : votre candidature {{offer_reference}} a été mise à jour. '
            || 'Connectez-vous pour consulter le détail.'
    end,
    true
from (values
    ('submitted'), ('under_review'), ('shortlisted'),
    ('waitlisted'), ('accepted'), ('rejected')
) as s(status);

-- ------------------------------------------------------------
-- 3. Historique des accusés de réception
-- ------------------------------------------------------------
create table public.notification_delivery_events (
    id uuid primary key default gen_random_uuid(),
    notification_id uuid not null
        references public.notification_jobs(id) on delete restrict,
    provider text not null,
    provider_message_id text not null,
    event text not null,
    occurred_at timestamptz not null,
    received_at timestamptz not null default now(),
    reason text,
    metadata jsonb not null default '{}'::jsonb,
    receipt_key text not null,

    constraint notification_delivery_events_receipt_unique
        unique (receipt_key),
    constraint notification_delivery_events_event_check
        check (event in ('delivered', 'failed', 'bounced')),
    constraint notification_delivery_events_metadata_check
        check (
            jsonb_typeof(metadata) = 'object'
            and octet_length(metadata::text) <= 4000
        ),
    constraint notification_delivery_events_reason_check
        check (reason is null or char_length(reason) <= 500)
);

create index notification_delivery_events_notification_idx
    on public.notification_delivery_events(notification_id, occurred_at);

alter table public.notification_delivery_events enable row level security;

revoke all on table public.notification_delivery_events from anon, authenticated;
grant select on table public.notification_delivery_events to authenticated;

revoke insert, update, delete, truncate
    on table public.notification_delivery_events from service_role;
grant select on table public.notification_delivery_events to service_role;

create policy notification_delivery_events_admin_read
on public.notification_delivery_events
for select
to authenticated
using ((select private.has_permission('notifications.read')));

create function private.notification_delivery_events_immutable()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    raise exception 'L''historique des accusés de réception est immuable.';
end;
$function$;

revoke all on function private.notification_delivery_events_immutable()
    from public, anon, authenticated;

create trigger notification_delivery_events_no_change
before update or delete on public.notification_delivery_events
for each row
execute function private.notification_delivery_events_immutable();

-- ------------------------------------------------------------
-- 4. Réservation : issue inconnue = pas de rejeu automatique
-- ------------------------------------------------------------
create or replace function public.claim_notification_jobs(
    p_limit integer default 20,
    p_worker_id text default 'notification-worker'
)
returns setof public.notification_jobs
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_expired public.notification_jobs%rowtype;
begin
    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if p_limit is null or p_limit < 1 or p_limit > 100 then
        raise exception
            'La taille du lot doit être comprise entre 1 et 100.';
    end if;

    if p_worker_id is null
       or pg_catalog.char_length(pg_catalog.btrim(p_worker_id))
          not between 1 and 100 then
        raise exception 'Identifiant de worker invalide.';
    end if;

    -- Récupérer les tâches laissées par un worker interrompu.
    for v_expired in
        select *
        from public.notification_jobs
        where status = 'processing'
          and locked_at < (pg_catalog.now() - interval '10 minutes')
        order by locked_at
        for update skip locked
    loop
        if v_expired.send_started_at is not null then
            -- L'envoi avait commencé : on ignore s'il a abouti. Pour ne
            -- pas risquer un doublon, aucun rejeu automatique.
            insert into public.notification_attempts (
                notification_id, attempt_number, provider, result,
                error_code, error_message, response_metadata
            )
            values (
                v_expired.id,
                v_expired.attempt_count,
                coalesce(v_expired.provider, 'worker'),
                'failed',
                'outcome_unknown',
                'The worker stopped after starting the send: delivery outcome unknown.',
                pg_catalog.jsonb_build_object(
                    'worker_id', v_expired.locked_by,
                    'send_started_at', v_expired.send_started_at
                )
            )
            on conflict (notification_id, attempt_number) do nothing;

            update public.notification_jobs
            set
                status = 'failed',
                retryable = false,
                locked_at = null,
                locked_by = null,
                last_error_code = 'outcome_unknown',
                last_error = 'Delivery outcome unknown: manual review required before any resend.',
                next_attempt_at = pg_catalog.now(),
                updated_at = pg_catalog.now()
            where id = v_expired.id;
        else
            -- Rien n'avait été envoyé : reprise sûre.
            if v_expired.attempt_count > 0 then
                insert into public.notification_attempts (
                    notification_id, attempt_number, provider, result,
                    error_code, error_message, response_metadata
                )
                values (
                    v_expired.id,
                    v_expired.attempt_count,
                    coalesce(v_expired.provider, 'worker'),
                    'failed',
                    'worker_lease_expired',
                    'The worker lease expired before reporting an outcome.',
                    pg_catalog.jsonb_build_object(
                        'worker_id', v_expired.locked_by,
                        'locked_at', v_expired.locked_at
                    )
                )
                on conflict (notification_id, attempt_number) do nothing;
            end if;

            update public.notification_jobs
            set
                status = 'failed',
                retryable = (retryable and attempt_count < max_attempts),
                locked_at = null,
                locked_by = null,
                last_error_code = 'worker_lease_expired',
                last_error = 'The worker lease expired before reporting an outcome.',
                next_attempt_at = pg_catalog.now(),
                updated_at = pg_catalog.now()
            where id = v_expired.id;
        end if;
    end loop;

    return query
    with selected_jobs as (
        select id
        from public.notification_jobs
        where status in ('queued', 'failed')
          and retryable = true
          and attempt_count < max_attempts
          and next_attempt_at <= pg_catalog.now()
        order by next_attempt_at, created_at
        for update skip locked
        limit p_limit
    )
    update public.notification_jobs as job
    set
        status = 'processing',
        attempt_count = job.attempt_count + 1,
        locked_at = pg_catalog.now(),
        locked_by = p_worker_id,
        send_started_at = null,
        updated_at = pg_catalog.now()
    from selected_jobs
    where job.id = selected_jobs.id
    returning job.*;
end;
$function$;

revoke all on function public.claim_notification_jobs(integer, text)
    from public, anon, authenticated;
grant execute on function public.claim_notification_jobs(integer, text)
    to service_role;

-- ------------------------------------------------------------
-- 5. Début d'envoi (à appeler juste avant le fournisseur)
-- ------------------------------------------------------------
create function public.start_notification_send(
    p_notification_id uuid,
    p_worker_id text,
    p_template_version integer default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if p_worker_id is null
       or pg_catalog.char_length(pg_catalog.btrim(p_worker_id))
          not between 1 and 100 then
        raise exception 'Identifiant de worker invalide.';
    end if;

    update public.notification_jobs
    set
        send_started_at = pg_catalog.clock_timestamp(),
        template_version = p_template_version,
        updated_at = pg_catalog.clock_timestamp()
    where id = p_notification_id
      and status = 'processing'
      and locked_by = p_worker_id
      and send_started_at is null;

    if not found then
        raise exception
            'Envoi non démarré : tâche introuvable, réservation d''un autre worker ou envoi déjà démarré.';
    end if;
end;
$function$;

revoke all on function public.start_notification_send(uuid, text, integer)
    from public, anon, authenticated;
grant execute on function public.start_notification_send(uuid, text, integer)
    to service_role;

-- ------------------------------------------------------------
-- 6. Finalisation : mode simulé identifié, jamais « delivered »
-- ------------------------------------------------------------
create or replace function public.complete_notification_job(
    p_notification_id uuid,
    p_worker_id text,
    p_provider text,
    p_provider_message_id text default null,
    p_result text default 'sent',
    p_response_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_job public.notification_jobs%rowtype;
    v_metadata jsonb;
    v_mode text;
begin
    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if p_provider is null
       or pg_catalog.char_length(pg_catalog.btrim(p_provider))
          not between 1 and 100 then
        raise exception 'Fournisseur de notification invalide.';
    end if;

    if p_worker_id is null
       or pg_catalog.char_length(pg_catalog.btrim(p_worker_id))
          not between 1 and 100 then
        raise exception 'Identifiant de worker invalide.';
    end if;

    if p_result not in ('sent', 'delivered') then
        raise exception 'Résultat d''envoi invalide.';
    end if;

    if p_result = 'delivered'
       and nullif(pg_catalog.btrim(p_provider_message_id), '') is null then
        raise exception
            'Un identifiant fournisseur est obligatoire pour confirmer une livraison.';
    end if;

    v_metadata := coalesce(p_response_metadata, '{}'::jsonb);

    if jsonb_typeof(v_metadata) <> 'object' then
        raise exception
            'Les métadonnées de réponse doivent être un objet JSON.';
    end if;

    v_mode := case
        when pg_catalog.lower(pg_catalog.btrim(p_provider)) like 'mock%'
          or coalesce(v_metadata ->> 'simulated', '') = 'true'
        then 'simulated'
        else 'live'
    end;

    if p_result = 'delivered' and v_mode = 'simulated' then
        raise exception 'Une notification simulée ne peut pas être livrée.';
    end if;

    select *
    into v_job
    from public.notification_jobs
    where id = p_notification_id
      and status = 'processing'
      and locked_by = p_worker_id
    for update;

    if not found then
        raise exception
            'Tâche introuvable ou réservation appartenant à un autre worker.';
    end if;

    insert into public.notification_attempts (
        notification_id, attempt_number, provider, result,
        provider_message_id, response_metadata
    )
    values (
        v_job.id,
        v_job.attempt_count,
        pg_catalog.btrim(p_provider),
        p_result,
        nullif(pg_catalog.btrim(p_provider_message_id), ''),
        v_metadata
    );

    update public.notification_jobs
    set
        status = p_result,
        retryable = false,
        delivery_mode = v_mode,
        provider = pg_catalog.btrim(p_provider),
        provider_message_id = nullif(pg_catalog.btrim(p_provider_message_id), ''),
        sent_at = coalesce(sent_at, pg_catalog.clock_timestamp()),
        delivered_at = case
            when p_result = 'delivered' then pg_catalog.clock_timestamp()
            else delivered_at
        end,
        locked_at = null,
        locked_by = null,
        last_error = null,
        last_error_code = null,
        updated_at = pg_catalog.clock_timestamp()
    where id = v_job.id;
end;
$function$;

revoke all on function public.complete_notification_job(
    uuid, text, text, text, text, jsonb
) from public, anon, authenticated;
grant execute on function public.complete_notification_job(
    uuid, text, text, text, text, jsonb
) to service_role;

-- ------------------------------------------------------------
-- 7. Accusés de réception du fournisseur (idempotents)
-- ------------------------------------------------------------
create function public.apply_notification_delivery_receipt(
    p_provider text,
    p_provider_message_id text,
    p_event text,
    p_occurred_at timestamptz,
    p_reason text default null,
    p_metadata jsonb default '{}'::jsonb
)
returns text
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_job public.notification_jobs%rowtype;
    v_key text;
    v_metadata jsonb;
    v_inserted uuid;
begin
    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if nullif(pg_catalog.btrim(p_provider), '') is null
       or nullif(pg_catalog.btrim(p_provider_message_id), '') is null then
        raise exception 'Fournisseur et identifiant de message obligatoires.';
    end if;

    if p_event not in ('delivered', 'failed', 'bounced') then
        raise exception 'Événement de livraison invalide.';
    end if;

    if p_occurred_at is null
       or p_occurred_at > pg_catalog.now() + interval '5 minutes' then
        raise exception 'Date d''événement invalide.';
    end if;

    v_metadata := coalesce(p_metadata, '{}'::jsonb);

    if jsonb_typeof(v_metadata) <> 'object' then
        raise exception 'Les métadonnées doivent être un objet JSON.';
    end if;

    select *
    into v_job
    from public.notification_jobs
    where provider = pg_catalog.btrim(p_provider)
      and provider_message_id = pg_catalog.btrim(p_provider_message_id)
    for update;

    if not found then
        raise exception using
            errcode = 'P0002',
            message = 'Notification introuvable pour cet identifiant fournisseur.';
    end if;

    if v_job.delivery_mode = 'simulated' then
        raise exception 'Accusé refusé : cette notification est simulée.';
    end if;

    v_key := pg_catalog.encode(
        pg_catalog.sha256(pg_catalog.convert_to(
            pg_catalog.btrim(p_provider) || '|'
            || pg_catalog.btrim(p_provider_message_id) || '|'
            || p_event || '|'
            || pg_catalog.to_char(
                p_occurred_at at time zone 'UTC',
                'YYYY-MM-DD"T"HH24:MI:SS.US'
            ),
            'UTF8'
        )),
        'hex'
    );

    insert into public.notification_delivery_events (
        notification_id, provider, provider_message_id, event,
        occurred_at, reason, metadata, receipt_key
    )
    values (
        v_job.id,
        pg_catalog.btrim(p_provider),
        pg_catalog.btrim(p_provider_message_id),
        p_event,
        p_occurred_at,
        pg_catalog.left(p_reason, 500),
        v_metadata,
        v_key
    )
    on conflict (receipt_key) do nothing
    returning id into v_inserted;

    if v_inserted is null then
        return 'duplicate';
    end if;

    -- Seul un envoi « sent » évolue ; les autres états restent inchangés
    -- (l'événement est tout de même conservé dans l'historique).
    if v_job.status = 'sent' then
        if p_event = 'delivered' then
            update public.notification_jobs
            set
                status = 'delivered',
                retryable = false,
                delivered_at = p_occurred_at,
                updated_at = pg_catalog.clock_timestamp()
            where id = v_job.id;

            update public.notification_attempts
            set
                result = 'delivered',
                response_metadata = response_metadata || v_metadata
            where notification_id = v_job.id
              and attempt_number = v_job.attempt_count;
        else
            update public.notification_jobs
            set
                status = 'failed',
                retryable = false,
                last_error_code = p_event,
                last_error = pg_catalog.left(
                    coalesce(p_reason, 'Provider reported a delivery failure.'),
                    2000
                ),
                updated_at = pg_catalog.clock_timestamp()
            where id = v_job.id;

            update public.notification_attempts
            set
                result = 'failed',
                error_code = p_event,
                error_message = pg_catalog.left(p_reason, 2000),
                response_metadata = response_metadata || v_metadata
            where notification_id = v_job.id
              and attempt_number = v_job.attempt_count;
        end if;
    end if;

    return 'applied';
end;
$function$;

revoke all on function public.apply_notification_delivery_receipt(
    text, text, text, timestamptz, text, jsonb
) from public, anon, authenticated;
grant execute on function public.apply_notification_delivery_receipt(
    text, text, text, timestamptz, text, jsonb
) to service_role;

-- ------------------------------------------------------------
-- 8. Remise en file explicite après vérification humaine
-- ------------------------------------------------------------
create function public.requeue_notification_job(
    p_notification_id uuid,
    p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_job public.notification_jobs%rowtype;
begin
    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if nullif(pg_catalog.btrim(p_reason), '') is null then
        raise exception 'Un motif est obligatoire pour remettre une notification en file.';
    end if;

    select *
    into v_job
    from public.notification_jobs
    where id = p_notification_id
    for update;

    if not found then
        raise exception 'Notification introuvable.';
    end if;

    if v_job.status <> 'failed' then
        raise exception 'Seule une notification en échec peut être remise en file.';
    end if;

    update public.notification_jobs
    set
        status = 'queued',
        retryable = true,
        attempt_count = least(attempt_count, max_attempts - 1),
        next_attempt_at = pg_catalog.now(),
        send_started_at = null,
        updated_at = pg_catalog.now()
    where id = v_job.id;

    perform private.write_audit_log(
        'notification.requeued',
        'notification_job',
        v_job.id,
        pg_catalog.jsonb_build_object(
            'previous_error_code', v_job.last_error_code,
            'reason', pg_catalog.left(pg_catalog.btrim(p_reason), 300)
        )
    );
end;
$function$;

revoke all on function public.requeue_notification_job(uuid, text)
    from public, anon, authenticated;
grant execute on function public.requeue_notification_job(uuid, text)
    to service_role;
