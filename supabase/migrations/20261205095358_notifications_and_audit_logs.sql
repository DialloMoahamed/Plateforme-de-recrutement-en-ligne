
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 006 : Notifications et traçabilité
-- ============================================================

begin;


-- ============================================================
-- 1. PRÉFÉRENCE DE NOTIFICATION DU CANDIDAT
-- ============================================================

alter table public.profiles
add column notification_channel_preference text
not null default 'email';

alter table public.profiles
add constraint profiles_notification_preference_check
check (
    notification_channel_preference in ('email', 'sms', 'both')
);

grant update (notification_channel_preference)
on public.profiles to authenticated;


create or replace function private.validate_notification_preference()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if new.notification_channel_preference
       in ('email', 'both')
       and new.email_verified_at is null then
        raise exception
            'Vous devez vérifier votre adresse e-mail avant de choisir ce canal.';
    end if;

    if new.notification_channel_preference
       in ('sms', 'both')
       and new.phone_verified_at is null then
        raise exception
            'Vous devez vérifier votre numéro de téléphone avant de choisir ce canal.';
    end if;

    return new;
end;
$function$;

revoke all on function private.validate_notification_preference()
from public, anon, authenticated;

create trigger profiles_notification_preference_guard
before update of notification_channel_preference
on public.profiles
for each row
execute function private.validate_notification_preference();


-- ============================================================
-- 2. FILE D'ATTENTE DES NOTIFICATIONS
-- ============================================================

create table public.notification_jobs (
    id uuid primary key default gen_random_uuid(),

    candidate_id uuid not null
        references auth.users(id) on delete restrict,

    application_id uuid not null
        references public.applications(id) on delete restrict,

    event_type text not null,

    application_status text not null,

    channel text not null,

    recipient_address text not null,

    template_key text not null,

    payload jsonb not null default '{}'::jsonb,

    -- Gestion de l'envoi.
    status text not null default 'queued',

    attempt_count integer not null default 0,
    max_attempts integer not null default 5,

    next_attempt_at timestamptz not null default now(),

    locked_at timestamptz,
    locked_by text,

    provider text,
    provider_message_id text,

    last_error text,

    sent_at timestamptz,
    delivered_at timestamptz,

    idempotency_key text not null unique,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint notification_jobs_event_type_check
        check (
            event_type in (
                'application_submitted',
                'application_status_changed'
            )
        ),

    constraint notification_jobs_status_value_check
        check (
            application_status in (
                'submitted',
                'under_review',
                'shortlisted',
                'waitlisted',
                'accepted',
                'rejected'
            )
        ),

    constraint notification_jobs_channel_check
        check (channel in ('email', 'sms')),

    constraint notification_jobs_delivery_status_check
        check (
            status in (
                'queued',
                'processing',
                'sent',
                'delivered',
                'failed',
                'cancelled'
            )
        ),

    constraint notification_jobs_attempt_count_check
        check (
            attempt_count >= 0
            and max_attempts between 1 and 10
            and attempt_count <= max_attempts
        ),

    constraint notification_jobs_recipient_check
        check (
            char_length(btrim(recipient_address)) between 3 and 320
        ),

    constraint notification_jobs_payload_check
        check (jsonb_typeof(payload) = 'object'),

    constraint notification_jobs_idempotency_check
        check (char_length(btrim(idempotency_key)) > 0),

    constraint notification_jobs_sent_check
        check (
            sent_at is null
            or status in ('sent', 'delivered')
        ),

    constraint notification_jobs_delivered_check
        check (
            delivered_at is null
            or status = 'delivered'
        )
);

create index notification_jobs_queue_idx
    on public.notification_jobs(status, next_attempt_at, created_at)
    where status in ('queued', 'failed', 'processing');

create index notification_jobs_candidate_idx
    on public.notification_jobs(candidate_id, created_at desc);

create index notification_jobs_application_idx
    on public.notification_jobs(application_id);


-- ============================================================
-- 3. HISTORIQUE DES TENTATIVES D'ENVOI
-- ============================================================

create table public.notification_attempts (
    id uuid primary key default gen_random_uuid(),

    notification_id uuid not null
        references public.notification_jobs(id) on delete restrict,

    attempt_number integer not null,

    provider text not null,

    result text not null,

    provider_message_id text,

    error_code text,
    error_message text,

    response_metadata jsonb not null default '{}'::jsonb,

    attempted_at timestamptz not null default now(),

    constraint notification_attempts_number_check
        check (attempt_number > 0),

    constraint notification_attempts_result_check
        check (
            result in ('sent', 'delivered', 'failed')
        ),

    constraint notification_attempts_metadata_check
        check (
            jsonb_typeof(response_metadata) = 'object'
        ),

    unique (notification_id, attempt_number)
);

