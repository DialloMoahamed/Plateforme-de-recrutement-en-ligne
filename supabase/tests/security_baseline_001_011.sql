-- ============================================================
-- Tests de sécurité et de règles métier des migrations 001 à 013
--
-- Couvre : REC-05, REC-06, REC-07, REC-09, REC-13 (parties base de données).
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/security_baseline_001_011.sql
--
-- Le script s'arrête à la première assertion en échec.
-- Les comptes et données de test existants ne sont pas modifiés.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- Outils d'assertion (supprimés à l'annulation finale)
-- ------------------------------------------------------------

create schema tap;
grant usage on schema tap to public;

create function tap.login(p_user uuid)
returns void
language sql
as $$
    select set_config(
        'request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text,
        true
    ), set_config('role', 'authenticated', true);
    select null::void;
$$;

create function tap.ok(p_condition boolean, p_name text)
returns void
language plpgsql
as $$
begin
    if p_condition is not true then
        raise exception 'ECHEC : %', p_name;
    end if;
    raise notice 'OK    : %', p_name;
end;
$$;

-- Réussit si l'instruction échoue.
create function tap.refused(p_sql text, p_name text)
returns void
language plpgsql
as $$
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

-- Réussit si l'instruction échoue OU n'affecte aucune ligne (RLS).
create function tap.blocked(p_sql text, p_name text)
returns void
language plpgsql
as $$
declare
    v_rows bigint;
begin
    begin
        execute p_sql;
        get diagnostics v_rows = row_count;
    exception when others then
        raise notice 'OK    : % (refusé : %)', p_name, left(sqlerrm, 70);
        return;
    end;
    if v_rows > 0 then
        raise exception 'ECHEC : % — % ligne(s) affectée(s)', p_name, v_rows;
    end if;
    raise notice 'OK    : % (0 ligne affectée)', p_name;
end;
$$;

-- Compare un nombre de lignes. Une erreur d'accès compte comme 0.
create function tap.rows_are(p_sql text, p_expected bigint, p_name text)
returns void
language plpgsql
as $$
declare
    v_count bigint;
begin
    begin
        execute 'select count(*) from (' || p_sql || ') as t' into v_count;
    exception when insufficient_privilege then
        v_count := 0;
    end;
    if v_count is distinct from p_expected then
        raise exception 'ECHEC : % — % ligne(s), attendu %', p_name, v_count, p_expected;
    end if;
    raise notice 'OK    : %', p_name;
end;
$$;


