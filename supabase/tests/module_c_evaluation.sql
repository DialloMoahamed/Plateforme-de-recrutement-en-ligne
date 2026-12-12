-- ============================================================
-- Tests du module C : évaluation et notation (backend)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_c_evaluation.sql
--
-- Le script s'arrête à la première assertion en échec.
-- La CONCURRENCE réelle (deux sessions) est testée à part :
-- supabase/tests/module_c_concurrency.sh (voir son en-tête).
-- L'atomicité est testée ici par une panne SIMULÉE (déclencheur qui
-- échoue) : ce n'est PAS une coupure réelle de la base.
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

create function tap.make_app(p_user uuid, p_offer uuid, p_submit boolean default true)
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
    if p_submit then
        perform public.submit_application(v_id);
    end if;
    execute 'reset role';
    return v_id;
end;
$$;

create function tap.chg(p_app uuid, p_status text, p_reason text default null)
returns jsonb language sql as $$
    select public.change_application_status(p_app, p_status, p_reason, null, null, null)
$$;
grant execute on function tap.chg(uuid, text, text) to public;

-- Nombre de lignes touchées par une instruction (0 = filtrée par la RLS).
create function tap.affected(p_sql text) returns bigint language plpgsql as $$
declare n bigint;
begin
    execute p_sql;
    get diagnostics n = row_count;
    return n;
end;
$$;
grant execute on function tap.affected(text) to public;

-- Raccourcis lisibles
create function tap.code(p_json jsonb) returns text language sql as $$
    select p_json ->> 'code'
$$;

create function tap.save(p_app uuid, p_scores jsonb, p_comment text default null,
                         p_submit boolean default false, p_expected int default null,
                         p_req uuid default null)
returns jsonb language sql as $$
    select public.save_evaluation(p_app, p_scores, p_comment, p_submit, p_expected, p_req)
$$;
grant execute on function tap.save(uuid, jsonb, text, boolean, int, uuid) to public;
grant execute on function tap.code(jsonb) to public;

