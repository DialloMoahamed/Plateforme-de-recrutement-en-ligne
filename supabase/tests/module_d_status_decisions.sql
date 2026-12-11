-- ============================================================
-- Tests du module D : décisions administratives et statuts
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_d_status_decisions.sql
--
-- Le script s'arrête à la première assertion en échec.
-- La CONCURRENCE réelle (deux sessions) est testée à part :
-- supabase/tests/module_d_concurrency.sh (voir son en-tête).
-- L'atomicité est testée ici par une panne SIMULÉE (déclencheur
-- qui échoue) : ce n'est pas une coupure réelle de la base.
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

-- Raccourci : change_application_status avec la connexion courante.
create function tap.chg(
    p_app uuid, p_status text, p_reason text default null,
    p_msg text default null, p_expected text default null, p_req uuid default null)
returns jsonb language sql as $$
    select public.change_application_status(p_app, p_status, p_reason, p_msg, p_expected, p_req)
$$;
grant execute on function tap.chg(uuid, text, text, text, text, uuid) to public;

-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   a1 super administrateur         a2 administrateur recrutement
--   a3 évaluateur affecté           a4 observateur affecté
--   a5 évaluateur NON affecté       a6 administrateur ET candidat
--   a7 « instructeur » (droit d'examen seulement)
--   b1..b4 candidats (b2 : e-mail seulement)

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('a1000000-0000-0000-0000-0000000000d1', 'd-sa@test.invalid',  '+22770000401', now(), now(), '{}'),
    ('a2000000-0000-0000-0000-0000000000d2', 'd-ra@test.invalid',  '+22770000402', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-0000000000d3', 'd-ev@test.invalid',  '+22770000403', now(), now(), '{}'),
    ('a4000000-0000-0000-0000-0000000000d4', 'd-ob@test.invalid',  '+22770000404', now(), now(), '{}'),
    ('a5000000-0000-0000-0000-0000000000d5', 'd-ev2@test.invalid', '+22770000405', now(), now(), '{}'),
    ('a6000000-0000-0000-0000-0000000000d6', 'd-rc@test.invalid',  '+22770000406', now(), now(),
        '{"first_name":"Admin","last_name":"Candidat"}'),
    ('a7000000-0000-0000-0000-0000000000d7', 'd-in@test.invalid',  '+22770000407', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-0000000000d1', 'd-c1@test.invalid',  '+22770000411', now(), now(),
        '{"first_name":"Aissa","last_name":"Un"}'),
    ('b2000000-0000-0000-0000-0000000000d2', 'd-c2@test.invalid',  '+22770000412', now(), now(),
        '{"first_name":"Bako","last_name":"Deux"}'),
    ('b3000000-0000-0000-0000-0000000000d3', 'd-c3@test.invalid',  '+22770000413', now(), now(),
        '{"first_name":"Cira","last_name":"Trois"}'),
    ('b4000000-0000-0000-0000-0000000000d4', 'd-c4@test.invalid',  '+22770000414', now(), now(),
        '{"first_name":"Dara","last_name":"Quatre"}');

-- Rôle d'essai : droit d'examen et de lecture seulement.
insert into public.roles (code, name, description, is_system)
values ('test_instructor', 'Instructeur (test)', 'Rôle d''essai du module D', false);

insert into public.role_permissions (role_code, permission_code)
values ('test_instructor', 'applications.read.all'),
       ('test_instructor', 'applications.review.manage');

insert into public.user_roles (user_id, role_code)
values
    ('a1000000-0000-0000-0000-0000000000d1', 'super_admin'),
    ('a2000000-0000-0000-0000-0000000000d2', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-0000000000d3', 'evaluator'),
    ('a4000000-0000-0000-0000-0000000000d4', 'observer'),
    ('a5000000-0000-0000-0000-0000000000d5', 'evaluator'),
    ('a6000000-0000-0000-0000-0000000000d6', 'recruitment_admin'),
    ('a7000000-0000-0000-0000-0000000000d7', 'test_instructor');

update public.profiles
set notification_channel_preference = 'both'
where id in ('b1000000-0000-0000-0000-0000000000d1', 'b3000000-0000-0000-0000-0000000000d3',
             'b4000000-0000-0000-0000-0000000000d4');
update public.profiles
set notification_channel_preference = 'email'
where id = 'b2000000-0000-0000-0000-0000000000d2';

insert into public.recruitment_offers
    (id, reference, title, description, location, opens_at, closes_at)
values
    ('d1000000-0000-0000-0000-0000000000d1', 'MOD-D-001', 'Offre module D', 'Description',
        'Niamey', now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
values ('d1000000-0000-0000-0000-0000000000d1', 'diplome', 'Diplôme', 10);

alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference = 'MOD-D-001';
alter table public.recruitment_offers enable trigger user;

select tap.make_app('b1000000-0000-0000-0000-0000000000d1', 'd1000000-0000-0000-0000-0000000000d1');
select tap.make_app('b2000000-0000-0000-0000-0000000000d2', 'd1000000-0000-0000-0000-0000000000d1');
select tap.make_app('b3000000-0000-0000-0000-0000000000d3', 'd1000000-0000-0000-0000-0000000000d1');
select tap.make_app('b4000000-0000-0000-0000-0000000000d4', 'd1000000-0000-0000-0000-0000000000d1');
select tap.make_app('a6000000-0000-0000-0000-0000000000d6', 'd1000000-0000-0000-0000-0000000000d1');

create temp table fx as
select
    (select id from public.applications where candidate_id = 'b1000000-0000-0000-0000-0000000000d1') as app1,
    (select id from public.applications where candidate_id = 'b2000000-0000-0000-0000-0000000000d2') as app2,
    (select id from public.applications where candidate_id = 'b3000000-0000-0000-0000-0000000000d3') as app3,
    (select id from public.applications where candidate_id = 'b4000000-0000-0000-0000-0000000000d4') as app4,
    (select id from public.applications where candidate_id = 'a6000000-0000-0000-0000-0000000000d6') as app_own;
grant select on fx to public;

-- Affectations : a3 évaluateur et a4 observateur sur app1 (insertion directe
-- par le propriétaire de la base ; le test porte sur les statuts).
insert into public.application_assignments (application_id, user_id, assignment_type)
select app1, 'a3000000-0000-0000-0000-0000000000d3'::uuid, 'evaluator' from fx
union all
select app1, 'a4000000-0000-0000-0000-0000000000d4'::uuid, 'observer' from fx;


-- ============================================================
-- D01 : nomenclature officielle
-- ============================================================
select tap.ok(
    (select array_agg(code order by sort_order) from public.application_status_definitions)
    = array['draft','submitted','under_review','admissible','non_admissible',
            'shortlisted','waitlisted','accepted','rejected'],
    'D01a neuf statuts officiels, dont admissible et non_admissible');

select tap.ok(
    (select array_agg(label_fr order by sort_order) from public.application_status_definitions)
    = array['Brouillon','Soumise','En cours d''examen','Admissible','Non admissible',
            'Présélectionné','Liste d''attente','Accepté','Rejeté'],
    'D01b libellés fonctionnels en français');

select tap.ok(
    (select bool_and(pg_get_constraintdef(c.oid) like '%''' || d.code || '''::text%')
     from pg_constraint c, public.application_status_definitions d
     where c.conname = 'applications_status_check'),
    'D01c la contrainte de la table applications accepte les neuf codes');

select tap.ok(
    (select bool_and(pg_get_constraintdef(c.oid) like '%''' || d.code || '''::text%')
     from pg_constraint c, public.application_status_definitions d
     where c.conname = 'notification_jobs_status_value_check'
       and d.code not in ('draft')),
    'D01d notification_jobs accepte tous les statuts notifiables');

select tap.ok(
    (select bool_and(pg_get_constraintdef(c.oid) like '%''' || d.code || '''::text%')
     from pg_constraint c, public.application_status_definitions d
     where c.conname = 'candidate_notifications_event_check'
       and d.code not in ('draft')),
    'D01e candidate_notifications accepte tous les statuts notifiables');


-- ============================================================
-- D02 : matrice des transitions
-- ============================================================
select tap.ok(
    (select array_agg(from_status || '>' || to_status order by from_status, to_status)
     from public.application_status_transitions)
    = array[
        'admissible>rejected','admissible>shortlisted','admissible>waitlisted',
        'shortlisted>accepted','shortlisted>rejected','shortlisted>waitlisted',
        'submitted>under_review',
        'under_review>admissible','under_review>non_admissible',
        'waitlisted>accepted','waitlisted>rejected'],
    'D02a matrice exacte : 11 transitions');

select tap.ok(
    not exists (select 1 from public.application_status_transitions
                where from_status = 'submitted' and to_status = 'shortlisted'),
    'D02b submitted > shortlisted absent de la matrice');

select tap.ok(
    not exists (
        select 1 from public.application_status_transitions t
        join public.application_status_definitions d on d.code = t.from_status
        where d.is_terminal),
    'D02c aucun statut terminal (non_admissible, accepted, rejected) n''a de transition sortante');

-- Aucun chemin de submitted vers shortlisted qui évite admissible.
select tap.ok(
    not exists (
        with recursive reach(status) as (
            select 'submitted'::text
            union
            select t.to_status
            from public.application_status_transitions t
            join reach r on r.status = t.from_status
            where t.to_status <> 'admissible'
        )
        select 1 from reach where status in ('shortlisted', 'accepted', 'waitlisted')),
    'D02d contournement impossible : shortlisted, waitlisted et accepted exigent admissible');

select tap.ok(
    (select count(*) = 0 from public.application_status_transitions t
     where t.requires_internal_reason is not true
       and t.to_status in (select code from public.application_status_definitions where is_decision)),
    'D02e toute décision exige un motif interne');


-- ============================================================
-- D03 : examen puis admissibilité (parcours de référence)
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');

-- Avant l'examen : ni admissible, ni présélection.
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', 'Trop tôt') ->> 'code' = 'transition_not_allowed',
    'D03a submitted > admissible refusé : l''examen est obligatoire');
select tap.ok(
    tap.chg((select app1 from fx), 'shortlisted', 'Contournement') ->> 'code' = 'transition_not_allowed',
    'D03b submitted > shortlisted refusé');
select tap.ok(
    tap.chg((select app1 from fx), 'rejected', 'Rejet immédiat') ->> 'code' = 'transition_not_allowed',
    'D03c submitted > rejected refusé (rejected suppose l''admissibilité)');
select tap.ok(
    tap.chg((select app1 from fx), 'accepted', 'Acceptation directe') ->> 'code' = 'transition_not_allowed',
    'D03d submitted > accepted refusé');

select tap.ok(
    (tap.chg((select app1 from fx), 'under_review') ->> 'ok')::boolean,
    'D03e submitted > under_review accepté sans motif obligatoire');

-- Contournement indirect : under_review ne mène pas directement à la sélection.
select tap.ok(
    tap.chg((select app1 from fx), 'shortlisted', 'Contournement') ->> 'code' = 'transition_not_allowed',
    'D03f under_review > shortlisted refusé');
select tap.ok(
    tap.chg((select app1 from fx), 'accepted', 'Contournement') ->> 'code' = 'transition_not_allowed',
    'D03g under_review > accepted refusé');
select tap.ok(
    tap.chg((select app1 from fx), 'rejected', 'Contournement') ->> 'code' = 'transition_not_allowed',
    'D03h under_review > rejected refusé');
select tap.ok(
    tap.chg((select app1 from fx), 'waitlisted', 'Contournement') ->> 'code' = 'transition_not_allowed',
    'D03i under_review > waitlisted refusé');
reset role;

select tap.ok(
    (select status = 'under_review' from public.applications where id = (select app1 from fx)),
    'D03j les refus ne changent pas le statut');


-- ============================================================
-- D04 : motif obligatoire
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible') ->> 'code' = 'reason_required',
    'D04a admissible sans motif refusé');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', '    ') ->> 'code' = 'reason_required',
    'D04b motif blanc refusé');
select tap.refused(
    $$select tap.chg((select app1 from fx), 'admissible', 'ab')$$,
    'D04c motif trop court (2 caractères) refusé');
select tap.refused(
    $$select tap.chg((select app1 from fx), 'admissible', repeat('x', 2001))$$,
    'D04d motif trop long refusé');
select tap.refused(
    $$select tap.chg((select app1 from fx), 'admissible', 'Motif valide', repeat('m', 2001))$$,
    'D04e message public trop long refusé');
select tap.refused(
    $$select tap.chg((select app1 from fx), 'inconnu', 'Motif valide')$$,
    'D04f statut inconnu refusé');
reset role;
select tap.ok(
    (select status = 'under_review' from public.applications where id = (select app1 from fx)),
    'D04g aucun changement après ces refus');


-- ============================================================
-- D05 : permissions par rôle (moindre privilège)
-- ============================================================
-- Évaluateur affecté : lit le dossier, ne décide pas.
select tap.login('a3000000-0000-0000-0000-0000000000d3');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', 'Tentative évaluateur') ->> 'code' = 'forbidden',
    'D05a évaluateur affecté : changement de statut refusé');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000d4');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', 'Tentative observateur') ->> 'code' = 'forbidden',
    'D05b observateur affecté : changement de statut refusé');
reset role;

-- Évaluateur non affecté : le dossier n'existe pas pour lui (aucune fuite).
select tap.login('a5000000-0000-0000-0000-0000000000d5');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', 'Tentative non affecté') ->> 'code' = 'not_found',
    'D05c évaluateur non affecté : candidature introuvable (aucune fuite d''existence)');
reset role;

-- Candidat propriétaire : refusé ; autre candidat : introuvable.
select tap.login('b1000000-0000-0000-0000-0000000000d1');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', 'Auto-décision') ->> 'code' = 'own_application',
    'D05d candidat : modification de son propre statut refusée');
select tap.refused(
    format($$update public.applications set status = 'accepted' where id = %L$$, (select app1 from fx)),
    'D05e candidat : modification SQL directe refusée');
reset role;

select tap.login('b2000000-0000-0000-0000-0000000000d2');
select tap.ok(
    tap.chg((select app1 from fx), 'admissible', 'Autre candidat') ->> 'code' = 'not_found',
    'D05f autre candidat : candidature introuvable');
reset role;

-- Anonyme : aucun accès à la fonction.
set local role anon;
select tap.refused(
    format($$select public.change_application_status(%L, 'admissible', 'Anonyme')$$, (select app1 from fx)),
    'D05g anonyme : exécution refusée');
select tap.refused(
    format($$select public.get_application_status_history(%L)$$, (select app1 from fx)),
    'D05h anonyme : historique refusé');
reset role;

-- Connecté sans identité (jeton sans sub) : refusé.
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
set local role authenticated;
select tap.refused(
    format($$select public.change_application_status(%L, 'admissible', 'Sans identité')$$, (select app1 from fx)),
    'D05i session sans identité : refusée');
reset role;

-- Instructeur (droit d'examen seulement) : examine, mais ne présélectionne ni ne tranche.
select tap.login('a7000000-0000-0000-0000-0000000000d7');
select tap.ok(
    (tap.chg((select app3 from fx), 'under_review') ->> 'ok')::boolean,
    'D05j instructeur : mise en examen autorisée');
select tap.ok(
    (tap.chg((select app3 from fx), 'admissible', 'Recevabilité vérifiée par l''instructeur') ->> 'ok')::boolean,
    'D05k instructeur : déclaration d''admissibilité autorisée');
select tap.ok(
    tap.chg((select app3 from fx), 'shortlisted', 'Présélection') ->> 'code' = 'forbidden',
    'D05l instructeur : présélection refusée (droit distinct)');
select tap.ok(
    tap.chg((select app3 from fx), 'waitlisted', 'Attente') ->> 'code' = 'forbidden',
    'D05m instructeur : liste d''attente refusée');
select tap.ok(
    tap.chg((select app3 from fx), 'rejected', 'Rejet') ->> 'code' = 'forbidden',
    'D05n instructeur : rejet définitif refusé');
reset role;

-- Auto-décision : un agent ne tranche jamais sa propre candidature.
select tap.login('a6000000-0000-0000-0000-0000000000d6');
select tap.ok(
    tap.chg((select app_own from fx), 'under_review') ->> 'code' = 'own_application',
    'D05o agent : sa propre candidature est protégée');
reset role;

-- Permissions attribuées par rôle.
select tap.ok(
    not exists (
        select 1 from public.role_permissions
        where role_code in ('evaluator', 'observer', 'candidate')
          and permission_code in ('applications.review.manage', 'applications.shortlist.manage',
                                  'applications.decision.manage', 'applications.history.read_internal',
                                  'applications.status.update')),
    'D05p évaluateur, observateur et candidat : aucun droit de décision ni de motif interne');


-- ============================================================
-- D06 : admissible, notifications et protection des motifs internes
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.ok(
    (tap.chg((select app1 from fx), 'admissible',
        'MOTIF-INTERNE-CONFIDENTIEL : diplôme conforme',
        'Votre dossier est recevable.') ->> 'ok')::boolean,
    'D06a under_review > admissible déclaré par l''administrateur');
reset role;

select tap.ok(
    (select status = 'admissible' and status_message = 'Votre dossier est recevable.'
     from public.applications where id = (select app1 from fx)),
    'D06b statut et message public enregistrés');

select tap.ok(
    (select count(*) = 1
        and bool_and(decision = 'admissible' and decision_category = 'admissibility'
                     and previous_status = 'under_review'
                     and decided_by = 'a2000000-0000-0000-0000-0000000000d2'
                     and decided_at is not null
                     and internal_reason like 'MOTIF-INTERNE%'
                     and history_id is not null)
     from public.application_decisions where application_id = (select app1 from fx)),
    'D06c décision enregistrée : auteur, date, type, catégorie, motif, lien avec l''historique');

select tap.ok(
    (select count(*) = 1 and bool_and(template_key = 'application.admissible'
        and application_status = 'admissible' and status = 'queued')
     from public.notification_jobs
     where application_id = (select app1 from fx) and channel = 'email'
       and application_status = 'admissible')
    and (select count(*) = 1 from public.notification_jobs
         where application_id = (select app1 from fx) and channel = 'sms'
           and application_status = 'admissible'),
    'D06d notifications admissible : une tâche e-mail et une tâche SMS (canaux indépendants)');

select tap.ok(
    (select count(*) = 1 from public.candidate_notifications
     where application_id = (select app1 from fx) and event_type = 'admissible'
       and message = 'Votre dossier est recevable.'),
    'D06e notification candidat avec le message public');

select tap.ok(
    not exists (select 1 from public.notification_jobs
                where application_id = (select app1 from fx)
                  and (payload::text like '%MOTIF-INTERNE%' or recipient_address like '%MOTIF%'))
    and not exists (select 1 from public.candidate_notifications
                    where application_id = (select app1 from fx)
                      and (message like '%MOTIF-INTERNE%' or title like '%MOTIF-INTERNE%'))
    and not exists (select 1 from public.applications
                    where id = (select app1 from fx) and status_message like '%MOTIF-INTERNE%')
    and not exists (select 1 from public.audit_logs
                    where entity_id = (select app1 from fx)
                      and (metadata::text like '%MOTIF-INTERNE%' or context::text like '%MOTIF-INTERNE%')),
    'D06f le motif interne n''apparaît ni dans les notifications, ni dans le statut public, ni dans l''audit');

select tap.ok(
    (select count(*) = 2 from public.notification_templates
     where template_key = 'application.admissible' and is_active)
    and (select count(*) = 2 from public.notification_templates
         where template_key = 'application.non_admissible' and is_active),
    'D06g modèles versionnés actifs pour admissible et non_admissible (e-mail et SMS)');


-- ============================================================
-- D07 : non_admissible, et distinction avec rejected
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.ok((tap.chg((select app2 from fx), 'under_review') ->> 'ok')::boolean,
    'D07a app2 : mise en examen');
select tap.ok(
    (tap.chg((select app2 from fx), 'non_admissible', 'Pièce obligatoire non conforme.',
        'Votre dossier ne remplit pas les conditions requises.') ->> 'ok')::boolean,
    'D07b under_review > non_admissible déclaré');

select tap.ok(tap.chg((select app2 from fx), 'rejected', 'Rejet après non-admissibilité') ->> 'code' = 'transition_not_allowed',
    'D07c non_admissible > rejected refusé (rejected suppose l''admissibilité)');
select tap.ok(tap.chg((select app2 from fx), 'shortlisted', 'Présélection') ->> 'code' = 'transition_not_allowed',
    'D07d non_admissible > shortlisted refusé : pas de sélection ordinaire');
select tap.ok(tap.chg((select app2 from fx), 'admissible', 'Retour') ->> 'code' = 'transition_not_allowed',
    'D07e non_admissible > admissible refusé (correction exceptionnelle non autorisée, D15)');
select tap.ok(tap.chg((select app2 from fx), 'under_review') ->> 'code' = 'transition_not_allowed',
    'D07f non_admissible > under_review refusé');
select tap.ok(tap.chg((select app2 from fx), 'accepted', 'Acceptation') ->> 'code' = 'transition_not_allowed',
    'D07g non_admissible > accepted refusé');
reset role;

select tap.ok(
    (select decision = 'non_admissible' and decision_category = 'admissibility'
     from public.application_decisions where application_id = (select app2 from fx)
     order by id desc limit 1)
    and not exists (select 1 from public.application_decisions
                    where application_id = (select app2 from fx) and decision = 'rejected'),
    'D07h non_admissible enregistré comme décision d''admissibilité, jamais comme rejected');

-- Canal unique : le candidat b2 n'a choisi que l'e-mail.
select tap.ok(
    (select count(*) = 1 from public.notification_jobs
     where application_id = (select app2 from fx) and application_status = 'non_admissible'
       and channel = 'email')
    and (select count(*) = 0 from public.notification_jobs
         where application_id = (select app2 from fx) and application_status = 'non_admissible'
           and channel = 'sms'),
    'D07i préférence de canal respectée (e-mail seulement)');


-- ============================================================
-- D08 : sélection, liste d'attente, décisions finales
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.ok(
    (tap.chg((select app1 from fx), 'shortlisted', 'Dossier solide, retenu pour l''entretien.') ->> 'ok')::boolean,
    'D08a admissible > shortlisted');
select tap.ok(
    (tap.chg((select app1 from fx), 'waitlisted', 'Mise en attente') ->> 'ok')::boolean,
    'D08b shortlisted > waitlisted');
select tap.ok(tap.chg((select app1 from fx), 'shortlisted', 'Retour en arrière') ->> 'code' = 'transition_not_allowed',
    'D08c waitlisted > shortlisted refusé (comportement sûr, point à préciser)');
select tap.ok(
    (tap.chg((select app1 from fx), 'accepted', 'Place libérée', 'Votre candidature est retenue.') ->> 'ok')::boolean,
    'D08d waitlisted > accepted');
select tap.ok(tap.chg((select app1 from fx), 'rejected', 'Après acceptation') ->> 'code' = 'transition_not_allowed',
    'D08e accepted est terminal');

-- app4 : admissible > rejected (non retenu à l'issue de la sélection).
select tap.ok((tap.chg((select app4 from fx), 'under_review') ->> 'ok')::boolean, 'D08f app4 : examen');
select tap.ok((tap.chg((select app4 from fx), 'admissible', 'Recevable') ->> 'ok')::boolean, 'D08g app4 : admissible');
select tap.ok(tap.chg((select app4 from fx), 'accepted', 'Acceptation directe') ->> 'code' = 'transition_not_allowed',
    'D08h admissible > accepted refusé (acceptation sans présélection : point à préciser)');
select tap.ok((tap.chg((select app4 from fx), 'rejected', 'Non retenu à l''issue de la sélection') ->> 'ok')::boolean,
    'D08i admissible > rejected : rejeté après avoir été admissible');
reset role;

select tap.ok(
    (select array_agg(decision order by id) = array['admissible','shortlisted','waitlisted','accepted']
        and array_agg(decision_category order by id) = array['admissibility','selection','selection','final']
     from public.application_decisions where application_id = (select app1 from fx)),
    'D08j décisions app1 : types et catégories dans l''ordre chronologique');

select tap.ok(
    (select array_agg(new_status order by id)
        = array['submitted','under_review','admissible','shortlisted','waitlisted','accepted']
     from public.application_status_history where application_id = (select app1 from fx)),
    'D08k historique app1 : parcours complet depuis la soumission');

select tap.ok(
    (select count(*) = 1 from public.candidate_notifications
     where application_id = (select app1 from fx) and event_type = 'accepted'
       and message = 'Votre candidature est retenue.')
    and (select count(*) = 6 from public.candidate_notifications
         where application_id = (select app1 from fx)),
    'D08l une notification candidat par statut franchi');


-- ============================================================
-- D09 : doubles décisions, demandes répétées, version périmée
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.ok((tap.chg((select app3 from fx), 'shortlisted', 'Premier clic',
        null, 'admissible', '99999999-0000-0000-0000-000000000001') ->> 'ok')::boolean,
    'D09a décision avec identifiant de demande');

create temp table before_replay as
select
    (select count(*) from public.application_status_history where application_id = (select app3 from fx)) as h,
    (select count(*) from public.application_decisions where application_id = (select app3 from fx)) as d,
    (select count(*) from public.notification_jobs where application_id = (select app3 from fx)) as j,
    (select count(*) from public.audit_logs where entity_id = (select app3 from fx)
        and action = 'application.status_changed') as a;
grant select on before_replay to public;

select tap.ok(
    (tap.chg((select app3 from fx), 'shortlisted', 'Double clic',
        null, 'admissible', '99999999-0000-0000-0000-000000000001') ->> 'replayed')::boolean,
    'D09b même demande rejouée : résultat identique, marqué « replayed »');
select tap.ok(
    (select h = (select count(*) from public.application_status_history where application_id = (select app3 from fx))
        and d = (select count(*) from public.application_decisions where application_id = (select app3 from fx))
        and j = (select count(*) from public.notification_jobs where application_id = (select app3 from fx))
        and a = (select count(*) from public.audit_logs where entity_id = (select app3 from fx)
                 and action = 'application.status_changed')
     from before_replay),
    'D09c le rejeu ne crée ni historique, ni décision, ni notification, ni audit');

select tap.ok(
    tap.chg((select app3 from fx), 'shortlisted', 'Sans identifiant') ->> 'code' = 'already_in_status',
    'D09d seconde décision identique sans identifiant : already_in_status');
select tap.ok(
    tap.chg((select app3 from fx), 'waitlisted', 'Autre', null, null,
        '99999999-0000-0000-0000-000000000001') ->> 'code' = 'request_id_conflict',
    'D09e identifiant de demande réutilisé pour une autre opération : refusé');
select tap.ok(
    tap.chg((select app3 from fx), 'waitlisted', 'Version périmée', null, 'admissible') ->> 'code' = 'stale_status',
    'D09f statut attendu périmé (deux administrateurs) : refus de conflit');
reset role;

-- Un autre auteur ne peut pas rejouer l'identifiant de demande de quelqu'un d'autre.
select tap.login('a1000000-0000-0000-0000-0000000000d1');
select tap.ok(
    tap.chg((select app3 from fx), 'shortlisted', 'Autre auteur', null, null,
        '99999999-0000-0000-0000-000000000001') ->> 'code' = 'request_id_conflict',
    'D09g identifiant de demande d''un autre auteur : refusé');
reset role;

select tap.ok(
    (select count(*) = 1 from public.notification_jobs
     where application_id = (select app3 from fx) and application_status = 'shortlisted' and channel = 'email')
    and (select count(distinct idempotency_key) = count(*) from public.notification_jobs
         where application_id = (select app3 from fx)),
    'D09h notifications : une seule tâche par canal et par statut, clés d''idempotence uniques');


-- ============================================================
-- D10 : historique immuable
-- ============================================================
select tap.refused(
    $$update public.application_status_history set new_status = 'accepted'$$,
    'D10a historique : modification refusée, même pour le propriétaire de la base');
select tap.refused(
    $$delete from public.application_status_history$$,
    'D10b historique : suppression refusée');
select tap.refused(
    $$truncate public.application_status_history$$,
    'D10c historique : troncature refusée');
select tap.refused(
    $$update public.application_decisions set decision = 'rejected'$$,
    'D10d décisions : modification refusée');
select tap.refused(
    $$delete from public.application_decisions$$,
    'D10e décisions : suppression refusée');
select tap.refused(
    $$truncate public.application_decisions$$,
    'D10f décisions : troncature refusée');
select tap.refused(
    $$update public.application_decisions set internal_reason = 'réécrit'$$,
    'D10g décisions : réécriture d''un motif refusée');
select tap.refused(
    $$delete from auth.users where id = 'a2000000-0000-0000-0000-0000000000d2'$$,
    'D10h un compte ayant décidé ne peut pas être supprimé (désactivation seulement)');

select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.refused(
    $$update public.application_status_history set public_message = 'x'$$,
    'D10i administrateur : modification de l''historique refusée');
select tap.refused(
    $$delete from public.application_decisions$$,
    'D10j administrateur : suppression des décisions refusée');
select tap.refused(
    $$insert into public.application_decisions (application_id, previous_status, decision, decision_category)
      select app1, 'under_review', 'accepted', 'final' from fx$$,
    'D10k administrateur : insertion directe d''une décision refusée');
reset role;


-- ============================================================
-- D11 : chemin direct fermé et garde-fou de base
-- ============================================================
select tap.refused(
    format($$update public.applications set status = 'accepted' where id = %L$$, (select app4 from fx)),
    'D11a propriétaire de la base : changement direct de statut refusé (hors fonction dédiée)');

-- Même avec un faux contexte, la matrice reste appliquée par le déclencheur.
select tap.refused(
    format($$select set_config('recruitment.status_change',
        json_build_object('application_id', %L, 'new_status', 'shortlisted',
                          'internal_reason', 'Forçage')::text, true);
        update public.applications set status = 'shortlisted' where id = %L$$,
        (select app2 from fx), (select app2 from fx)),
    'D11b faux contexte : transition hors matrice refusée par le déclencheur');
select set_config('recruitment.status_change', '', true);

select tap.ok(
    (select status = 'non_admissible' from public.applications where id = (select app2 from fx)),
    'D11c app2 reste non_admissible');

select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.refused(
    format($$update public.applications set status_message = 'x' where id = %L$$, (select app4 from fx)),
    'D11d administrateur : modification directe du message public refusée');
reset role;


-- ============================================================
-- D12 : journal d'audit (module I)
-- ============================================================
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.status_changed' and entity_id = (select app1 from fx)
              and actor_id = 'a2000000-0000-0000-0000-0000000000d2' and outcome = 'success'
              and metadata ->> 'new_status' = 'admissible' and metadata ->> 'old_status' = 'under_review'
              and (metadata ->> 'has_internal_reason')::boolean),
    'D12a changement de statut journalisé : auteur, ressource, ancien et nouveau statut, résultat');
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.final_decision' and entity_id = (select app1 from fx)
              and metadata ->> 'decision' = 'admissible'
              and metadata ->> 'decision_category' = 'admissibility'),
    'D12b décision journalisée avec sa catégorie');
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.status_change_refused' and outcome = 'denied'
              and entity_id = (select app1 from fx)
              and actor_id = 'a3000000-0000-0000-0000-0000000000d3'
              and metadata ->> 'code' = 'forbidden'),
    'D12c refus d''un évaluateur journalisé (denied, code forbidden)');
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.status_change_refused' and outcome = 'denied'
              and actor_id = 'a2000000-0000-0000-0000-0000000000d2'
              and metadata ->> 'code' = 'transition_not_allowed'
              and metadata ->> 'requested_status' = 'shortlisted'),
    'D12d transition interdite journalisée (denied, transition_not_allowed)');
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.status_change_refused' and outcome = 'denied'
              and metadata ->> 'code' = 'reason_required'),
    'D12e motif manquant journalisé');
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.status_change_refused' and outcome = 'denied'
              and actor_id = 'b1000000-0000-0000-0000-0000000000d1'),
    'D12f tentative d''un candidat journalisée');
select tap.ok(
    not exists (select 1 from public.audit_logs
                where action = 'application.status_change_refused'
                  and actor_id = 'b2000000-0000-0000-0000-0000000000d2'
                  and entity_id = (select app1 from fx))
    and not exists (select 1 from public.audit_logs
                    where action = 'application.status_change_refused'
                      and actor_id = 'a5000000-0000-0000-0000-0000000000d5'),
    'D12g dossier introuvable pour l''appelant : rien n''est journalisé (aucune fuite ni bruit)');
select tap.ok(
    not exists (select 1 from public.audit_logs
                where metadata::text like '%Tentative%' or metadata::text like '%Contournement%'),
    'D12h aucun motif saisi n''est copié dans le journal');

select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.refused($$update public.audit_logs set outcome = 'success'$$,
    'D12i journal d''audit non modifiable');
reset role;


-- ============================================================
-- D13 : confidentialité des motifs et historiques
-- ============================================================
-- Candidat : aucune lecture directe.
select tap.login('b1000000-0000-0000-0000-0000000000d1');
select tap.ok((select count(*) = 0 from public.application_status_history),
    'D13a candidat : historique interne invisible');
select tap.ok((select count(*) = 0 from public.application_decisions),
    'D13b candidat : décisions invisibles');
select tap.refused($$select internal_reason from public.application_decisions$$,
    'D13c candidat : colonne internal_reason inaccessible (décisions)');
select tap.refused($$select internal_reason from public.application_status_history$$,
    'D13d candidat : colonne internal_reason inaccessible (historique)');
select tap.ok(
    public.get_application_status_history((select app1 from fx)) ->> '_access' = 'denied',
    'D13e candidat : historique administratif refusé');
select tap.ok(
    public.get_application_decisions((select app1 from fx)) ->> '_access' = 'denied',
    'D13f candidat : décisions administratives refusées');

-- Candidat : sa propre chronologie, sans donnée interne.
create temp table my_hist as
select public.get_my_application_status_history((select app1 from fx)) as h;
grant select on my_hist to public;
select tap.ok(
    (select jsonb_array_length(h -> 'items') = 6 and h ->> 'current_status' = 'accepted' from my_hist),
    'D13g candidat : sa chronologie complète (6 étapes)');
select tap.ok(
    (select not (h::text like '%MOTIF-INTERNE%') and not (h::text like '%internal_reason%')
        and not (h::text like '%changed_by%') and not (h::text like '%old_status%')
        and not (h::text like '%a2000000%')
     from my_hist),
    'D13h candidat : ni motif interne, ni auteur, ni ancien statut');
select tap.ok(
    public.get_my_application_status_history((select app3 from fx)) ->> '_access' = 'denied',
    'D13i candidat : la chronologie d''une autre candidature est refusée');
select tap.ok(
    (select count(*) = 0 from public.candidate_notifications
     where application_id <> (select app1 from fx)),
    'D13j candidat : notifications des autres candidats invisibles');
reset role;

-- Évaluateur affecté : lit l'historique sans motif interne.
select tap.login('a3000000-0000-0000-0000-0000000000d3');
create temp table ev_hist as
select public.get_application_status_history((select app1 from fx)) as h,
       public.get_application_decisions((select app1 from fx)) as d;
grant select on ev_hist to public;
select tap.ok(
    (select jsonb_array_length(h -> 'items') = 6 and not (h::text like '%internal_reason%')
        and not (h::text like '%MOTIF-INTERNE%') and (h ->> 'internal_included')::boolean = false
     from ev_hist),
    'D13k évaluateur affecté : historique sans motifs internes');
select tap.ok(
    (select jsonb_array_length(d -> 'items') = 4 and not (d::text like '%internal_reason%')
        and not (d::text like '%MOTIF-INTERNE%')
     from ev_hist),
    'D13l évaluateur affecté : décisions sans motifs internes');
select tap.refused($$select internal_reason from public.application_decisions$$,
    'D13m évaluateur : lecture directe des motifs refusée');
reset role;

-- Évaluateur non affecté : refus.
select tap.login('a5000000-0000-0000-0000-0000000000d5');
select tap.ok(public.get_application_status_history((select app1 from fx)) ->> '_access' = 'denied',
    'D13n évaluateur non affecté : historique refusé');
reset role;

-- Administrateur : motifs internes disponibles et consultation journalisée.
select tap.login('a2000000-0000-0000-0000-0000000000d2');
create temp table adm_hist as
select public.get_application_status_history((select app1 from fx)) as h,
       public.get_application_decisions((select app1 from fx)) as d;
grant select on adm_hist to public;
select tap.ok(
    (select (h ->> 'internal_included')::boolean
        and h::text like '%MOTIF-INTERNE-CONFIDENTIEL%'
        and jsonb_array_length(d -> 'items') = 4
        and d::text like '%MOTIF-INTERNE-CONFIDENTIEL%'
     from adm_hist),
    'D13o administrateur : motifs internes disponibles');
reset role;
select tap.ok(
    exists (select 1 from public.audit_logs
            where action = 'application.decisions_viewed' and outcome = 'success'
              and actor_id = 'a2000000-0000-0000-0000-0000000000d2'
              and (metadata ->> 'internal_included')::boolean)
    and exists (select 1 from public.audit_logs
                where action = 'application.status_history_viewed' and outcome = 'denied'
                  and actor_id = 'a5000000-0000-0000-0000-0000000000d5'),
    'D13p consultation des motifs journalisée ; refus d''un agent journalisé');

-- Instructeur sans droit de lecture des motifs : historique sans motif.
select tap.login('a7000000-0000-0000-0000-0000000000d7');
select tap.ok(
    (select not (public.get_application_status_history((select app1 from fx))::text like '%MOTIF-INTERNE%')
        and not (public.get_application_decisions((select app1 from fx))::text like '%MOTIF-INTERNE%')),
    'D13q agent sans droit de lecture des motifs : aucun motif renvoyé');
reset role;

-- La fiche de dossier du module G ne divulgue pas les motifs.
select tap.login('a3000000-0000-0000-0000-0000000000d3');
select tap.ok(
    (select not (public.get_application_detail((select app1 from fx))::text like '%MOTIF-INTERNE%')),
    'D13r fiche de dossier (module G) : aucun motif interne');
reset role;


-- ============================================================
-- D14 : atomicité (panne simulée) et état après échec
-- ============================================================
-- Un déclencheur d'essai échoue lors de l'écriture de la notification du
-- candidat : tout le changement (statut, historique, décision, audit,
-- tâches) doit être annulé. Panne SIMULÉE, pas une coupure réelle.
create function tap.fail_notification() returns trigger language plpgsql as $$
begin
    if new.event_type = 'under_review' then
        raise exception 'Panne simulée';
    end if;
    return new;
end;
$$;
create trigger tap_fail_notification before insert on public.candidate_notifications
for each row execute function tap.fail_notification();

create temp table before_fail as
select
    (select count(*) from public.application_status_history) as h,
    (select count(*) from public.application_decisions) as d,
    (select count(*) from public.notification_jobs) as j,
    (select count(*) from public.audit_logs where action = 'application.status_changed') as a;
grant select on before_fail to public;

select tap.login('a1000000-0000-0000-0000-0000000000d1');
do $$
declare
    v_app uuid := (select app_own from fx);
    v_failed boolean := false;
begin
    begin
        perform tap.chg(v_app, 'under_review');
    exception when others then
        v_failed := true;
    end;

    if not v_failed then
        raise exception 'ECHEC : D14a la panne simulée aurait dû interrompre l''opération';
    end if;
    raise notice 'OK    : D14a la panne simulée interrompt l''opération';
end;
$$;
reset role;
drop trigger tap_fail_notification on public.candidate_notifications;

select tap.ok(
    (select status = 'submitted' from public.applications where id = (select app_own from fx))
    and (select h = (select count(*) from public.application_status_history)
            and d = (select count(*) from public.application_decisions)
            and j = (select count(*) from public.notification_jobs)
            and a = (select count(*) from public.audit_logs where action = 'application.status_changed')
         from before_fail),
    'D14b atomicité : statut, historique, décision, tâches et audit inchangés après la panne');

select tap.login('a1000000-0000-0000-0000-0000000000d1');
select tap.ok((tap.chg((select app_own from fx), 'under_review') ->> 'ok')::boolean,
    'D14c après la panne, l''opération peut être refaite normalement');
reset role;


-- ============================================================
-- D15 : matrice exposée, filtrage (module B), fiche (module G)
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000d2');
select tap.ok(
    (select jsonb_array_length(public.list_application_status_transitions() -> 'transitions') = 11
        and jsonb_array_length(public.list_application_status_transitions() -> 'statuses') = 9),
    'D15a la matrice et la nomenclature sont exposées au personnel');
select tap.ok(
    (select bool_and((t ->> 'allowed_for_caller')::boolean)
     from jsonb_array_elements(public.list_application_status_transitions() -> 'transitions') t),
    'D15b administrateur : toutes les transitions autorisées');
select tap.ok(
    (select count(*) = 1 from public.search_applications(
        'd1000000-0000-0000-0000-0000000000d1', p_statuses => array['non_admissible'], p_scope => 'all')),
    'D15c filtrage par statut non_admissible (module B)');
select tap.ok(
    (select count(*) >= 1 from public.search_applications(
        'd1000000-0000-0000-0000-0000000000d1', p_statuses => array['admissible', 'accepted'], p_scope => 'all')),
    'D15d filtrage par statuts admissible et accepted (module B)');
select tap.refused(
    $$select * from public.search_applications('d1000000-0000-0000-0000-0000000000d1', p_statuses => array['inconnu'])$$,
    'D15e statut inconnu refusé par le filtrage');
reset role;

select tap.login('a7000000-0000-0000-0000-0000000000d7');
select tap.ok(
    (select bool_and((t ->> 'allowed_for_caller')::boolean) filter (where t ->> 'required_permission' = 'applications.review.manage')
        and not bool_or((t ->> 'allowed_for_caller')::boolean) filter (where t ->> 'required_permission' <> 'applications.review.manage')
     from jsonb_array_elements(public.list_application_status_transitions() -> 'transitions') t),
    'D15f instructeur : seules les transitions d''examen sont autorisées pour lui');
reset role;

select tap.login('b1000000-0000-0000-0000-0000000000d1');
select tap.refused($$select public.list_application_status_transitions()$$,
    'D15g candidat : matrice interne refusée');
select tap.ok((select count(*) = 0 from public.application_status_transitions),
    'D15h candidat : table des transitions invisible');
reset role;

select tap.ok(
    (select array_agg(c.relname::text order by c.relname) = array['application_decisions','application_status_history']
     from pg_class c join pg_trigger t on t.tgrelid = c.oid
     where t.tgname in ('application_decisions_immutable', 'application_status_history_immutable')),
    'D15i déclencheurs d''immutabilité présents sur les deux historiques');

rollback;

\echo 'TOUS LES TESTS DU MODULE D SONT PASSÉS'