-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   a1 super administrateur       a2 administrateur recrutement
--   a3 évaluateur 1 (affecté)     a4 évaluateur 2 (non affecté)
--   a5 observateur (affecté)
--   b1 candidat 1                 b2 candidat 2
--   b3 candidat dont le téléphone n'est pas vérifié

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('a1000000-0000-0000-0000-000000000001', 'sa@test.invalid',  '+22780000001', now(), now(), '{}'),
    ('a2000000-0000-0000-0000-000000000002', 'ra@test.invalid',  '+22780000002', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-000000000003', 'ev1@test.invalid', '+22780000003', now(), now(), '{}'),
    ('a4000000-0000-0000-0000-000000000004', 'ev2@test.invalid', '+22780000004', now(), now(), '{}'),
    ('a5000000-0000-0000-0000-000000000005', 'ob@test.invalid',  '+22780000005', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-000000000001', 'c1@test.invalid',  '+22780000011', now(), now(),
        '{"first_name":"Awa","last_name":"Test"}'),
    ('b2000000-0000-0000-0000-000000000002', 'c2@test.invalid',  '+22780000012', now(), now(), '{}'),
    ('b3000000-0000-0000-0000-000000000003', 'c3@test.invalid',  '+22780000013', now(), null, '{}');

insert into public.user_roles (user_id, role_code)
values
    ('a1000000-0000-0000-0000-000000000001', 'super_admin'),
    ('a2000000-0000-0000-0000-000000000002', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-000000000003', 'evaluator'),
    ('a4000000-0000-0000-0000-000000000004', 'evaluator'),
    ('a5000000-0000-0000-0000-000000000005', 'observer');

-- Offres : O1 et O2 se chevauchent ; O3 sera clôturée après création du
-- brouillon ; O4 n'est pas encore ouverte.
insert into public.recruitment_offers
    (id, reference, title, description, opens_at, closes_at)
values
    ('c1000000-0000-0000-0000-000000000001', 'SEC-001', 'Offre O1', 'Description',
        now() - interval '1 day', now() + interval '10 days'),
    ('c2000000-0000-0000-0000-000000000002', 'SEC-002', 'Offre O2', 'Description',
        now() - interval '2 days', now() + interval '3 days'),
    ('c3000000-0000-0000-0000-000000000003', 'SEC-003', 'Offre O3', 'Description',
        now() - interval '1 day', now() + interval '1 day'),
    ('c4000000-0000-0000-0000-000000000004', 'SEC-004', 'Offre O4', 'Description',
        now() + interval '1 day', now() + interval '5 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
select id, 'diplome', 'Diplôme', 10
from public.recruitment_offers
where reference like 'SEC-%';

-- Publication forcée : la publication réelle exige un avis PDF présent dans
-- Storage, ce qui n'est pas l'objet de ces tests.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference like 'SEC-%';
alter table public.recruitment_offers enable trigger user;


-- ============================================================
-- S01 : création de candidature (brouillon)
-- ============================================================

select tap.login('b3000000-0000-0000-0000-000000000003');
select tap.refused(
    $$insert into public.applications (offer_id)
      values ('c1000000-0000-0000-0000-000000000001')$$,
    'S01a candidat au téléphone non vérifié : brouillon refusé');
reset role;

select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.refused(
    $$insert into public.applications (offer_id)
      values ('c4000000-0000-0000-0000-000000000004')$$,
    'S01b offre pas encore ouverte : brouillon refusé');
-- Brouillons sur O1 et O2 : un brouillon ne bloque rien.
insert into public.applications (offer_id)
values ('c1000000-0000-0000-0000-000000000001'),
       ('c2000000-0000-0000-0000-000000000002');
select tap.refused(
    $$insert into public.applications (offer_id)
      values ('c1000000-0000-0000-0000-000000000001')$$,
    'S01c deux candidatures du même candidat sur la même offre refusées');
reset role;

select tap.login('b2000000-0000-0000-0000-000000000002');
insert into public.applications (offer_id)
values ('c1000000-0000-0000-0000-000000000001'),
       ('c3000000-0000-0000-0000-000000000003');
reset role;

select a.id as c1_o1 from public.applications a
 where a.candidate_id = 'b1000000-0000-0000-0000-000000000001'
   and a.offer_id = 'c1000000-0000-0000-0000-000000000001' \gset
select a.id as c1_o2 from public.applications a
 where a.candidate_id = 'b1000000-0000-0000-0000-000000000001'
   and a.offer_id = 'c2000000-0000-0000-0000-000000000002' \gset
select a.id as c2_o1 from public.applications a
 where a.candidate_id = 'b2000000-0000-0000-0000-000000000002'
   and a.offer_id = 'c1000000-0000-0000-0000-000000000001' \gset
select a.id as c2_o3 from public.applications a
 where a.candidate_id = 'b2000000-0000-0000-0000-000000000002'
   and a.offer_id = 'c3000000-0000-0000-0000-000000000003' \gset


-- ============================================================
-- S02 : isolation des brouillons entre candidats
-- ============================================================

select tap.login('b2000000-0000-0000-0000-000000000002');
select tap.rows_are(
    format('select 1 from public.applications where id = %L', :'c1_o1'), 0,
    'S02a un candidat ne voit pas la candidature d''un autre');
select tap.blocked(
    format('delete from public.applications where id = %L', :'c1_o1'),
    'S02b un candidat ne supprime pas la candidature d''un autre');
reset role;


-- ============================================================
-- S03 : soumission, hors période (REC-07), chevauchement (REC-06)
-- ============================================================

-- REC-07 : l'offre O3 est clôturée après la création du brouillon.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set closes_at = now() - interval '1 hour'
where id = 'c3000000-0000-0000-0000-000000000003';
alter table public.recruitment_offers enable trigger user;

select tap.login('b2000000-0000-0000-0000-000000000002');
select tap.refused(
    format('select public.submit_application(%L)', :'c2_o3'),
    'S03a REC-07 soumission après clôture refusée');
reset role;

-- Soumission valide.
select tap.login('b1000000-0000-0000-0000-000000000001');
select public.submit_application(:'c1_o1'::uuid);
reset role;

select tap.ok(
    (select status = 'submitted'
        and submitted_at is not null
        and candidate_snapshot ->> 'first_name' = 'Awa'
        and recruitment_period is not null
        and jsonb_array_length(evaluation_criteria_snapshot) = 1
     from public.applications where id = :'c1_o1'),
    'S03b soumission valide : statut, date, snapshots figés');

-- REC-06 : O2 chevauche O1, le brouillon n'a pas bloqué, la soumission si.
select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.refused(
    format('select public.submit_application(%L)', :'c1_o2'),
    'S03c REC-06 candidature sur période chevauchante refusée');
-- Une candidature déjà soumise ne se soumet pas deux fois.
select tap.refused(
    format('select public.submit_application(%L)', :'c1_o1'),
    'S03d double soumission refusée');
reset role;

select tap.ok(
    (select status = 'draft' from public.applications where id = :'c1_o2'),
    'S03e la candidature refusée reste un brouillon');

select tap.login('b2000000-0000-0000-0000-000000000002');
select public.submit_application(:'c2_o1'::uuid);
reset role;

-- Contrainte d'exclusion : périodes disjointes acceptées, brouillon ignoré.
insert into public.applications
    (id, offer_id, candidate_id, status, recruitment_period, submitted_at,
     candidate_snapshot, offer_snapshot, required_documents_snapshot,
     form_fields_snapshot, evaluation_criteria_snapshot)
select gen_random_uuid(), 'c4000000-0000-0000-0000-000000000004',
       'b1000000-0000-0000-0000-000000000001', 'submitted',
       tstzrange(now() + interval '60 days', now() + interval '70 days', '[)'),
       now(), '{}', '{}', '[]', '[]', '[{"k":1}]';
select tap.ok(true, 'S03f période disjointe : acceptée');

-- Écart D02 documenté : avec [), la clôture de l'une égale à l'ouverture de
-- l'autre n'est PAS un chevauchement. Ce test décrit le comportement actuel ;
-- il devra changer si le client choisit des bornes inclusives.
select tap.ok(
    (select not exists (
        select 1
        where tstzrange('2030-01-01', '2030-01-10', '[)')
              && tstzrange('2030-01-10', '2030-01-20', '[)')))
    and (select tstzrange('2030-01-01', '2030-01-10', '[]')
              && tstzrange('2030-01-10', '2030-01-20', '[]')),
    'S03g D02 : [) ne bloque pas la jointure de bornes, [] la bloquerait');


-- ============================================================
-- S04 : immutabilité après soumission (REC-05)
-- ============================================================

select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.blocked(
    format($$update public.applications set status = 'under_review' where id = %L$$, :'c1_o1'),
    'S04a REC-05 le candidat ne change pas le statut');
select tap.refused(
    format($$update public.applications set offer_snapshot = '{}' where id = %L$$, :'c1_o1'),
    'S04b REC-05 le candidat ne modifie pas les snapshots');
select tap.blocked(
    format($$update public.applications set status_message = 'x' where id = %L$$, :'c1_o1'),
    'S04c le candidat ne modifie pas le message de statut');
select tap.blocked(
    format('delete from public.applications where id = %L', :'c1_o1'),
    'S04d REC-05 le candidat ne retire pas sa candidature');
-- Le profil peut changer, pas les snapshots.
update public.profiles set first_name = 'Autre' where id = auth.uid();
reset role;
select tap.ok(
    (select candidate_snapshot ->> 'first_name' = 'Awa'
     from public.applications where id = :'c1_o1'),
    'S04e modifier le profil ne modifie pas le snapshot');

-- Même un administrateur ne modifie pas le contenu soumis.
select tap.login('a2000000-0000-0000-0000-000000000002');
select tap.refused(
    format($$update public.applications set candidate_snapshot = '{}' where id = %L$$, :'c1_o1'),
    'S04f un administrateur ne modifie pas les snapshots');
reset role;


-- ============================================================
-- S05 : candidat : aucun accès aux zones internes, pas d'élévation
-- ============================================================

select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.rows_are('select 1 from public.audit_logs', 0, 'S05a candidat : journal d''audit invisible');
select tap.rows_are('select 1 from public.internal_comments', 0, 'S05b candidat : observations invisibles');
select tap.rows_are('select 1 from public.evaluations', 0, 'S05c candidat : évaluations invisibles');
select tap.rows_are('select 1 from public.evaluation_scores', 0, 'S05d candidat : notes invisibles');
select tap.rows_are('select 1 from public.evaluation_results', 0, 'S05e candidat : résultats invisibles');
select tap.rows_are('select 1 from public.application_decisions', 0, 'S05f candidat : décisions internes invisibles');
select tap.rows_are('select 1 from public.application_status_history', 0, 'S05g candidat : historique interne invisible');
select tap.rows_are('select 1 from public.application_assignments', 0, 'S05h candidat : affectations invisibles');
select tap.rows_are('select 1 from public.notification_jobs', 0, 'S05i candidat : file de notifications inaccessible');
select tap.rows_are('select 1 from public.staff_account_status where user_id <> auth.uid()', 0,
    'S05j candidat : états des comptes du personnel invisibles');
select tap.rows_are(
    $$select 1 from public.profiles where id <> auth.uid()$$, 0,
    'S05k candidat : profils des autres invisibles');
select tap.refused(
    $$insert into public.user_roles (user_id, role_code)
      values (auth.uid(), 'super_admin')$$,
    'S05l candidat : auto-attribution d''un rôle refusée');
select tap.refused(
    $$select public.admin_assign_user_role(auth.uid(), 'super_admin')$$,
    'S05m candidat : admin_assign_user_role refusé');
select tap.refused(
    $$update public.profiles set email_verified_at = null, phone_verified_at = now()
      where id = auth.uid()$$,
    'S05n candidat : modification des dates de vérification refusée');
select tap.refused(
    $$update public.roles set name = 'x'$$,
    'S05o candidat : modification des rôles refusée');
select tap.refused(
    $$insert into public.audit_logs (actor_type, action, entity_type)
      values ('system', 'faux', 'faux')$$,
    'S05p candidat : écriture dans le journal d''audit refusée');
reset role;


-- ============================================================
-- S06 : évaluateur, observateur, administrateur (REC-09, REC-13)
-- ============================================================

-- L'administrateur passe le dossier en examen, puis affecte les agents.
select tap.login('a2000000-0000-0000-0000-000000000002');
-- (module D : le changement de statut passe par change_application_status)
select tap.ok(
    (public.change_application_status(:'c1_o1'::uuid, 'under_review') ->> 'ok')::boolean,
    'S06-pre mise en examen par l''administrateur (module D)');
select public.admin_assign_application(:'c1_o1'::uuid, 'a3000000-0000-0000-0000-000000000003', 'evaluator');
select public.admin_assign_application(:'c1_o1'::uuid, 'a5000000-0000-0000-0000-000000000005', 'observer');
reset role;

select tap.ok(
    (select status = 'under_review' from public.applications where id = :'c1_o1'),
    'S06a l''administrateur fait passer le dossier en examen');

-- Évaluateur 2, non affecté : aucun dossier, aucune évaluation.
select tap.login('a4000000-0000-0000-0000-000000000004');
select tap.rows_are('select 1 from public.applications', 0, 'S06b évaluateur non affecté : aucun dossier');
select tap.refused(
    format($$insert into public.evaluations (application_id) values (%L)$$, :'c1_o1'),
    'S06c évaluateur non affecté : évaluation refusée');
select tap.refused(
    format($$insert into public.internal_comments (application_id, content) values (%L, 'x')$$, :'c1_o1'),
    'S06d évaluateur non affecté : observation refusée');
reset role;

-- Observateur : lecture seule.
select tap.login('a5000000-0000-0000-0000-000000000005');
select tap.rows_are('select 1 from public.applications', 1, 'S06e observateur : voit son dossier attribué');
select tap.refused(
    format($$insert into public.evaluations (application_id) values (%L)$$, :'c1_o1'),
    'S06f observateur : évaluation refusée');
select tap.refused(
    format($$insert into public.internal_comments (application_id, content) values (%L, 'x')$$, :'c1_o1'),
    'S06g observateur : observation refusée');
select tap.blocked(
    format($$update public.applications set status = 'accepted' where id = %L$$, :'c1_o1'),
    'S06h observateur : décision refusée');
select tap.rows_are('select 1 from public.audit_logs', 0, 'S06i observateur : journal global invisible');
reset role;

-- Évaluateur 1, affecté : évalue, commente, ne décide pas.
select tap.login('a3000000-0000-0000-0000-000000000003');
select tap.rows_are('select 1 from public.applications', 1, 'S06j évaluateur affecté : voit son dossier');
insert into public.evaluations (application_id) values (:'c1_o1');
select e.id as eval_id from public.evaluations e where e.evaluator_id = auth.uid() \gset
select tap.refused(
    format($$select public.submit_evaluation(%L)$$, :'eval_id'),
    'S06k évaluation incomplète (note manquante) : soumission refusée');
insert into public.evaluation_scores (evaluation_id, criterion_id, score, comment)
select :'eval_id', (c ->> 'id')::uuid, 7, 'Commentaire interne'
from public.applications a, jsonb_array_elements(a.evaluation_criteria_snapshot) c
where a.id = :'c1_o1';
select tap.refused(
    format($$update public.evaluation_scores set score = 11 where evaluation_id = %L$$, :'eval_id'),
    'S06l note supérieure au maximum refusée');
insert into public.internal_comments (application_id, content)
values (:'c1_o1', 'Observation interne confidentielle');
select tap.blocked(
    format($$update public.applications set status = 'accepted' where id = %L$$, :'c1_o1'),
    'S06m évaluateur : décision finale refusée');
select public.submit_evaluation(:'eval_id'::uuid);
select tap.blocked(
    format($$update public.evaluation_scores set score = 9 where evaluation_id = %L$$, :'eval_id'),
    'S06n évaluation soumise : note immuable');
select tap.refused(
    format($$update public.evaluations set status = 'draft' where id = %L$$, :'eval_id'),
    'S06o évaluation soumise : retour en brouillon refusé');
reset role;

select tap.ok(
    (select evaluator_id = 'a3000000-0000-0000-0000-000000000003'
        and status = 'submitted' and submitted_at is not null
     from public.evaluations where id = :'eval_id'),
    'S06p identité de l''évaluateur et date enregistrées');

-- Les autres agents ne lisent pas l'évaluation de l'évaluateur 1.
select tap.login('a4000000-0000-0000-0000-000000000004');
select tap.rows_are('select 1 from public.evaluations', 0, 'S06q évaluateur 2 : évaluation d''autrui invisible');
reset role;

-- REC-09 : le candidat ne voit rien de tout cela.
select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.rows_are('select 1 from public.evaluations', 0, 'S06r REC-09 candidat : évaluations invisibles');
select tap.rows_are('select 1 from public.evaluation_scores', 0, 'S06s REC-09 candidat : notes invisibles');
select tap.rows_are('select 1 from public.internal_comments', 0, 'S06t REC-09 candidat : observations invisibles');
reset role;

-- Observation : auteur et date.
select tap.ok(
    (select created_by = 'a3000000-0000-0000-0000-000000000003' and created_at is not null
     from public.internal_comments where application_id = :'c1_o1'),
    'S06u observation attribuée à son auteur');

-- Le candidat 2 (autre dossier) reste isolé de tout cela.
select tap.login('b2000000-0000-0000-0000-000000000002');
select tap.rows_are('select 1 from public.applications where id = ' || quote_literal(:'c1_o1'), 0,
    'S06v un autre candidat ne voit pas ce dossier');
reset role;


-- ============================================================
-- S07 : décisions et transitions
-- ============================================================

select tap.login('a2000000-0000-0000-0000-000000000002');
-- Transition interdite : under_review ne revient pas à submitted.
select tap.ok(
    public.change_application_status(:'c1_o1'::uuid, 'submitted') ->> 'code' = 'transition_not_allowed',
    'S07a transition interdite (retour à submitted) refusée');
-- Transition interdite depuis submitted vers accepted (dossier du candidat 2).
select tap.ok(
    public.change_application_status(:'c2_o1'::uuid, 'accepted') ->> 'code' = 'transition_not_allowed',
    'S07b submitted vers accepted refusé');
-- Le chemin direct est fermé : plus aucune modification de statut en SQL.
select tap.refused(
    format($$update public.applications set status = 'accepted' where id = %L$$, :'c1_o1'),
    'S07b2 modification directe du statut refusée (module D)');
-- Parcours complet : examen -> admissible -> présélectionné -> accepté.
select public.change_application_status(:'c1_o1'::uuid, 'admissible', 'Conditions de recevabilité vérifiées.');
select public.change_application_status(:'c1_o1'::uuid, 'shortlisted', 'Retenu pour la suite de la sélection.');
select tap.ok(
    (public.change_application_status(:'c1_o1'::uuid, 'accepted',
        'Décision finale après sélection.', 'Votre candidature est retenue.') ->> 'ok')::boolean,
    'S07b3 décision finale enregistrée');
reset role;

select tap.ok(
    (select count(*) = 1 and bool_and(decided_by = 'a2000000-0000-0000-0000-000000000002')
     from public.application_decisions
     where application_id = :'c1_o1' and decision = 'accepted'),
    'S07c décision enregistrée avec son auteur');
select tap.ok(
    (select count(*) = 5 from public.application_status_history
     where application_id = :'c1_o1'),
    'S07d historique des statuts : soumission, examen, admissible, présélection, décision (5 lignes)');
select tap.ok(
    exists (select 1 from public.audit_logs
            where action like 'application.%status%' and entity_id = :'c1_o1'),
    'S07e changement de statut journalisé');

-- Décision finale : état terminal.
select tap.login('a2000000-0000-0000-0000-000000000002');
select tap.ok(
    public.change_application_status(:'c1_o1'::uuid, 'rejected', 'Tentative après décision finale.') ->> 'code' = 'transition_not_allowed',
    'S07f décision finale : pas de retour en arrière');
reset role;

-- Le candidat voit son statut et le message public, pas le reste.
select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.ok(
    (select status = 'accepted' and status_message = 'Votre candidature est retenue.'
     from public.applications where id = :'c1_o1'),
    'S07g le candidat voit son statut et le message public');
select tap.rows_are('select 1 from public.application_decisions', 0, 'S07h candidat : table des décisions invisible');
reset role;


-- ============================================================
-- S08 : journal d'audit réservé aux profils autorisés
-- ============================================================

select tap.login('a2000000-0000-0000-0000-000000000002');
select tap.ok((select count(*) > 0 from public.audit_logs), 'S08a administrateur recrutement : journal lisible');
select tap.refused(
    $$update public.audit_logs set action = 'falsifie'$$,
    'S08b administrateur : modification du journal refusée');
select tap.refused(
    $$delete from public.audit_logs$$,
    'S08c administrateur : suppression du journal refusée');
reset role;

select tap.login('a1000000-0000-0000-0000-000000000001');
select tap.refused(
    $$delete from public.audit_logs$$,
    'S08d super administrateur : suppression du journal refusée');
reset role;


-- ============================================================
-- S09 : rôles
-- ============================================================

select tap.login('a2000000-0000-0000-0000-000000000002');
select tap.refused(
    $$select public.admin_assign_user_role('b1000000-0000-0000-0000-000000000001', 'recruitment_admin')$$,
    'S09a administrateur recrutement : ne gère pas les rôles');
reset role;

-- Sur une base déjà peuplée, d'autres super administrateurs peuvent exister :
-- ils sont retirés dans la transaction de test (annulée à la fin) pour que
-- le compte de test soit bien le dernier.
delete from public.user_roles
where role_code = 'super_admin'
  and user_id <> 'a1000000-0000-0000-0000-000000000001';

select tap.login('a1000000-0000-0000-0000-000000000001');
select tap.refused(
    $$select public.admin_revoke_user_role('a1000000-0000-0000-0000-000000000001', 'super_admin')$$,
    'S09b dernier super administrateur : retrait refusé');
reset role;

-- Aucune inscription ne donne de rôle administratif.
select tap.ok(
    (select count(*) = 0 from public.user_roles
     where user_id in ('b1000000-0000-0000-0000-000000000001',
                       'b2000000-0000-0000-0000-000000000002',
                       'b3000000-0000-0000-0000-000000000003')
       and role_code <> 'candidate'),
    'S09c l''inscription ne donne que le rôle candidat');

select tap.ok(
    (select count(*) = 3 from public.user_roles
     where user_id in ('b1000000-0000-0000-0000-000000000001',
                       'b2000000-0000-0000-0000-000000000002',
                       'b3000000-0000-0000-0000-000000000003')
       and role_code = 'candidate'),
    'S09d chaque inscription reçoit le rôle candidat');


-- ============================================================
-- S10 : anonyme
-- ============================================================

set local role anon;
select tap.rows_are(
    $$select 1 from public.recruitment_offers
      where status = 'published' and reference like 'SEC-%'$$, 4,
    'S10a anonyme : voit les offres publiées');
select tap.rows_are('select 1 from public.applications', 0, 'S10b anonyme : aucune candidature');
select tap.rows_are('select 1 from public.profiles', 0, 'S10c anonyme : aucun profil');
select tap.rows_are('select 1 from public.audit_logs', 0, 'S10d anonyme : aucun journal');
select tap.refused(
    $$select public.submit_application(gen_random_uuid())$$,
    'S10e anonyme : soumission refusée');
reset role;

rollback;

\echo 'TOUS LES TESTS DE SÉCURITÉ SONT PASSÉS'