-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   a1 super administrateur         a2 administrateur recrutement
--   a3 évaluateur affecté (app1)    a4 observateur affecté (app1)
--   a5 évaluateur NON affecté       a6 administrateur ET candidat
--   a7 « instructeur » (lecture seule, sans droit d'évaluer)
--   a8 second évaluateur affecté (app1)
--   b1..b8 candidats

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
select ('a' || n || '000000-0000-0000-0000-0000000000c' || n)::uuid,
       'c-a' || n || '@test.invalid', '+2277000' || (500 + n),
       now(), now(), '{}'::jsonb
from generate_series(1, 8) as n;

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
select ('b' || n || '000000-0000-0000-0000-0000000000c' || n)::uuid,
       'c-b' || n || '@test.invalid', '+2277000' || (600 + n),
       now(), now(),
       json_build_object('first_name', 'Cand' || n, 'last_name', 'Test')::jsonb
from generate_series(1, 8) as n;

-- a6 est aussi candidat : il lui faut un profil nommé.
update auth.users
set raw_user_meta_data = '{"first_name":"Admin","last_name":"Candidat"}'
where id = 'a6000000-0000-0000-0000-0000000000c6';

insert into public.roles (code, name, description, is_system)
values ('test_instructor', 'Instructeur (test)', 'Rôle d''essai du module C', false);

insert into public.role_permissions (role_code, permission_code)
values ('test_instructor', 'applications.read.all'),
       ('test_instructor', 'applications.review.manage');

insert into public.user_roles (user_id, role_code)
values
    ('a1000000-0000-0000-0000-0000000000c1', 'super_admin'),
    ('a2000000-0000-0000-0000-0000000000c2', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-0000000000c3', 'evaluator'),
    ('a4000000-0000-0000-0000-0000000000c4', 'observer'),
    ('a5000000-0000-0000-0000-0000000000c5', 'evaluator'),
    ('a6000000-0000-0000-0000-0000000000c6', 'recruitment_admin'),
    ('a7000000-0000-0000-0000-0000000000c7', 'test_instructor'),
    ('a8000000-0000-0000-0000-0000000000c8', 'evaluator');

-- Offre 1 : trois critères (10 + 20 + 5 = 35 points).
insert into public.recruitment_offers
    (id, reference, title, description, location, opens_at, closes_at)
values
    ('d1000000-0000-0000-0000-0000000000c1', 'MOD-C-001', 'Offre module C', 'Description',
        'Niamey', now() - interval '1 day', now() + interval '10 days'),
    ('d2000000-0000-0000-0000-0000000000c2', 'MOD-C-002', 'Offre module C bis', 'Description',
        'Niamey', now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points, display_order)
values
    ('d1000000-0000-0000-0000-0000000000c1', 'diplome', 'Diplôme', 10, 1),
    ('d1000000-0000-0000-0000-0000000000c1', 'experience', 'Expérience', 20, 2),
    ('d1000000-0000-0000-0000-0000000000c1', 'entretien', 'Entretien', 5, 3);

-- Offre 2 : un critère actif et un critère DÉSACTIVÉ.
insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points, is_active)
values
    ('d2000000-0000-0000-0000-0000000000c2', 'actif', 'Critère actif', 8, true),
    ('d2000000-0000-0000-0000-0000000000c2', 'inactif', 'Critère désactivé', 8, false);

alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers set status = 'published', published_at = now()
where reference in ('MOD-C-001', 'MOD-C-002');
alter table public.recruitment_offers enable trigger user;

-- Candidatures : app1..app7 sur l'offre 1 (app7 reste BROUILLON), app_own = a6,
-- app_o2 sur l'offre 2.
select tap.make_app('b1000000-0000-0000-0000-0000000000c1', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b2000000-0000-0000-0000-0000000000c2', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b3000000-0000-0000-0000-0000000000c3', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b4000000-0000-0000-0000-0000000000c4', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b5000000-0000-0000-0000-0000000000c5', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b6000000-0000-0000-0000-0000000000c6', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b7000000-0000-0000-0000-0000000000c7', 'd1000000-0000-0000-0000-0000000000c1', false);
select tap.make_app('a6000000-0000-0000-0000-0000000000c6', 'd1000000-0000-0000-0000-0000000000c1');
select tap.make_app('b8000000-0000-0000-0000-0000000000c8', 'd2000000-0000-0000-0000-0000000000c2');

create temp table fx as
select
    (select id from public.applications where candidate_id = 'b1000000-0000-0000-0000-0000000000c1') as app1,
    (select id from public.applications where candidate_id = 'b2000000-0000-0000-0000-0000000000c2') as app2,
    (select id from public.applications where candidate_id = 'b3000000-0000-0000-0000-0000000000c3') as app3,
    (select id from public.applications where candidate_id = 'b4000000-0000-0000-0000-0000000000c4') as app4,
    (select id from public.applications where candidate_id = 'b5000000-0000-0000-0000-0000000000c5') as app5,
    (select id from public.applications where candidate_id = 'b6000000-0000-0000-0000-0000000000c6') as app6,
    (select id from public.applications where candidate_id = 'b7000000-0000-0000-0000-0000000000c7') as app7,
    (select id from public.applications where candidate_id = 'a6000000-0000-0000-0000-0000000000c6') as app_own,
    (select id from public.applications where candidate_id = 'b8000000-0000-0000-0000-0000000000c8') as app_o2,
    (select id from public.evaluation_criteria where criterion_key = 'diplome') as c1,
    (select id from public.evaluation_criteria where criterion_key = 'experience') as c2,
    (select id from public.evaluation_criteria where criterion_key = 'entretien') as c3,
    (select id from public.evaluation_criteria where criterion_key = 'actif') as c_actif;
grant select on fx to public;

-- Affectations (insertion directe par le propriétaire : le test porte sur
-- l'évaluation, pas sur le module A).
insert into public.application_assignments (application_id, user_id, assignment_type)
select app1, 'a3000000-0000-0000-0000-0000000000c3'::uuid, 'evaluator' from fx
union all
select app1, 'a8000000-0000-0000-0000-0000000000c8'::uuid, 'evaluator' from fx
union all
select app1, 'a4000000-0000-0000-0000-0000000000c4'::uuid, 'observer' from fx;

-- Instantané de référence des statuts et de l'historique des statuts (C13).
create temp table ref_statuses as
select id, status from public.applications;
grant select on ref_statuses to public;

-- ============================================================
-- C01 : source unique de la fenêtre d'évaluation
-- ============================================================
select tap.ok(
    private.evaluation_open_statuses() = array['under_review','admissible'],
    'C01a la fenêtre d''évaluation = under_review + admissible (source unique)');

select tap.ok(
    (select coalesce(array_agg(p.proname::text order by p.proname), '{}')
            = array['enqueue_application_notifications', 'evaluation_open_statuses', 'search_applications']
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname in ('private', 'public') and p.prokind = 'f'
       and pg_get_functiondef(p.oid) like '%''under_review''%'),
    'C01b dans toute la base, seules la source unique, les notifications et la recherche (module B) citent under_review');
select tap.ok(
    (select count(*) = 0 from pg_policies
     where tablename in ('evaluations', 'evaluation_scores', 'evaluation_criteria')
       and (coalesce(qual, '') || coalesce(with_check, '')) like '%under_review%'),
    'C01c aucune politique RLS d''évaluation ne répète la liste de statuts');

-- ============================================================
-- C02 : fenêtre d'évaluation, statut par statut (administrateur a2)
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000c2');

select tap.ok(
    (select not private.can_evaluate_application(app2) from fx),
    'C02a submitted : évaluation refusée');
select tap.ok(
    (select not private.can_evaluate_application(app7) from fx),
    'C02b draft : évaluation refusée');

select tap.ok((tap.chg((select app1 from fx), 'under_review') ->> 'ok')::boolean,
    'C02c app1 passe en examen');
select tap.ok((tap.chg((select app3 from fx), 'under_review') ->> 'ok')::boolean, 'C02d app3 en examen');
select tap.ok((tap.chg((select app4 from fx), 'under_review') ->> 'ok')::boolean, 'C02e app4 en examen');
select tap.ok((tap.chg((select app5 from fx), 'under_review') ->> 'ok')::boolean, 'C02f app5 en examen');
select tap.ok((tap.chg((select app6 from fx), 'under_review') ->> 'ok')::boolean, 'C02g app6 en examen');
select tap.ok((tap.chg((select app_own from fx), 'under_review') ->> 'ok')::boolean, 'C02h app_own en examen');
select tap.ok((tap.chg((select app_o2 from fx), 'under_review') ->> 'ok')::boolean, 'C02i app_o2 en examen');

select tap.ok(
    (select private.can_evaluate_application(app1) and private.can_evaluate_application(app3) from fx),
    'C02j under_review : évaluation autorisée');

select tap.ok((tap.chg((select app3 from fx), 'non_admissible', 'dossier incomplet') ->> 'ok')::boolean,
    'C02k app3 : non admissible');
select tap.ok((select not private.can_evaluate_application(app3) from fx),
    'C02l non_admissible : évaluation refusée');

select tap.ok((tap.chg((select app4 from fx), 'admissible', 'conforme') ->> 'ok')::boolean, 'C02m app4 admissible');
select tap.ok((select private.can_evaluate_application(app4) from fx),
    'C02n admissible : évaluation AUTORISÉE (décision client)');
select tap.ok((tap.chg((select app4 from fx), 'waitlisted', 'liste d''attente') ->> 'ok')::boolean,
    'C02o app4 : liste d''attente');
select tap.ok((select not private.can_evaluate_application(app4) from fx),
    'C02p waitlisted : évaluation refusée');

select tap.ok((tap.chg((select app5 from fx), 'admissible', 'conforme') ->> 'ok')::boolean, 'C02q app5 admissible');
select tap.ok((tap.chg((select app5 from fx), 'shortlisted', 'présélection') ->> 'ok')::boolean, 'C02r app5 présélectionné');
select tap.ok((select not private.can_evaluate_application(app5) from fx),
    'C02s shortlisted : évaluation refusée');
select tap.ok((tap.chg((select app5 from fx), 'accepted', 'retenu') ->> 'ok')::boolean, 'C02t app5 accepté');
select tap.ok((select not private.can_evaluate_application(app5) from fx),
    'C02u accepted : évaluation refusée');

select tap.ok((tap.chg((select app6 from fx), 'admissible', 'conforme') ->> 'ok')::boolean, 'C02v app6 admissible');
select tap.ok((tap.chg((select app6 from fx), 'rejected', 'non retenu') ->> 'ok')::boolean, 'C02w app6 rejeté');
select tap.ok((select not private.can_evaluate_application(app6) from fx),
    'C02x rejected : évaluation refusée');
reset role;

-- ============================================================
-- C03 : saisie par l'évaluateur affecté (a3) sur app1 (under_review)
-- ============================================================
select tap.login('a3000000-0000-0000-0000-0000000000c3');

select tap.ok(
    (select (tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 7, 'comment', 'bon niveau'),
        jsonb_build_object('criterion_id', c2, 'score', 12)),
        'SECRET-APPRECIATION-XYZ') ->> 'ok')::boolean from fx),
    'C03a brouillon partiel enregistré (2 critères sur 3)');

