
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 010 : Fiabilité de la file de notifications
-- ============================================================

begin;


-- ============================================================
-- 1. COMPLÉTER LES INFORMATIONS DES TÂCHES
-- ============================================================

alter table public.notification_jobs
add column retryable boolean not null default true;

alter table public.notification_jobs
add column last_error_code text;

-- Les tâches terminées ne doivent plus être reprises.
update public.notification_jobs
set retryable = false
where status in ('sent', 'delivered', 'cancelled');

-- Une tâche ayant épuisé ses tentatives ne doit plus être reprise.
update public.notification_jobs
set retryable = false
where attempt_count >= max_attempts;

-- Nettoyer les verrous incohérents.
update public.notification_jobs
set
    status = 'failed',
    retryable = (
        retryable
        and attempt_count < max_attempts
    ),
    locked_at = null,
    locked_by = null,
    last_error_code = 'invalid_worker_lease',
    last_error = 'The previous worker lease was incomplete.',
    next_attempt_at = pg_catalog.now()
where status = 'processing'
  and (
      locked_at is null
      or nullif(pg_catalog.btrim(locked_by), '') is null
  );

-- Aucun autre statut ne doit conserver un verrou.
update public.notification_jobs
set
    locked_at = null,
    locked_by = null
where status <> 'processing'
  and (
      locked_at is not null
      or locked_by is not null
  );


-- ============================================================
-- 2. CONTRAINTES DE COHÉRENCE
-- ============================================================

alter table public.notification_jobs
add constraint notification_jobs_worker_lease_check
check (
    (
        status = 'processing'
        and locked_at is not null
        and nullif(pg_catalog.btrim(locked_by), '') is not null
    )
    or
    (
        status <> 'processing'
        and locked_at is null
        and locked_by is null
    )
);

alter table public.notification_jobs
add constraint notification_jobs_retryable_terminal_check
check (
    status not in ('sent', 'delivered', 'cancelled')
    or retryable = false
);

alter table public.notification_jobs
add constraint notification_jobs_last_error_code_check
check (
    last_error_code is null
    or char_length(last_error_code) <= 100
);

create index notification_jobs_retryable_queue_idx
on public.notification_jobs(next_attempt_at, created_at)
where status in ('queued', 'failed')
  and retryable = true;

create index notification_jobs_worker_lease_idx
on public.notification_jobs(locked_at)
where status = 'processing';


-- ============================================================
-- 3. FONCTION DE RÉSERVATION DES TÂCHES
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
declare
    v_expired public.notification_jobs%rowtype;
begin

    -- Cette fonction est exclusivement réservée au backend.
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

        raise exception
            'Identifiant de worker invalide.';

    end if;


    -- --------------------------------------------------------
    -- Récupérer les tâches laissées par un worker interrompu.
    -- --------------------------------------------------------

    for v_expired in

        select *
        from public.notification_jobs
        where status = 'processing'
          and locked_at < (
              pg_catalog.now() - interval '10 minutes'
          )
        order by locked_at
        for update skip locked

    loop

        -- Enregistrer l'expiration comme un échec de tentative.
        if v_expired.attempt_count > 0 then

            insert into public.notification_attempts (
                notification_id,
                attempt_number,
                provider,
                result,
                error_code,
                error_message,
                response_metadata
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
            on conflict (notification_id, attempt_number)
            do nothing;

        end if;

        -- La tâche redevient disponible si elle peut être reprise.
        update public.notification_jobs
        set
            status = 'failed',
            retryable = (
                retryable
                and attempt_count < max_attempts
            ),
            locked_at = null,
            locked_by = null,
            last_error_code = 'worker_lease_expired',
            last_error = 'The worker lease expired before reporting an outcome.',
            next_attempt_at = pg_catalog.now(),
            updated_at = pg_catalog.now()
        where id = v_expired.id;

    end loop;


    -- --------------------------------------------------------
    -- Réserver un nouveau lot de tâches.
    -- SKIP LOCKED permet plusieurs workers concurrents.
    -- --------------------------------------------------------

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
-- 4. FONCTION DE CONFIRMATION DE L'ENVOI
-- ============================================================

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

    v_metadata := coalesce(
        p_response_metadata,
        '{}'::jsonb
    );

    if jsonb_typeof(v_metadata) <> 'object' then
        raise exception
            'Les métadonnées de réponse doivent être un objet JSON.';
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


    -- Enregistrer la tentative.
    insert into public.notification_attempts (
        notification_id,
        attempt_number,
        provider,
        result,
        provider_message_id,
        response_metadata
    )
    values (
        v_job.id,
        v_job.attempt_count,
        pg_catalog.btrim(p_provider),
        p_result,
        nullif(pg_catalog.btrim(p_provider_message_id), ''),
        v_metadata
    );


    -- Finaliser la tâche.
    update public.notification_jobs
    set
        status = p_result,
        retryable = false,
        provider = pg_catalog.btrim(p_provider),
        provider_message_id =
            nullif(pg_catalog.btrim(p_provider_message_id), ''),
        sent_at = coalesce(
            sent_at,
            pg_catalog.clock_timestamp()
        ),
        delivered_at = case
            when p_result = 'delivered'
            then pg_catalog.clock_timestamp()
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
)
from public, anon, authenticated;

grant execute on function public.complete_notification_job(
    uuid, text, text, text, text, jsonb
)
to service_role;


-- ============================================================
-- 5. FONCTION DE GESTION DES ÉCHECS
-- ============================================================

