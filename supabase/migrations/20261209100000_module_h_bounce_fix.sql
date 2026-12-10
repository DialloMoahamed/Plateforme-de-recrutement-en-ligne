-- ============================================================
-- Migration — Module H, correctif : rebond après envoi
--
-- La contrainte notification_jobs_sent_check n'autorisait sent_at que
-- pour les états « sent » et « delivered ». Or un rebond signalé par le
-- fournisseur après l'envoi fait passer la tâche à « failed » en
-- conservant l'heure d'envoi réelle (sent_at). La contrainte est donc
-- élargie à « failed » ; delivered_at reste réservé à « delivered ».
--
-- La remise en file d'une tâche (requeue_notification_job) remet
-- sent_at à NULL : l'historique des envois reste dans
-- notification_attempts et notification_delivery_events.
-- ============================================================

alter table public.notification_jobs
    drop constraint notification_jobs_sent_check;

alter table public.notification_jobs
    add constraint notification_jobs_sent_check
        check (
            sent_at is null
            or status in ('sent', 'delivered', 'failed')
        );

create or replace function public.requeue_notification_job(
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
        sent_at = null,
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