select tap.ok(
    (select tap.code(tap.save(app1, '[]'::jsonb, null, true)) = 'incomplete' from fx),
    'C03b soumission d''une évaluation incomplète refusée (code incomplete)');

select tap.ok(
    (select (select count(*) from public.evaluation_scores es
             join public.evaluations e on e.id = es.evaluation_id
             where e.application_id = fx.app1) = 2 from fx),
    'C03c le refus n''a rien écrit : toujours 2 notes');

select tap.ok(
    (select jsonb_array_length(public.list_evaluation_criteria('d1000000-0000-0000-0000-0000000000c1') -> 'criteria') = 3),
    'C03c0 évaluateur affecté : lit la grille de son offre (dossier en examen)');

select tap.ok(
    (select (tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c3, 'score', 3)), null, true) ->> 'status') = 'submitted' from fx),
    'C03d complétée et soumise : révision 1');

reset role;  -- la table d'historique n'est lisible que par le propriétaire
select tap.ok(
    (select (select count(*) from public.evaluation_revisions r where r.application_id = fx.app1) = 1 from fx),
    'C03e un instantané immuable est conservé à la soumission');
reset role;

-- ============================================================
-- C04 : bornes des notes, critères étrangers (évaluateur a8)
-- ============================================================
select tap.login('a8000000-0000-0000-0000-0000000000c8');

select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', -1)))) = 'score_out_of_range' from fx),
    'C04a note négative refusée');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 10.01)))) = 'score_out_of_range' from fx),
    'C04b note supérieure au maximum refusée');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 5.123)))) = 'score_out_of_range' from fx),
    'C04c plus de deux décimales refusé');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c_actif, 'score', 1)))) = 'unknown_criterion' from fx),
    'C04d critère d''une autre offre refusé');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', gen_random_uuid(), 'score', 1)))) = 'unknown_criterion' from fx),
    'C04e critère inexistant refusé');
select tap.refused(
    $$select tap.save((select app1 from fx), jsonb_build_array(jsonb_build_object('criterion_id', (select c1 from fx), 'score', 'abc')))$$,
    'C04f note non numérique : erreur de saisie levée');
select tap.refused(
    $$select tap.save((select app1 from fx), jsonb_build_array(jsonb_build_object('criterion_id', (select c1 from fx), 'score', 1, 'inconnu', 1)))$$,
    'C04g champ inconnu dans une note refusé');
select tap.refused(
    $$select tap.save((select app1 from fx), jsonb_build_array(jsonb_build_object('criterion_id', (select c1 from fx), 'score', 1), jsonb_build_object('criterion_id', (select c1 from fx), 'score', 2)))$$,
    'C04h critère noté deux fois dans la même demande refusé');

select tap.ok(
    (select (tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 0),
        jsonb_build_object('criterion_id', c2, 'score', 20),
        jsonb_build_object('criterion_id', c3, 'score', 5)), null, false) ->> 'ok')::boolean from fx),
    'C04i bornes incluses acceptées (0 et maximum)');

select tap.ok(
    (select (tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 9),
        jsonb_build_object('criterion_id', c2, 'score', 15),
        jsonb_build_object('criterion_id', c3, 'score', 4)), 'avis a8', true) ->> 'status') = 'submitted' from fx),
    'C04j second évaluateur : évaluation soumise (9 + 15 + 4 = 28)');
reset role;

-- ============================================================
-- C05 : droits par rôle
-- ============================================================
select tap.login('a5000000-0000-0000-0000-0000000000c5');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 1)))) = 'not_found' from fx),
    'C05a évaluateur NON affecté : dossier introuvable (404 uniforme)');
select tap.ok(
    (select tap.code(public.reopen_evaluation(app1)) = 'not_found' from fx),
    'C05b évaluateur non affecté : réouverture introuvable');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000c4');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 1)))) = 'forbidden' from fx),
    'C05c observateur : évaluation refusée (forbidden)');
reset role;

select tap.login('a7000000-0000-0000-0000-0000000000c7');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 1)))) = 'forbidden' from fx),
    'C05d instructeur sans droit d''évaluer : refusé');
reset role;

select tap.login('b1000000-0000-0000-0000-0000000000c1');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 10)))) = 'not_found' from fx),
    'C05e candidat : dossier introuvable, aucune note possible');
select tap.ok(
    (select public.get_my_evaluation(app1) ->> '_access' = 'denied' from fx),
    'C05f candidat : lecture d''évaluation refusée (404)');
select tap.ok(
    (select public.get_application_evaluations(app1) ->> '_access' = 'denied' from fx),
    'C05g candidat : comparatif refusé (404)');
select tap.ok(
    (select count(*) = 0 from public.evaluations)
    and (select count(*) = 0 from public.evaluation_scores)
    and (select count(*) = 0 from public.internal_comments),
    'C05h candidat : aucune évaluation, note ni observation lisible');
reset role;

set local role anon;
select tap.refused($$select public.save_evaluation(gen_random_uuid(), '[]'::jsonb)$$,
    'C05i anonyme : save_evaluation refusée');
select tap.refused($$select public.get_application_evaluations(gen_random_uuid())$$,
    'C05j anonyme : comparatif refusé');
