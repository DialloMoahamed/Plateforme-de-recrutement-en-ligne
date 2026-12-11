-- ============================================================
-- Tests du module H : finalisation des notifications
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_h_notifications.sql
--
-- Fixtures : offre NTF-001, comptes @test.invalid, tâches ciblées par
-- l'identifiant de la candidature de test. Le worker TypeScript, SMTP et
-- Mailpit ne sont pas couverts ici (voir docs/NOTIFICATIONS.md).
-- ============================================================

begin;

create schema tap;
grant usage on schema tap to public;

create function tap.ok(p_condition boolean, p_name text)
returns void language plpgsql as $$
begin
    if p_condition is not true then
        raise exception 'ECHEC : %', p_name;
    end if;
    raise notice 'OK    : %', p_name;
end;
$$;

create function tap.refused(p_sql text, p_name text)
returns void language plpgsql as $$
begin
    begin
        execute p_sql;
    exception when others then
        raise notice 'OK    : % (refusé : %)', p_name, left(sqlerrm, 70);
        return;
    end;
    raise exception 'ECHEC : % — l''opération a été acceptée', p_name;
end;
$$;

create function tap.login(p_user uuid)
returns void language plpgsql as $$
begin
    perform set_config('request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
    perform set_config('role', 'authenticated', true);
end;
$$;

create function tap.service()
returns void language plpgsql as $$
begin
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    perform set_config('role', 'service_role', true);
end;
$$;

create function tap.make_app(p_user uuid, p_offer uuid)
returns uuid language plpgsql as $$
declare
    v_id uuid;
begin
    perform set_config('request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
    insert into public.applications (offer_id) values (p_offer);
    select a.id into v_id from public.applications a
    where a.candidate_id = p_user and a.offer_id = p_offer;
    perform public.submit_application(v_id);
    execute 'reset role';
    return v_id;
end;
$$;

-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   a2 administrateur recrutement   b1 candidat (e-mail et SMS)   b2 autre candidat

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('a2000000-0000-0000-0000-0000000000f2', 'ntf-ra@test.invalid', '+22770000302', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-0000000000f1', 'ntf-c1@test.invalid', '+22770000311', now(), now(),
        '{"first_name":"Aissa","last_name":"Un"}'),
    ('b2000000-0000-0000-0000-0000000000f2', 'ntf-c2@test.invalid', '+22770000312', now(), now(),
        '{"first_name":"Bako","last_name":"Deux"}');

insert into public.user_roles (user_id, role_code)
values ('a2000000-0000-0000-0000-0000000000f2', 'recruitment_admin');

update public.profiles
set notification_channel_preference = 'both'
where id = 'b1000000-0000-0000-0000-0000000000f1';

insert into public.recruitment_offers
    (id, reference, title, description, location, opens_at, closes_at)
values
    ('d1000000-0000-0000-0000-0000000000f1', 'NTF-001', 'Offre notifications', 'Description',
        'Niamey', now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
values ('d1000000-0000-0000-0000-0000000000f1', 'diplome', 'Diplôme', 10);

alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference = 'NTF-001';
alter table public.recruitment_offers enable trigger user;

select tap.make_app('b1000000-0000-0000-0000-0000000000f1', 'd1000000-0000-0000-0000-0000000000f1');
select tap.make_app('b2000000-0000-0000-0000-0000000000f2', 'd1000000-0000-0000-0000-0000000000f1');

create temp table fx as
select
    (select id from public.applications where candidate_id = 'b1000000-0000-0000-0000-0000000000f1'
        and offer_id = 'd1000000-0000-0000-0000-0000000000f1') as app1,
    (select id from public.applications where candidate_id = 'b2000000-0000-0000-0000-0000000000f2'
        and offer_id = 'd1000000-0000-0000-0000-0000000000f1') as app2;
grant select on fx to public;

-- Nos tâches passent en tête de file (ciblage par candidature, rien d'autre n'est modifié).
update public.notification_jobs
set next_attempt_at = '2000-01-01'
where application_id in (select app1 from fx union select app2 from fx);

-- ------------------------------------------------------------
-- H01 : une tâche indépendante par canal
-- ------------------------------------------------------------
select tap.ok(
    (select count(*) from public.notification_jobs
     where application_id = (select app1 from fx) and status = 'queued') = 2
    and (select count(distinct channel) from public.notification_jobs
         where application_id = (select app1 from fx)) = 2,
    'H01a e-mail et SMS : deux tâches distinctes pour la candidature');
select tap.ok(
    (select count(distinct idempotency_key) from public.notification_jobs
     where application_id = (select app1 from fx)) = 2,
    'H01b clés d''idempotence distinctes par canal');
select tap.ok(
    (select bool_and(delivery_mode = 'live' and send_started_at is null and template_version is null)
     from public.notification_jobs where application_id = (select app1 from fx)),
    'H01c tâches neuves : mode live, aucun envoi démarré');

create temp table jobs as
select
    (select id from public.notification_jobs where application_id = (select app1 from fx) and channel = 'email') as email_job,
    (select id from public.notification_jobs where application_id = (select app1 from fx) and channel = 'sms') as sms_job;
grant select on jobs to public;

-- ------------------------------------------------------------
-- H02 : modèles versionnés
-- ------------------------------------------------------------
select tap.ok(
    (select count(*) from public.notification_templates
     where template_key = 'application.submitted' and is_active) = 2,
    'H02a modèles actifs : un e-mail et un SMS pour application.submitted');
select tap.ok(
    (select count(*) from public.notification_templates where version = 1 and is_active) = 16,
    'H02b seize modèles v1 actifs (8 statuts x 2 canaux, dont admissible et non_admissible du module D)');
select tap.ok(
    (select body_text not like '%rejected%' and body_text not like '%retenue%'
     from public.notification_templates
     where template_key = 'application.accepted' and channel = 'sms' and version = 1),
    'H02c SMS générique : aucun détail de décision');
select tap.refused(
    $$update public.notification_templates set body_text = 'autre'
      where template_key = 'application.accepted' and channel = 'email' and version = 1$$,
    'H02d contenu d''une version immuable');
select tap.refused(
    $$delete from public.notification_templates where template_key = 'application.accepted'$$,
    'H02e suppression d''un modèle refusée');
select tap.refused(
    $$insert into public.notification_templates (template_key, channel, version, subject, body_text, is_active)
      values ('application.accepted', 'email', 2, 's', 'b', true)$$,
    'H02f une seule version active par modèle et canal');

insert into public.notification_templates (template_key, channel, version, subject, body_text)
values ('application.accepted', 'email', 2, 'Nouveau sujet — {{offer_reference}}', 'Nouveau texte {{message}}');

select tap.service();
select public.activate_notification_template('application.accepted', 'email', 2);
reset role;
select tap.ok(
    (select count(*) from public.notification_templates
     where template_key = 'application.accepted' and channel = 'email'
       and is_active and version = 2) = 1
    and (select count(*) from public.notification_templates
         where template_key = 'application.accepted' and channel = 'email' and is_active) = 1,
    'H02g activation atomique de la version 2');
select tap.ok(
    (select count(*) from public.audit_logs where action = 'notification.template_activated') >= 1,
    'H02h activation journalisée');

-- ------------------------------------------------------------
-- H03 : lecture des modèles et de l'historique selon le rôle
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.ok((select count(*) from public.notification_templates) = 0,
    'H03a candidat : aucun modèle visible');
reset role;
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.ok((select count(*) from public.notification_templates) >= 12,
    'H03b administrateur recrutement : modèles visibles');
reset role;
set local role anon;
select tap.refused('select count(*) from public.notification_templates',
    'H03c anonyme : modèles inaccessibles');
reset role;

-- ------------------------------------------------------------
-- H04 : réservation, début d'envoi, finalisation
-- ------------------------------------------------------------
select tap.service();
create temp table claimed as
select id, send_started_at from public.claim_notification_jobs(100, 'w-test-1');
grant select on claimed to public;
reset role;

select tap.ok(
    (select count(*) from claimed where id in ((select email_job from jobs), (select sms_job from jobs))) = 2
    and (select bool_and(send_started_at is null) from claimed),
    'H04a les deux tâches sont réservées, sans envoi démarré');

select tap.service();
select public.start_notification_send((select email_job from jobs), 'w-test-1', 1);
reset role;
select tap.ok(
    (select send_started_at is not null and template_version = 1
     from public.notification_jobs where id = (select email_job from jobs)),
    'H04b début d''envoi enregistré avec la version du modèle');

select tap.service();
select tap.refused(
    format('select public.start_notification_send(%L, %L, 1)', (select email_job from jobs), 'w-test-1'),
    'H04c un second début d''envoi pour la même tentative est refusé');
select tap.refused(
    format('select public.start_notification_send(%L, %L, 1)', (select sms_job from jobs), 'autre-worker'),
    'H04d début d''envoi refusé pour un autre worker');
select public.complete_notification_job(
    (select email_job from jobs), 'w-test-1', 'smtp', 'msg-email-1', 'sent', '{"accepted_count":1}');
reset role;
select tap.ok(
    (select status = 'sent' and delivery_mode = 'live' and provider_message_id = 'msg-email-1'
        and locked_by is null
     from public.notification_jobs where id = (select email_job from jobs)),
    'H04e e-mail finalisé : sent, mode live, identifiant fournisseur conservé');

-- ------------------------------------------------------------
-- H05 : SMS simulé clairement identifié, jamais « delivered »
-- ------------------------------------------------------------
select tap.service();
select public.start_notification_send((select sms_job from jobs), 'w-test-1', 1);
select public.complete_notification_job(
    (select sms_job from jobs), 'w-test-1', 'mock-sms', 'mock-abc', 'sent',
    '{"simulated":true,"delivery":"not_sent"}');
reset role;
select tap.ok(
    (select status = 'sent' and delivery_mode = 'simulated'
     from public.notification_jobs where id = (select sms_job from jobs)),
    'H05a SMS simulé : mode simulated');
select tap.refused(
    format('update public.notification_jobs set status = ''delivered'', delivered_at = now() where id = %L',
        (select sms_job from jobs)),
    'H05b un envoi simulé ne peut pas être marqué livré');
select tap.service();
select tap.refused(
    $$select public.apply_notification_delivery_receipt('mock-sms', 'mock-abc', 'delivered', now())$$,
    'H05c accusé de livraison refusé pour un SMS simulé');
reset role;

-- ------------------------------------------------------------
-- H06 : accusés de réception (idempotents)
-- ------------------------------------------------------------
select tap.service();
select tap.ok(
    public.apply_notification_delivery_receipt('smtp', 'msg-email-1', 'delivered',
        '2026-12-01 10:00:00+00', null, '{"mta":"test"}') = 'applied',
    'H06a accusé de livraison appliqué');
select tap.ok(
    public.apply_notification_delivery_receipt('smtp', 'msg-email-1', 'delivered',
        '2026-12-01 10:00:00+00', null, '{"mta":"test"}') = 'duplicate',
    'H06b même accusé reçu deux fois : doublon sans effet');
select tap.refused(
    $$select public.apply_notification_delivery_receipt('smtp', 'inconnu', 'delivered', now())$$,
    'H06c identifiant fournisseur inconnu refusé');
select tap.refused(
    $$select public.apply_notification_delivery_receipt('smtp', 'msg-email-1', 'opened', now())$$,
    'H06d événement invalide refusé');
select tap.refused(
    $$select public.apply_notification_delivery_receipt('smtp', 'msg-email-1', 'bounced', now() + interval '1 hour')$$,
    'H06e date d''événement dans le futur refusée');
reset role;
select tap.ok(
    (select status = 'delivered' and delivered_at = '2026-12-01 10:00:00+00'
     from public.notification_jobs where id = (select email_job from jobs)),
    'H06f tâche passée à delivered à la date de l''accusé');
select tap.ok(
    (select result = 'delivered' from public.notification_attempts
     where notification_id = (select email_job from jobs)),
    'H06g tentative mise à jour');
select tap.ok(
    (select count(*) from public.notification_delivery_events
     where notification_id = (select email_job from jobs)) = 1,
    'H06h une seule ligne d''historique malgré le doublon');

-- Rebond après envoi.
insert into public.notification_jobs
    (candidate_id, application_id, event_type, application_status, channel, recipient_address,
     template_key, idempotency_key, status, retryable, provider, provider_message_id, sent_at)
values
    ('b1000000-0000-0000-0000-0000000000f1', (select app1 from fx), 'application_status_changed',
     'under_review', 'email', 'ntf-c1@test.invalid', 'application.under_review',
     'H-TEST-bounce', 'sent', false, 'smtp', 'msg-bounce-1', now());

select tap.service();
select public.apply_notification_delivery_receipt('smtp', 'msg-bounce-1', 'bounced', now(), 'mailbox full');
reset role;
select tap.ok(
    (select status = 'failed' and retryable = false and last_error_code = 'bounced'
     from public.notification_jobs where idempotency_key = 'H-TEST-bounce'),
    'H06i rebond : tâche en échec définitif');

select tap.ok(
    (select sent_at is not null from public.notification_jobs where idempotency_key = 'H-TEST-bounce'),
    'H06i2 rebond : l''heure d''envoi réelle est conservée');

select tap.service();
select public.requeue_notification_job(
    (select id from public.notification_jobs where idempotency_key = 'H-TEST-bounce'),
    'Rebond corrigé : nouvelle adresse vérifiée');
reset role;
select tap.ok(
    (select status = 'queued' and retryable and sent_at is null
     from public.notification_jobs where idempotency_key = 'H-TEST-bounce'),
    'H06i3 tâche en rebond remise en file après vérification humaine');

select tap.refused(
    format('update public.notification_delivery_events set reason = ''x'' where notification_id = %L',
        (select email_job from jobs)),
    'H06j historique des accusés immuable (modification)');
select tap.refused(
    format('delete from public.notification_delivery_events where notification_id = %L',
        (select email_job from jobs)),
    'H06k historique des accusés immuable (suppression)');

-- ------------------------------------------------------------
-- H07 : protection contre les doubles envois
-- ------------------------------------------------------------
-- B2 : worker interrompu APRÈS le début de l'envoi -> issue inconnue.
-- B3 : worker interrompu AVANT le début de l'envoi -> reprise sûre.
insert into public.notification_jobs
    (candidate_id, application_id, event_type, application_status, channel, recipient_address,
     template_key, idempotency_key, status, attempt_count, locked_at, locked_by,
     send_started_at, next_attempt_at)
values
    ('b1000000-0000-0000-0000-0000000000f1', (select app1 from fx), 'application_status_changed',
     'shortlisted', 'email', 'ntf-c1@test.invalid', 'application.shortlisted', 'H-TEST-B2',
     'processing', 1, now() - interval '11 minutes', 'dead-worker', now() - interval '11 minutes',
     '2000-01-01'),
    ('b1000000-0000-0000-0000-0000000000f1', (select app1 from fx), 'application_status_changed',
     'waitlisted', 'email', 'ntf-c1@test.invalid', 'application.waitlisted', 'H-TEST-B3',
     'processing', 1, now() - interval '11 minutes', 'dead-worker', null, '2000-01-01');

select tap.service();
select count(*) from public.claim_notification_jobs(100, 'w-test-2');
reset role;

select tap.ok(
    (select status = 'failed' and retryable = false and last_error_code = 'outcome_unknown'
     from public.notification_jobs where idempotency_key = 'H-TEST-B2'),
    'H07a issue inconnue : aucun rejeu automatique');
select tap.ok(
    (select count(*) from public.notification_attempts a
     join public.notification_jobs j on j.id = a.notification_id
     where j.idempotency_key = 'H-TEST-B2' and a.error_code = 'outcome_unknown') = 1,
    'H07b issue inconnue enregistrée dans l''historique des tentatives');
select tap.ok(
    (select status = 'processing' and attempt_count = 2 and locked_by = 'w-test-2'
        and send_started_at is null
     from public.notification_jobs where idempotency_key = 'H-TEST-B3'),
    'H07c rien n''avait été envoyé : reprise sûre par un nouveau worker');

-- Remise en file explicite après vérification humaine.
select tap.service();
select tap.refused(
    format('select public.requeue_notification_job(%L, %L)',
        (select id from public.notification_jobs where idempotency_key = 'H-TEST-B2'), '  '),
    'H07d motif obligatoire pour la remise en file');
select tap.refused(
    format('select public.requeue_notification_job(%L, %L)', (select email_job from jobs), 'test'),
    'H07e seule une tâche en échec peut être remise en file');
select public.requeue_notification_job(
    (select id from public.notification_jobs where idempotency_key = 'H-TEST-B2'),
    'Vérifié dans Mailpit : non reçu');
reset role;
select tap.ok(
    (select status = 'queued' and retryable and send_started_at is null and attempt_count < max_attempts
     from public.notification_jobs where idempotency_key = 'H-TEST-B2'),
    'H07f remise en file explicite possible');
select tap.ok(
    (select count(*) from public.audit_logs where action = 'notification.requeued') >= 1,
    'H07g remise en file journalisée');

-- ------------------------------------------------------------
-- H08 : fonctions réservées au service de notifications
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.refused($$select * from public.claim_notification_jobs(1, 'x')$$, 'H08a candidat : réservation refusée');
select tap.refused(format('select public.start_notification_send(%L, %L, 1)', (select email_job from jobs), 'x'),
    'H08b candidat : début d''envoi refusé');
select tap.refused($$select public.apply_notification_delivery_receipt('smtp', 'm', 'delivered', now())$$,
    'H08c candidat : accusé refusé');
select tap.refused(format('select public.requeue_notification_job(%L, %L)', (select email_job from jobs), 'x'),
    'H08d candidat : remise en file refusée');
select tap.refused($$select public.activate_notification_template('application.accepted', 'email', 1)$$,
    'H08e candidat : activation de modèle refusée');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.refused($$select * from public.claim_notification_jobs(1, 'x')$$,
    'H08f administrateur recrutement : réservation refusée');
select tap.ok(
    (select count(*) from public.notification_delivery_events
     where notification_id = (select email_job from jobs)) = 1,
    'H08g administrateur : historique des accusés lisible');
reset role;

select tap.login('b2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    (select count(*) from public.notification_delivery_events) = 0,
    'H08h candidat : historique des accusés invisible');
reset role;

set local role anon;
select tap.refused($$select * from public.claim_notification_jobs(1, 'x')$$, 'H08i anonyme : réservation refusée');
reset role;

rollback;