create or replace function public.fail_notification_job(
    p_notification_id uuid,
    p_worker_id text,
    p_provider text,
    p_error_code text,
    p_error_message text,
    p_response_metadata jsonb default '{}'::jsonb,
    p_retryable boolean default true
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_job public.notification_jobs%rowtype;

    v_metadata jsonb;
    v_error_code text;
    v_error_message text;

    v_should_retry boolean;
    v_retry_delay double precision;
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

    v_error_code := nullif(
        pg_catalog.left(pg_catalog.btrim(p_error_code), 100),
        ''
    );

    if v_error_code is null then
        raise exception 'Code d''erreur obligatoire.';
    end if;

    v_error_message := pg_catalog.left(
        coalesce(p_error_message, 'Unknown notification error.'),
        2000
    );

    v_metadata := coalesce(
        p_response_metadata,
        '{}'::jsonb
    );

    if jsonb_typeof(v_metadata) <> 'object' then
        raise exception
            'Les métadonnées de réponse doivent être un objet JSON.';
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


    -- Déterminer si une nouvelle tentative reste possible.
    v_should_retry :=
        coalesce(p_retryable, true)
        and v_job.attempt_count < v_job.max_attempts;


    -- Temporisation exponentielle :
    -- 30 s, 60 s, 120 s, 240 s, 480 s...
    -- Maximum : 1 heure.

    v_retry_delay := least(
        3600::double precision,
        30::double precision
        * pg_catalog.power(
            2::double precision,
            greatest(0, v_job.attempt_count - 1)
        )
    );


    -- Enregistrer l'échec.
    insert into public.notification_attempts (
        notification_id,
        attempt_number,
        provider,
        result,
        error_code,
        error_message,
        response_metadata
    )
    values (
        v_job.id,
        v_job.attempt_count,
        pg_catalog.btrim(p_provider),
        'failed',
        v_error_code,
        v_error_message,
        v_metadata
    );


    -- La tâche sera reprise uniquement si nécessaire.
    update public.notification_jobs
    set
        status = 'failed',
        retryable = v_should_retry,
        provider = pg_catalog.btrim(p_provider),
        last_error_code = v_error_code,
        last_error = v_error_message,
        next_attempt_at = case
            when v_should_retry then
                pg_catalog.clock_timestamp()
                + pg_catalog.make_interval(secs => v_retry_delay)
            else
                pg_catalog.clock_timestamp()
        end,
        locked_at = null,
        locked_by = null,
        updated_at = pg_catalog.clock_timestamp()
    where id = v_job.id;

end;
$function$;

revoke all on function public.fail_notification_job(
    uuid, text, text, text, text, jsonb, boolean
)
from public, anon, authenticated;

grant execute on function public.fail_notification_job(
    uuid, text, text, text, text, jsonb, boolean
)
to service_role;


-- ============================================================
-- 6. CONFIRMATION DE LIVRAISON PAR LE FOURNISSEUR
-- ============================================================

create or replace function public.confirm_notification_delivery(
    p_notification_id uuid,
    p_provider_message_id text,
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
begin

    if coalesce((select auth.role()), '') <> 'service_role' then
        raise exception using
            errcode = '42501',
            message = 'Accès réservé au service de notifications.';
    end if;

    if nullif(pg_catalog.btrim(p_provider_message_id), '') is null then
        raise exception 'Identifiant de message fournisseur obligatoire.';
    end if;

    v_metadata := coalesce(
        p_response_metadata,
        '{}'::jsonb
    );

    if jsonb_typeof(v_metadata) <> 'object' then
        raise exception
            'Les métadonnées de livraison doivent être un objet JSON.';
    end if;


    select *
    into v_job
    from public.notification_jobs
    where id = p_notification_id
    for update;

    if not found then
        raise exception 'Notification introuvable.';
    end if;

    -- Un webhook de livraison peut être reçu plusieurs fois.
    if v_job.status = 'delivered'
       and v_job.provider_message_id = p_provider_message_id then
        return;
    end if;

    if v_job.status <> 'sent'
       or v_job.provider_message_id is distinct from p_provider_message_id then

        raise exception
            'La notification ne correspond pas à un envoi en attente de confirmation.';
    end if;


    update public.notification_jobs
    set
        status = 'delivered',
        retryable = false,
        delivered_at = pg_catalog.clock_timestamp(),
        updated_at = pg_catalog.clock_timestamp()
    where id = v_job.id;


    -- Actualiser le résultat de la tentative déjà enregistrée.
    update public.notification_attempts
    set
        result = 'delivered',
        response_metadata =
            response_metadata || v_metadata
    where notification_id = v_job.id
      and attempt_number = v_job.attempt_count
      and provider_message_id = p_provider_message_id;

end;
$function$;

revoke all on function public.confirm_notification_delivery(
    uuid, text, jsonb
)
from public, anon, authenticated;

grant execute on function public.confirm_notification_delivery(
    uuid, text, jsonb
)
to service_role;


-- ============================================================
-- 7. COMMENTAIRES TECHNIQUES
-- ============================================================

comment on column public.notification_jobs.retryable is
'Indique si une tâche en échec peut être reprise automatiquement.';

comment on column public.notification_jobs.last_error_code is
'Dernier code d''erreur retourné par le fournisseur ou le worker.';

comment on function public.claim_notification_jobs(integer, text) is
'Réserve un lot de notifications pour un worker service_role et récupère les réservations expirées.';

comment on function public.complete_notification_job(uuid, text, text, text, text, jsonb) is
'Enregistre le résultat positif d''une tentative et libère la réservation du worker.';

comment on function public.fail_notification_job(uuid, text, text, text, text, jsonb, boolean) is
'Enregistre un échec et planifie une nouvelle tentative avec temporisation exponentielle.';

comment on function public.confirm_notification_delivery(uuid, text, jsonb) is
'Confirme une livraison à partir d''un accusé de réception du fournisseur.';


-- ============================================================
-- FIN DE LA MIGRATION 010
-- ============================================================

commit;