select tap.refused($$select * from public.evaluations$$, 'C05k anonyme : table evaluations refusée');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok(
    (select (tap.save(app_own, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 6)), null, false) ->> 'ok')::boolean from fx),
    'C05l administrateur a2 (accès global) : peut évaluer un dossier en examen');
reset role;

select tap.login('a1000000-0000-0000-0000-0000000000c1');
select tap.ok(
    (select (tap.save(app_own, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 5)), null, false) ->> 'ok')::boolean from fx),
    'C05m super administrateur : peut évaluer');
reset role;

-- ============================================================
-- C06 : auto-évaluation interdite (a6 est administrateur ET candidat)
-- ============================================================
select tap.login('a6000000-0000-0000-0000-0000000000c6');
select tap.ok(
    (select tap.code(tap.save(app_own, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 10)))) = 'own_application' from fx),
    'C06a auto-évaluation refusée (own_application)');
select tap.ok((select not private.can_evaluate_application(app_own) from fx),
    'C06b can_evaluate_application faux pour sa propre candidature');
select tap.refused(
    $$insert into public.evaluations (application_id) values ((select app_own from fx))$$,
    'C06c insertion directe d''une auto-évaluation refusée');
select tap.ok(
    (select tap.code(public.add_application_observation(app_own, 'auto-commentaire')) = 'own_application' from fx),
    'C06d auto-observation refusée');
select tap.ok(
    (select public.get_application_evaluations(app_own) ->> '_access' = 'denied' from fx),
    'C06e l''agent ne consulte pas les évaluations de sa propre candidature');
-- Mais il peut évaluer les AUTRES candidatures.
select tap.ok(
    (select (tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 4)), null, false) ->> 'ok')::boolean from fx),
    'C06f le même agent peut évaluer un autre dossier');
reset role;

-- ============================================================
-- C07 : passage under_review -> admissible sans perte, puis révision
-- ============================================================
create temp table before_adm as
select e.id as eval_id, e.revision_no,
       (select count(*) from public.evaluation_scores es where es.evaluation_id = e.id) as n_scores,
       (select sum(es.score) from public.evaluation_scores es where es.evaluation_id = e.id) as total
from public.evaluations e
where e.application_id = (select app1 from fx)
  and e.evaluator_id = 'a3000000-0000-0000-0000-0000000000c3';
grant select on before_adm to public;

select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok((tap.chg((select app1 from fx), 'admissible', 'dossier conforme') ->> 'ok')::boolean,
    'C07a app1 déclaré admissible');
reset role;

select tap.ok(
    (select b.n_scores = 3 and b.total = 22
        and (select count(*) from public.evaluation_scores es where es.evaluation_id = b.eval_id) = 3
        and (select sum(score) from public.evaluation_scores where evaluation_id = b.eval_id) = 22
     from before_adm b),
    'C07b les évaluations sont conservées intégralement après admissible');

select tap.login('a3000000-0000-0000-0000-0000000000c3');
select tap.ok(
    (select (public.get_my_evaluation(app1) ->> 'window_open')::boolean
        and (public.get_my_evaluation(app1) ->> 'can_evaluate')::boolean from fx),
    'C07c admissible : l''évaluateur voit la fenêtre ouverte');

select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 8)))) = 'evaluation_submitted' from fx),
    'C07d une évaluation soumise ne se modifie pas sans réouverture');

select tap.ok(
    (select (public.reopen_evaluation(app1, 1) ->> 'revision_no')::int = 2 from fx),
    'C07e réouverture : révision 2 (admissible)');
select tap.ok(
    (select tap.code(public.reopen_evaluation(app1, 1)) = 'stale_revision' from fx),
    'C07f révision attendue périmée refusée (stale_revision)');
select tap.ok(
    (select (public.reopen_evaluation(app1, 2) ->> 'ok')::boolean
        and (public.reopen_evaluation(app1) ->> 'status') = 'draft' from fx),
    'C07g réouvrir une évaluation déjà ouverte est sans effet');

select tap.ok(
    (select (tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 8)), null, true, 2) ->> 'revision_no')::int = 2 from fx),
    'C07h révision 2 resoumise (8 + 12 + 3 = 23)');

select tap.ok(
    (select jsonb_array_length(r -> 'revisions') = 2
        and (select min((x ->> 'total_score')::numeric) from jsonb_array_elements(r -> 'revisions') x) = 22
        and (select max((x ->> 'total_score')::numeric) from jsonb_array_elements(r -> 'revisions') x) = 23
     from (select public.list_evaluation_revisions((select app1 from fx)) as r) q),
    'C07i l''historique garde la version 1 (22) ET la version 2 (23)');
select tap.ok(
    (select public.list_evaluation_revisions(app1) ->> 'scope' = 'own'
        and jsonb_array_length(public.list_evaluation_revisions(app1) -> 'revisions') = 2 from fx),
    'C07j l''évaluateur lit SES révisions seulement');
reset role;

select tap.refused(
    $$update public.evaluation_revisions set total_score = 0$$,
    'C07k historique des révisions : modification refusée');
select tap.refused(
    $$delete from public.evaluation_revisions$$,
    'C07l historique des révisions : suppression refusée');
select tap.refused(
    $$truncate public.evaluation_revisions$$,
    'C07m historique des révisions : truncate refusé');

-- ============================================================
-- C08 : lecture seule dès que la candidature quitte la fenêtre
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok((tap.chg((select app1 from fx), 'shortlisted', 'présélection') ->> 'ok')::boolean,
    'C08a app1 présélectionné');
reset role;

select tap.login('a3000000-0000-0000-0000-0000000000c3');
select tap.ok(
    (select tap.code(tap.save(app1, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 1)))) = 'window_closed' from fx),
    'C08b saisie refusée après shortlisted (window_closed)');
select tap.ok(
    (select tap.code(public.reopen_evaluation(app1)) = 'window_closed' from fx),
    'C08c réouverture refusée après shortlisted');
select tap.ok(
    tap.affected($$update public.evaluation_scores set score = 0$$) = 0,
    'C08d note : la modification directe n''atteint aucune ligne (lecture seule)');select tap.ok(
    (select sum(es.score) = 23 from public.evaluation_scores es
     join public.evaluations e on e.id = es.evaluation_id
     where e.application_id = (select app1 from fx)
       and e.evaluator_id = 'a3000000-0000-0000-0000-0000000000c3'),
    'C08e les notes de a3 sont intactes (23)');