create index notification_attempts_notification_idx
    on public.notification_attempts(notification_id, attempted_at desc);


-- ============================================================
-- 4. CENTRE DE NOTIFICATIONS DES CANDIDATS
-- ============================================================

create table public.candidate_notifications (
    id uuid primary key default gen_random_uuid(),

    candidate_id uuid not null
        references auth.users(id) on delete restrict,

    application_id uuid not null
        references public.applications(id) on delete restrict,

    event_type text not null,

    title text not null,

    message text not null,

    read_at timestamptz,

    created_at timestamptz not null default now(),

    constraint candidate_notifications_event_check
        check (
            event_type in (
                'submitted',
                'under_review',
                'shortlisted',
                'waitlisted',
                'accepted',
                'rejected'
            )
        ),

    constraint candidate_notifications_title_check
        check (
            char_length(btrim(title)) between 1 and 200
        ),

    constraint candidate_notifications_message_check
        check (
            char_length(btrim(message)) between 1 and 2000
        ),

    unique (application_id, event_type)
);

create index candidate_notifications_candidate_idx
    on public.candidate_notifications(candidate_id, created_at desc);

create index candidate_notifications_unread_idx
    on public.candidate_notifications(candidate_id, created_at desc)
    where read_at is null;


-- ============================================================
-- 5. JOURNAL DES ACTIONS ADMINISTRATIVES
-- ============================================================

create table public.audit_logs (
    id bigint generated always as identity primary key,

    actor_id uuid
        references auth.users(id) on delete set null,

    actor_type text not null,

    action text not null,

    entity_type text not null,

    entity_id uuid,

    metadata jsonb not null default '{}'::jsonb,

    created_at timestamptz not null default now(),

    constraint audit_logs_actor_type_check
        check (actor_type in ('user', 'system')),

    constraint audit_logs_action_check
        check (char_length(btrim(action)) between 2 and 100),

    constraint audit_logs_entity_type_check
        check (char_length(btrim(entity_type)) between 2 and 100),

    constraint audit_logs_metadata_check
        check (jsonb_typeof(metadata) = 'object'),

    constraint audit_logs_actor_check
        check (
            (actor_type = 'user' and actor_id is not null)
            or
            (actor_type = 'system' and actor_id is null)
        )
);

create index audit_logs_created_at_idx
    on public.audit_logs(created_at desc);

create index audit_logs_actor_idx
    on public.audit_logs(actor_id, created_at desc);

create index audit_logs_entity_idx
    on public.audit_logs(entity_type, entity_id, created_at desc);

create index audit_logs_action_idx
    on public.audit_logs(action, created_at desc);


-- ============================================================
-- 6. MISE À JOUR AUTOMATIQUE DES DATES
-- ============================================================

create trigger notification_jobs_updated_at
before update on public.notification_jobs
for each row
execute function private.set_updated_at();


-- ============================================================
-- 8. FONCTION PRIVÉE D'ENREGISTREMENT DES ACTIONS
-- ============================================================