select tap.ok(
    (select public.get_my_evaluation(app1) -> 'evaluation' ->> 'status' = 'submitted'
        and not (public.get_my_evaluation(app1) ->> 'window_open')::boolean from fx),
    'C08f lecture seule : l''évaluateur relit son évaluation, fenêtre fermée');
reset role;

-- Dossiers hors fenêtre : refus pour tous (waitlisted, accepted, rejected, non_admissible, submitted, draft)
select tap.login('a1000000-0000-0000-0000-0000000000c1');
select tap.ok(
    (select bool_and(tap.code(tap.save(x.id, jsonb_build_array(
        jsonb_build_object('criterion_id', fx.c1, 'score', 1)))) = 'window_closed')
     from fx, (select app2 as id from fx union all select app3 from fx union all select app4 from fx
               union all select app5 from fx union all select app6 from fx union all select app7 from fx) x),
    'C08g submitted, draft, non_admissible, waitlisted, accepted, rejected : saisie refusée même au super administrateur');
reset role;

-- ============================================================
-- C09 : confidentialité des appréciations et comparaison réservée
-- ============================================================
select tap.login('a3000000-0000-0000-0000-0000000000c3');
select tap.ok(
    (select count(*) = 1 from public.evaluations
     where application_id = (select app1 from fx)),
    'C09a évaluateur : ne voit que SA propre évaluation (SELECT direct)');
select tap.ok(
    (select count(*) = 3 from public.evaluation_scores),
    'C09b évaluateur : ne voit que SES notes');
select tap.ok(
    (select tap.code(public.get_application_evaluations(app1)) = 'forbidden' from fx),
    'C09c évaluateur : comparatif inter-évaluateurs refusé (forbidden)');
select tap.ok(
    (select tap.code(public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1')) = 'forbidden'),
    'C09d évaluateur : tableau comparatif de l''offre refusé');
select tap.refused($$select * from public.evaluation_revisions$$,
    'C09e historique : SELECT direct refusé');
select tap.refused($$select * from public.evaluation_requests$$,
    'C09f demandes idempotentes : SELECT direct refusé');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000c4');
select tap.ok(
    (select count(*) = 0 from public.evaluations)
    and (select count(*) = 0 from public.evaluation_scores),
    'C09g observateur : aucune évaluation lisible');
select tap.ok(
    (select tap.code(public.get_application_evaluations(app1)) = 'forbidden' from fx),
    'C09h observateur : comparatif refusé');
reset role;

select tap.login('a5000000-0000-0000-0000-0000000000c5');
select tap.ok(
    (select public.get_application_evaluations(app1) ->> '_access' = 'denied' from fx)
    and (select public.get_my_evaluation(app1) ->> '_access' = 'denied' from fx),
    'C09i évaluateur non affecté : même réponse qu''un dossier inexistant');
reset role;

select tap.login('a8000000-0000-0000-0000-0000000000c8');
select tap.ok(
    (select count(*) = 1 and bool_and(evaluator_id = 'a8000000-0000-0000-0000-0000000000c8')
     from public.evaluations where application_id = (select app1 from fx)),
    'C09j un évaluateur ne voit jamais l''évaluation d''un autre évaluateur');
reset role;

-- ============================================================
-- C10 : vue comparative (résultats bruts, méthode provisoire)
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok(
    (select (public.get_application_evaluations(app1) -> 'summary' ->> 'submitted_count')::int = 2
        and (public.get_application_evaluations(app1) -> 'summary' ->> 'min_total')::numeric = 23
        and (public.get_application_evaluations(app1) -> 'summary' ->> 'max_total')::numeric = 28
        and (public.get_application_evaluations(app1) -> 'summary' ->> 'spread')::numeric = 5 from fx),
    'C10a comparatif : 2 évaluateurs, dernière version soumise (23 et 28), écart 5');
select tap.ok(
    (select (public.get_application_evaluations(app1) -> 'summary' ->> 'provisional_mean_total')::numeric = 25.5
        and (public.get_application_evaluations(app1) ->> 'max_total_points')::numeric = 35 from fx),
    'C10b moyenne PROVISOIRE (25,5 sur 35) calculée à la lecture');
select tap.ok(
    (select public.get_application_evaluations(app1) -> 'method' ->> 'provisional_aggregate' like '%PROVISOIRE%D04%'
        and public.get_application_evaluations(app1) -> 'method' ->> 'evaluator_count_rule' like '%D05%' from fx),
    'C10c la méthode est étiquetée provisoire et renvoie à D04 / D05');
select tap.ok(
    (select not exists (
        select 1
        from (select public.get_application_evaluations(app1) as r from fx) q,
             lateral (select jsonb_object_keys(q.r) k
                      union all select jsonb_object_keys(q.r -> 'summary')
                      union all select jsonb_object_keys(e)
                           from jsonb_array_elements(q.r -> 'evaluations') e) ks
        where ks.k ~* '(rank|classement|final|officiel|winner|score_percentage)')),
    'C10d aucune clé de classement ni de « note finale » dans le résultat');select tap.ok(
    (select jsonb_array_length(public.get_application_evaluations(app1) -> 'criteria_stats') = 3
        and (select (s ->> 'spread')::numeric = 1
             from jsonb_array_elements(public.get_application_evaluations(app1) -> 'criteria_stats') s
             where (s ->> 'criterion_id')::uuid = fx.c1) from fx),
    'C10e détail des écarts par critère (diplôme : 8 contre 9 = 1)');
select tap.ok(
    (select public.get_application_evaluations(app1) -> 'evaluations' -> 0 ->> 'overall_comment' is not null
        or public.get_application_evaluations(app1) -> 'evaluations' -> 1 ->> 'overall_comment' is not null from fx),
    'C10f les habilités voient les appréciations');

-- Tableau de l'offre : ordre par ancienneté, JAMAIS par note.
select tap.ok(
    (select (tap.save(app_own, jsonb_build_array(
        jsonb_build_object('criterion_id', c1, 'score', 10),
        jsonb_build_object('criterion_id', c2, 'score', 20),
        jsonb_build_object('criterion_id', c3, 'score', 5)), null, true) ->> 'status') = 'submitted' from fx),
    'C10g0 seconde candidature évaluée (plus récente, mieux notée : 35)');
select tap.ok(
    (select (public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1') ->> 'total')::int = 2),
    'C10g tableau de l''offre : 2 candidatures évaluées (app1 et app_own)');
select tap.ok(
    (select (r ->> 'application_id')::uuid = (select app1 from fx)
        and (r ->> 'provisional_mean_total')::numeric = 25.5
     from jsonb_array_elements(public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1') -> 'items') with ordinality t(r, n)
     where n = 1),
    'C10h ordre par ancienneté et non par note (la plus ancienne, moins bien notée, est première)');
select tap.ok(
    (select jsonb_array_length(public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1', 1, 0) -> 'items') = 1
        and jsonb_array_length(public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1', 1, 1) -> 'items') = 1
        and jsonb_array_length(public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1', 1, 2) -> 'items') = 0),
    'C10h2 pagination (limit / offset)');select tap.refused($$select public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1', 0, 0)$$,
    'C10i pagination invalide refusée');
select tap.ok(
    (select tap.code(public.list_offer_evaluation_results(gen_random_uuid())) = 'not_found'),
    'C10j offre inconnue : not_found');
select tap.ok(
    (select not (public.list_offer_evaluation_results('d1000000-0000-0000-0000-0000000000c1')::text like '%SECRET-APPRECIATION%')),
    'C10k le tableau de l''offre ne contient aucune appréciation');
select tap.ok(
    (select public.list_evaluation_revisions(app1) ->> 'scope' = 'all_evaluators'
        and jsonb_array_length(public.list_evaluation_revisions(app1) -> 'revisions') = 3 from fx),
    'C10l habilités : historique de TOUS les évaluateurs (3 versions)');
select tap.ok(
    (select count(*) >= 2 from public.evaluations),
    'C10m habilités : lecture directe de toutes les évaluations');
reset role;

-- ============================================================
-- C11 : grilles d'évaluation et verrouillage (D37)
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000c2');

select tap.ok(
    (select (public.save_evaluation_criterion('d1000000-0000-0000-0000-0000000000c1', null,
        '{"criterion_key":"nouveau","title":"Nouveau","max_points":5}') ->> 'code') = 'criteria_locked'),
    'C11a offre publiée avec candidatures : ajout de critère refusé (criteria_locked)');
select tap.ok(
    (select tap.code(public.save_evaluation_criterion('d1000000-0000-0000-0000-0000000000c1', (select c1 from fx),
        '{"max_points":50}')) = 'criteria_locked' from fx),
    'C11b modification de barème refusée après candidature soumise');
select tap.ok(
    (select tap.code(public.delete_evaluation_criterion('d1000000-0000-0000-0000-0000000000c1', (select c1 from fx))) = 'criteria_locked' from fx),
    'C11c suppression de critère refusée');
reset role;

select tap.refused(
    $$update public.evaluation_criteria set max_points = 99 where criterion_key = 'diplome'$$,
    'C11d modification directe de la grille refusée (verrous existants conservés)');
select tap.refused(
    $$insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points) values ('d1000000-0000-0000-0000-0000000000c1','x','Titre',3)$$,
    'C11e insertion directe refusée après candidature soumise');

-- La grille figée d'une candidature ne change jamais.
select tap.refused(
    $$update public.applications set evaluation_criteria_snapshot = '[]'::jsonb where id = (select app1 from fx)$$,
    'C11f la copie figée de la grille est immuable');

-- Les critères désactivés ne sont pas figés.
select tap.ok(
    (select jsonb_array_length(a.evaluation_criteria_snapshot) = 1
        and a.evaluation_criteria_snapshot -> 0 ->> 'criterion_key' = 'actif'
     from public.applications a where a.id = (select app_o2 from fx)),
    'C11g seul le critère actif est figé sur la candidature (offre 2)');

-- Offre en brouillon : gestion complète de la grille.
insert into public.recruitment_offers (id, reference, title, description, location, opens_at, closes_at)
values ('d3000000-0000-0000-0000-0000000000c3', 'MOD-C-003', 'Offre brouillon', 'Description',
        'Niamey', now() + interval '1 day', now() + interval '20 days');

select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok(
    (select (public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null,
        '{"criterion_key":"cle_a","title":"Critère A","max_points":10,"display_order":1}') ->> 'ok')::boolean),
    'C11h grille en brouillon : création d''un critère');
select tap.ok(
    (select tap.code(public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null,
        '{"criterion_key":"cle_a","title":"Doublon","max_points":10}')) = 'duplicate_key'),
    'C11i clé en double refusée (duplicate_key)');
select tap.refused(
    $$select public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null, '{"criterion_key":"cle_b","title":"B","max_points":0}')$$,
    'C11j barème nul refusé');
select tap.refused(
    $$select public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null, '{"criterion_key":"cle_b","title":"B","max_points":-4}')$$,
    'C11k barème négatif refusé');
select tap.refused(
    $$select public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null, '{"criterion_key":"cle_b","title":"B","max_points":99999}')$$,
    'C11l barème démesuré refusé');
select tap.refused(
    $$select public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null, '{"criterion_key":"cle_b","title":"B","max_points":3,"inconnu":1}')$$,
    'C11m champ inconnu refusé');
select tap.ok(
    (select (public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3',
        (select id from public.evaluation_criteria where criterion_key = 'cle_a'),
        '{"is_active":false,"max_points":12}') -> 'criterion' ->> 'is_active')::boolean = false),
    'C11n désactivation d''un critère (offre en brouillon)');
select tap.ok(
    (select (public.list_evaluation_criteria('d3000000-0000-0000-0000-0000000000c3') ->> 'locked')::boolean = false
        and jsonb_array_length(public.list_evaluation_criteria('d3000000-0000-0000-0000-0000000000c3') -> 'criteria') = 1),
    'C11o les gestionnaires voient aussi les critères désactivés');
select tap.ok(
    (select (public.delete_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3',
        (select id from public.evaluation_criteria where criterion_key = 'cle_a')) ->> 'ok')::boolean),
    'C11p suppression d''un critère en brouillon');