create or replace function private.write_audit_log(
    p_action text,
    p_entity_type text,
    p_entity_id uuid,
    p_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
begin
    v_actor_id := (select auth.uid());

    insert into public.audit_logs (
        actor_id,
        actor_type,
        action,
        entity_type,
        entity_id,
        metadata
    )
    values (
        v_actor_id,
        case
            when v_actor_id is null then 'system'
            else 'user'
        end,
        p_action,
        p_entity_type,
        p_entity_id,
        coalesce(p_metadata, '{}'::jsonb)
    );
end;
$function$;

revoke all on function private.write_audit_log(
    text, text, uuid, jsonb
) from public, anon, authenticated;


-- ============================================================
-- 9. JOURNALISER LES OFFRES
-- ============================================================

create or replace function private.audit_recruitment_offer()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if tg_op = 'INSERT' then

        perform private.write_audit_log(
            'offer.created',
            'recruitment_offer',
            new.id,
            jsonb_build_object(
                'reference', new.reference,
                'title', new.title,
                'status', new.status
            )
        );

    elsif tg_op = 'UPDATE' then

        perform private.write_audit_log(
            'offer.updated',
            'recruitment_offer',
            new.id,
            jsonb_build_object(
                'reference', new.reference,
                'title', new.title,
                'old_status', old.status,
                'new_status', new.status,
                'opens_at', new.opens_at,
                'closes_at', new.closes_at
            )
        );

    end if;

    return new;
end;
$function$;

revoke all on function private.audit_recruitment_offer()
from public, anon, authenticated;

create trigger recruitment_offers_audit
after insert or update
on public.recruitment_offers
for each row
execute function private.audit_recruitment_offer();


-- ============================================================
-- 10. JOURNALISER LES CHANGEMENTS DE CANDIDATURE
-- ============================================================

create or replace function private.audit_application_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if old.status is distinct from new.status then

        perform private.write_audit_log(
            'application.status_changed',
            'application',
            new.id,
            jsonb_build_object(
                'old_status', old.status,
                'new_status', new.status,
                'candidate_id', new.candidate_id,
                'offer_id', new.offer_id
            )
        );

    end if;

    return new;
end;
$function$;

revoke all on function private.audit_application_status()
from public, anon, authenticated;

create trigger applications_audit_status
after update of status
on public.applications
for each row
execute function private.audit_application_status();


-- ============================================================
-- 11. JOURNALISER LES ATTRIBUTIONS
-- ============================================================

create or replace function private.audit_application_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if tg_op = 'INSERT' then

        perform private.write_audit_log(
            'application.assignment_created',
            'application_assignment',
            new.id,
            jsonb_build_object(
                'application_id', new.application_id,
                'assigned_user_id', new.user_id,
                'assignment_type', new.assignment_type
            )
        );

        return new;

    elsif tg_op = 'UPDATE' then

        perform private.write_audit_log(
            'application.assignment_updated',
            'application_assignment',
            new.id,
            jsonb_build_object(
                'application_id', new.application_id,
                'old_user_id', old.user_id,
                'new_user_id', new.user_id,
                'old_type', old.assignment_type,
                'new_type', new.assignment_type,
                'old_active', old.is_active,
                'new_active', new.is_active
            )
        );

        return new;

    elsif tg_op = 'DELETE' then

        perform private.write_audit_log(
            'application.assignment_deleted',
            'application_assignment',
            old.id,
            jsonb_build_object(
                'application_id', old.application_id,
                'assigned_user_id', old.user_id,
                'assignment_type', old.assignment_type
            )
        );

        return old;
    end if;

    return null;
end;
$function$;

revoke all on function private.audit_application_assignment()
from public, anon, authenticated;

create trigger application_assignments_audit
after insert or update or delete
on public.application_assignments
for each row
execute function private.audit_application_assignment();


-- ============================================================
-- 12. JOURNALISER LES OBSERVATIONS INTERNES
-- ============================================================

create or replace function private.audit_internal_comment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    perform private.write_audit_log(
        'application.internal_comment_created',
        'internal_comment',
        new.id,
        jsonb_build_object(
            'application_id', new.application_id,
            'created_by', new.created_by
        )
    );

    return new;
end;
$function$;

revoke all on function private.audit_internal_comment()
from public, anon, authenticated;

create trigger internal_comments_audit
after insert on public.internal_comments
for each row
execute function private.audit_internal_comment();


-- ============================================================
-- 13. JOURNALISER LES ÉVALUATIONS SOUMISES
-- ============================================================

create or replace function private.audit_evaluation_submission()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if old.status is distinct from new.status
       and new.status = 'submitted' then

        perform private.write_audit_log(
            'evaluation.submitted',
            'evaluation',
            new.id,
            jsonb_build_object(
                'application_id', new.application_id,
                'evaluator_id', new.evaluator_id
            )
        );

    end if;

    return new;
end;
$function$;

revoke all on function private.audit_evaluation_submission()
from public, anon, authenticated;

create trigger evaluations_audit_submission
after update of status
on public.evaluations
for each row
execute function private.audit_evaluation_submission();


-- ============================================================
-- 14. JOURNALISER LES DÉCISIONS FINALES
-- ============================================================

create or replace function private.audit_application_decision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    perform private.write_audit_log(
        'application.final_decision',
        'application_decision',
        new.application_id,
        jsonb_build_object(
            'decision_id', new.id,
            'decision', new.decision,
            'previous_status', new.previous_status,
            'decided_by', new.decided_by
        )
    );

    return new;
end;
$function$;

revoke all on function private.audit_application_decision()
from public, anon, authenticated;

create trigger application_decisions_audit
after insert on public.application_decisions
for each row
execute function private.audit_application_decision();


-- ============================================================
-- 15. JOURNALISER LES ATTRIBUTIONS DE RÔLES
-- ============================================================

create or replace function private.audit_user_role_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if tg_op = 'INSERT' then

        perform private.write_audit_log(
            'user.role_assigned',
            'user_role',
            new.user_id,
            jsonb_build_object(
                'role_code', new.role_code,
                'assigned_by', new.assigned_by
            )
        );

        return new;

    elsif tg_op = 'DELETE' then

        perform private.write_audit_log(
            'user.role_removed',
            'user_role',
            old.user_id,
            jsonb_build_object(
                'role_code', old.role_code
            )
        );

        return old;
    end if;

    return null;
end;
$function$;

revoke all on function private.audit_user_role_change()
from public, anon, authenticated;

create trigger user_roles_audit
after insert or delete
on public.user_roles
for each row
execute function private.audit_user_role_change();


-- ============================================================
-- 16. ACTIVER RLS SUR LES NOUVELLES TABLES
-- ============================================================

alter table public.notification_jobs
    enable row level security;

alter table public.notification_attempts
    enable row level security;

alter table public.candidate_notifications
    enable row level security;

alter table public.audit_logs
    enable row level security;


-- ============================================================
-- 17. PRIVILÈGES SQL
-- ============================================================

-- Les files d'attente et tentatives sont réservées au backend.
revoke all on public.notification_jobs,
    public.notification_attempts
from anon, authenticated;

grant select, insert, update
on public.notification_jobs,
   public.notification_attempts
to service_role;


-- Le candidat peut consulter ses notifications et
-- modifier uniquement la date de lecture.
revoke all on public.candidate_notifications
from anon, authenticated;

grant select on public.candidate_notifications
to authenticated;

grant update (read_at)
on public.candidate_notifications
to authenticated;


-- Les journaux sont consultables uniquement par les profils
-- auxquels la permission audit_logs.read a été accordée.
revoke all on public.audit_logs
from anon, authenticated;

grant select on public.audit_logs
to authenticated;

grant select on public.notification_jobs,
    public.notification_attempts
to authenticated;


-- ============================================================
-- 18. RESTRICTION DE LA PERMISSION D'AUDIT
-- ============================================================

-- Un observateur ne doit pas consulter le journal global
-- des opérations administratives.
delete from public.role_permissions
where role_code = 'observer'
and permission_code in (
    'audit_logs.read',
    'notifications.read'
);


-- ============================================================
-- 19. RLS DU CENTRE DE NOTIFICATIONS
-- ============================================================

create policy candidate_notifications_read_own
on public.candidate_notifications
for select
to authenticated
using (
    candidate_id = (select auth.uid())
);

create policy candidate_notifications_mark_read_own
on public.candidate_notifications
for update
to authenticated
using (
    candidate_id = (select auth.uid())
)
with check (
    candidate_id = (select auth.uid())
);


-- ============================================================
-- 20. RLS DU JOURNAL D'AUDIT
-- ============================================================

create policy audit_logs_read_authorized
on public.audit_logs
for select
to authenticated
using (
    (select private.has_permission('audit_logs.read'))
);


-- Les administrateurs autorisés peuvent consulter
-- l'historique des notifications et des tentatives.

create policy notification_jobs_admin_read
on public.notification_jobs
for select
to authenticated
using (
    (select private.has_permission('notifications.read'))
);

create policy notification_attempts_admin_read
on public.notification_attempts
for select
to authenticated
using (
    (select private.has_permission('notifications.read'))
);


-- ============================================================
-- 21. CRÉATION AUTOMATIQUE DES NOTIFICATIONS
-- ============================================================

create or replace function private.enqueue_application_notifications()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_profile public.profiles%rowtype;

    v_offer_reference text;
    v_offer_title text;

    v_event_type text;
    v_template_key text;

    v_title text;
    v_message text;

    v_email_enabled boolean;
    v_sms_enabled boolean;
begin
    -- Ne traiter que les vrais changements de statut.
    if old.status is not distinct from new.status then
        return new;
    end if;

    select *
    into v_profile
    from public.profiles
    where id = new.candidate_id;

    v_offer_reference := coalesce(
        new.offer_snapshot ->> 'reference',
        'offre'
    );

    v_offer_title := coalesce(
        new.offer_snapshot ->> 'title',
        'votre offre'
    );

    v_event_type := case
        when new.status = 'submitted'
            then 'application_submitted'
        else 'application_status_changed'
    end;

    v_template_key := 'application.' || new.status;

    -- Messages réservés au candidat.
    v_title := case new.status
        when 'submitted' then 'Candidature reçue'
        when 'under_review' then 'Dossier en cours d''examen'
        when 'shortlisted' then 'Candidature présélectionnée'
        when 'waitlisted' then 'Candidature sur liste d''attente'
        when 'accepted' then 'Candidature retenue'
        when 'rejected' then 'Résultat de votre candidature'
        else 'Mise à jour de votre candidature'
    end;

    v_message := coalesce(
        nullif(pg_catalog.btrim(new.status_message), ''),
        case new.status
            when 'submitted' then
                'Votre candidature pour '
                || v_offer_title
                || ' ('
                || v_offer_reference
                || ') a été enregistrée. Votre dossier est désormais verrouillé.'

            when 'under_review' then
                'Votre dossier pour '
                || v_offer_title
                || ' est actuellement en cours d''examen.'

            when 'shortlisted' then
                'Votre candidature pour '
                || v_offer_title
                || ' a été présélectionnée.'

            when 'waitlisted' then
                'Votre candidature pour '
                || v_offer_title
                || ' a été placée sur liste d''attente.'

            when 'accepted' then
                'Votre candidature pour '
                || v_offer_title
                || ' a été retenue.'

            when 'rejected' then
                'La décision concernant votre candidature pour '
                || v_offer_title
                || ' est désormais disponible.'

            else
                'Le statut de votre candidature a été mis à jour.'
        end
    );

    -- Toujours créer une notification dans l'espace candidat.
    insert into public.candidate_notifications (
        candidate_id,
        application_id,
        event_type,
        title,
        message
    )
    values (
        new.candidate_id,
        new.id,
        new.status,
        v_title,
        v_message
    )
    on conflict (application_id, event_type) do nothing;


    if v_profile.id is null then
        return new;
    end if;

    v_email_enabled :=
        v_profile.notification_channel_preference
        in ('email', 'both');

    v_sms_enabled :=
        v_profile.notification_channel_preference
        in ('sms', 'both');


    -- Enregistrer une tâche e-mail si l'adresse est vérifiée.
    if v_email_enabled
       and v_profile.email_verified_at is not null
       and nullif(pg_catalog.btrim(v_profile.email), '') is not null then

        insert into public.notification_jobs (
            candidate_id,
            application_id,
            event_type,
            application_status,
            channel,
            recipient_address,
            template_key,
            payload,
            idempotency_key
        )
        values (
            new.candidate_id,
            new.id,
            v_event_type,
            new.status,
            'email',
            v_profile.email,
            v_template_key,
            pg_catalog.jsonb_build_object(
                'application_id', new.id,
                'offer_reference', v_offer_reference,
                'offer_title', v_offer_title,
                'status', new.status,
                'public_message', v_message
            ),
            new.id::text || ':' || new.status || ':email'
        )
        on conflict (idempotency_key) do nothing;

    end if;


    -- Enregistrer une tâche SMS si le numéro est vérifié.
    if v_sms_enabled
       and v_profile.phone_verified_at is not null
       and nullif(pg_catalog.btrim(v_profile.phone), '') is not null then

        insert into public.notification_jobs (
            candidate_id,
            application_id,
            event_type,
            application_status,
            channel,
            recipient_address,
            template_key,
            payload,
            idempotency_key
        )
        values (
            new.candidate_id,
            new.id,
            v_event_type,
            new.status,
            'sms',
            v_profile.phone,
            v_template_key,
            pg_catalog.jsonb_build_object(
                'application_id', new.id,
                'offer_reference', v_offer_reference,
                'offer_title', v_offer_title,
                'status', new.status,
                'public_message', v_message
            ),
            new.id::text || ':' || new.status || ':sms'
        )
        on conflict (idempotency_key) do nothing;

    end if;

    return new;
end;
$function$;

revoke all on function private.enqueue_application_notifications()
from public, anon, authenticated;

create trigger applications_enqueue_notifications
after update of status
on public.applications
for each row
execute function private.enqueue_application_notifications();


-- ============================================================
-- 22. FONCTION SERVEUR DE RÉCUPÉRATION DES NOTIFICATIONS
-- ============================================================

create or replace function public.claim_notification_jobs(
    p_limit integer default 20,
    p_worker_id text default 'notification-worker'
)
returns setof public.notification_jobs
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if p_limit is null or p_limit < 1 or p_limit > 100 then
        raise exception
            'La taille du lot doit être comprise entre 1 et 100.';
    end if;

    if p_worker_id is null
       or pg_catalog.btrim(p_worker_id) = '' then
        raise exception
            'Un identifiant de worker est obligatoire.';
    end if;

    return query
    with selected_jobs as (
        select id
        from public.notification_jobs
        where attempt_count < max_attempts
          and (
              (
                  status in ('queued', 'failed')
                  and next_attempt_at <= pg_catalog.now()
              )
              or (
                  status = 'processing'
                  and locked_at < pg_catalog.now() - interval '10 minutes'
              )
          )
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


-- ============================================================
-- FIN DE LA MIGRATION 006
-- ============================================================

commit;