reset role;

select tap.login('a3000000-0000-0000-0000-0000000000c3');
select tap.ok(
    (select tap.code(public.save_evaluation_criterion('d3000000-0000-0000-0000-0000000000c3', null,
        '{"criterion_key":"cle_z","title":"Z","max_points":3}')) = 'forbidden'),
    'C11q évaluateur : gestion de la grille refusée');
select tap.ok(
    (select public.list_evaluation_criteria('d3000000-0000-0000-0000-0000000000c3') ->> '_access' = 'denied'),
    'C11r évaluateur sans affectation : grille d''une autre offre invisible');
select tap.ok(
    (select public.list_evaluation_criteria('d1000000-0000-0000-0000-0000000000c1') ->> '_access' = 'denied'),
    'C11s fenêtre fermée pour tous ses dossiers : la grille de l''offre n''est plus listée à l''évaluateur');
reset role;

-- ============================================================
-- C12 : idempotence
-- ============================================================
select tap.login('a8000000-0000-0000-0000-0000000000c8');
-- app_own : a8 n'est pas affecté -> on utilise app1 (fermée). Test sur app_o2 impossible
-- (non affecté) : l'idempotence est testée avec un administrateur sur app_o2.
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok(
    (select (tap.save(app_o2, jsonb_build_array(jsonb_build_object('criterion_id', c_actif, 'score', 4)),
        null, false, null, '11111111-1111-4111-8111-111111111111') ->> 'ok')::boolean from fx),
    'C12a première demande traitée');
select tap.ok(
    (select (tap.save(app_o2, jsonb_build_array(jsonb_build_object('criterion_id', c_actif, 'score', 4)),
        null, false, null, '11111111-1111-4111-8111-111111111111') ->> 'replayed')::boolean from fx),
    'C12b même demande rejouée : résultat identique, marquée replayed');
select tap.ok(
    (select tap.code(tap.save(app_o2, jsonb_build_array(jsonb_build_object('criterion_id', c_actif, 'score', 6)),
        null, false, null, '11111111-1111-4111-8111-111111111111')) = 'request_id_conflict' from fx),
    'C12c même identifiant, contenu différent : request_id_conflict');
select tap.ok(
    (select (select count(*) from public.evaluation_scores es join public.evaluations e on e.id = es.evaluation_id
             where e.application_id = fx.app_o2) = 1 from fx),
    'C12d aucun doublon de note après le rejeu');
select tap.ok(
    (select (tap.save(app_o2, '[]'::jsonb, null, true, null, '22222222-2222-4222-8222-222222222222') ->> 'status') = 'submitted' from fx),
    'C12e soumission avec identifiant de demande');
select tap.ok(
    (select (tap.save(app_o2, '[]'::jsonb, null, true, null, '22222222-2222-4222-8222-222222222222') ->> 'replayed')::boolean from fx),
    'C12f double clic sur « soumettre » : même réponse, pas d''erreur');
select tap.ok(
    (select tap.code(tap.save(app_o2, '[]'::jsonb, null, true)) = 'evaluation_submitted' from fx),
    'C12g soumission répétée SANS identifiant : refus explicite');
select tap.ok(
    (select jsonb_array_length(public.list_evaluation_revisions(app_o2) -> 'revisions') = 1 from fx),
    'C12h une seule révision créée malgré les répétitions');
select tap.ok(
    (select (public.reopen_evaluation(app_o2, null, '33333333-3333-4333-8333-333333333333') ->> 'revision_no')::int = 2
        and (public.reopen_evaluation(app_o2, null, '33333333-3333-4333-8333-333333333333') ->> 'replayed')::boolean from fx),
    'C12i réouverture rejouée : une seule révision ajoutée');
reset role;

-- ============================================================
-- C13 : observations internes
-- ============================================================
select tap.login('a3000000-0000-0000-0000-0000000000c3');
select tap.ok(
    (select (public.add_application_observation(app1, 'OBSERVATION-CONFIDENTIELLE-QWE',
        '44444444-4444-4444-8444-444444444444') ->> 'ok')::boolean from fx),
    'C13a évaluateur affecté : observation enregistrée');
select tap.ok(
    (select (public.add_application_observation(app1, 'OBSERVATION-CONFIDENTIELLE-QWE',
        '44444444-4444-4444-8444-444444444444') ->> 'replayed')::boolean from fx),
    'C13b observation rejouée sans doublon');
select tap.ok(
    (select (public.list_application_observations(app1) ->> 'total')::int = 1 from fx),
    'C13c lecture par l''évaluateur affecté');
select tap.refused(
    $$select public.add_application_observation((select app1 from fx), repeat('x', 4001))$$,
    'C13d observation de plus de 4000 caractères refusée');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000c4');
select tap.ok(
    (select (public.list_application_observations(app1) ->> 'total')::int = 1 from fx),
    'C13e observateur : peut lire les observations');
select tap.ok(
    (select tap.code(public.add_application_observation(app1, 'tentative observateur')) = 'forbidden' from fx),
    'C13f observateur : ne peut pas en ajouter');
reset role;

select tap.login('a5000000-0000-0000-0000-0000000000c5');
select tap.ok(
    (select public.list_application_observations(app1) ->> '_access' = 'denied' from fx)
    and (select tap.code(public.add_application_observation(app1, 'intrus')) = 'not_found' from fx),
    'C13g évaluateur non affecté : 404 uniforme');
reset role;

select tap.login('b1000000-0000-0000-0000-0000000000c1');
select tap.ok(
    (select public.list_application_observations(app1) ->> '_access' = 'denied' from fx)
    and (select tap.code(public.add_application_observation(app1, 'candidat')) = 'not_found' from fx),
    'C13h candidat : observations introuvables, écriture refusée');
reset role;

select tap.ok(
    (select count(*) = 0 from public.notification_jobs
     where payload::text like '%OBSERVATION-CONFIDENTIELLE%'
        or payload::text like '%SECRET-APPRECIATION%'),
    'C13i ni observation ni appréciation dans les notifications');

-- ============================================================
-- C14 : audit (succès, refus, aucun texte sensible)
-- ============================================================
select tap.ok(
    (select count(*) >= 3 from public.audit_logs where action = 'evaluation.submitted' and outcome = 'success'),
    'C14a soumissions journalisées (déclencheur existant)');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.draft_saved' and outcome = 'success'),
    'C14b brouillons journalisés');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.reopened' and outcome = 'success'),
    'C14c réouvertures journalisées');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.revision_submitted' and outcome = 'success'),
    'C14d révisions resoumises journalisées');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.comparison_viewed' and outcome = 'success')
    and (select count(*) >= 1 from public.audit_logs where action = 'evaluation.offer_results_viewed' and outcome = 'success'),
    'C14e consultations comparatives journalisées');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.save_refused' and outcome = 'denied'
        and metadata ->> 'code' = 'window_closed')
    and (select count(*) >= 1 from public.audit_logs where action = 'evaluation.save_refused' and outcome = 'denied'
        and metadata ->> 'code' = 'own_application')
    and (select count(*) >= 1 from public.audit_logs where action = 'evaluation.save_refused' and outcome = 'denied'
        and metadata ->> 'code' = 'score_out_of_range'),
    'C14f refus journalisés avec outcome = denied et code (fenêtre, auto-évaluation, borne)');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.comparison_refused' and outcome = 'denied'),
    'C14g refus de comparaison journalisés');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action = 'evaluation.criterion_refused' and outcome = 'denied'
        and metadata ->> 'code' = 'criteria_locked'),
    'C14h refus de modification de grille journalisés');
select tap.ok(
    (select count(*) >= 1 from public.audit_logs where action like 'offer.evaluation_criteria.%'),
    'C14i modifications de grille journalisées (mécanisme d''audit existant)');
select tap.ok(
    (select count(*) = 0 from public.audit_logs
     where (metadata::text || context::text) like '%SECRET-APPRECIATION%'
        or (metadata::text || context::text) like '%OBSERVATION-CONFIDENTIELLE%'
        or (metadata::text || context::text) like '%bon niveau%'
        or (metadata::text || context::text) like '%avis a8%'),
    'C14j le journal ne contient jamais le texte des appréciations ni des observations');
select tap.ok(
    (select count(*) = 0 from public.audit_logs where action like 'evaluation.%' and actor_id is null),
    'C14k chaque événement du module C identifie son acteur');

-- ============================================================
-- C15 : le module C n'a aucun effet sur les statuts
-- ============================================================
select tap.ok(
    (select count(*) = 0
     from public.applications a join ref_statuses r on r.id = a.id
     where a.status <> r.status
       and a.id not in (select app1 from fx union select app3 from fx union select app4 from fx
                        union select app5 from fx union select app6 from fx union select app_own from fx
                        union select app_o2 from fx)),
    'C15a les dossiers non touchés par le test de fenêtre gardent leur statut');
select tap.ok(
    (select a.status = 'shortlisted' from public.applications a where a.id = (select app1 from fx))
    and (select a.status = 'under_review' from public.applications a where a.id = (select app_o2 from fx)),
    'C15b ni la saisie, ni la soumission, ni la comparaison ne changent un statut');
select tap.ok(
    (select count(*) = 11 from public.application_status_transitions),
    'C15c la matrice des transitions est inchangée (11 lignes, aucune condition d''évaluation)');
select tap.ok(
    (select pg_get_functiondef('public.change_application_status(uuid,text,text,text,text,uuid,jsonb)'::regprocedure)
            not like '%evaluation%'),
    'C15d change_application_status ne dépend d''aucune évaluation');
select tap.ok(
    (select count(*) = 0 from public.application_decisions where application_id = (select app_o2 from fx))
    and (select count(*) = 0 from public.application_status_history
         where application_id = (select app_o2 from fx)
           and new_status not in ('submitted', 'under_review')),
    'C15e app_o2, évaluée puis rouverte : aucune décision ni changement de statut créé par le module C');
-- ============================================================
-- C16 : vue historique evaluation_results toujours lisible
-- ============================================================
select tap.login('a2000000-0000-0000-0000-0000000000c2');
select tap.ok((select count(*) >= 1 from public.evaluation_results),
    'C16a la vue evaluation_results existante reste fonctionnelle');
reset role;

-- ============================================================
-- C17 : permissions du module
-- ============================================================
select tap.ok(
    (select array_agg(role_code order by role_code) = array['recruitment_admin','super_admin']
     from public.role_permissions where permission_code = 'evaluations.compare'),
    'C17a evaluations.compare : administrateurs seulement (D12 provisoire)');

-- ============================================================
-- C18 : atomicité (panne SIMULÉE par un déclencheur qui échoue)
--       Ce n'est PAS une coupure réelle de la base.
-- ============================================================
create function tap.fail_on_marker() returns trigger language plpgsql as $$
begin
    if new.score = 3.33 then
        raise exception 'panne simulée';
    end if;
    return new;
end;
$$;
create trigger zz_tap_fail before insert or update on public.evaluation_scores
for each row execute function tap.fail_on_marker();

select tap.login('a1000000-0000-0000-0000-0000000000c1');
select tap.refused(
    $$select public.save_evaluation((select app_own from fx), jsonb_build_array(
        jsonb_build_object('criterion_id', (select c1 from fx), 'score', 2),
        jsonb_build_object('criterion_id', (select c2 from fx), 'score', 3.33)))$$,
    'C18b une panne au milieu de la demande est propagée');
reset role;
drop trigger zz_tap_fail on public.evaluation_scores;
select tap.ok(
    (select count(*) = 0
     from public.evaluation_scores es join public.evaluations e on e.id = es.evaluation_id
     where e.application_id = (select app_own from fx)
       and e.evaluator_id = 'a1000000-0000-0000-0000-0000000000c1'
       and es.score = 2),
    'C18c atomicité (panne simulée) : la note déjà écrite dans la même demande est annulée');

-- ============================================================
-- C19 : données existantes préservées
-- ============================================================
select tap.ok(
    (select bool_and(exists (select 1 from public.evaluation_revisions r where r.evaluation_id = e.id))
     from public.evaluations e where e.status = 'submitted'),
    'C19b chaque évaluation soumise possède au moins une révision conservée');

rollback;

\echo 'TOUS LES TESTS DU MODULE C SONT PASSÉS'
