-- ============================================================
-- Tests du module G : consultation, prévisualisation et export (REC-08, §5.5)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_g_consultation_export.sql
--
-- Fixtures : offre CON-001, comptes @test.invalid. Les assertions sont
-- limitées à ces données (la base contient d'autres entrées de journal).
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

-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   a2 administrateur recrutement   a3 évaluateur affecté
--   a4 évaluateur non affecté       a5 observateur non affecté
--   b1 candidat (dossier 1)         b2 candidat (dossier 2)

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('a2000000-0000-0000-0000-0000000000f2', 'con-ra@test.invalid',  '+22770000302', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-0000000000f3', 'con-ev1@test.invalid', '+22770000303', now(), now(), '{}'),
    ('a4000000-0000-0000-0000-0000000000f4', 'con-ev2@test.invalid', '+22770000304', now(), now(), '{}'),
    ('a5000000-0000-0000-0000-0000000000f5', 'con-ob@test.invalid',  '+22770000305', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-0000000000f1', 'con-c1@test.invalid', '+22770000311', now(), now(),
        '{"first_name":"Aissa","last_name":"Un"}'),
    ('b2000000-0000-0000-0000-0000000000f2', 'con-c2@test.invalid', '+22770000312', now(), now(),
        '{"first_name":"Bako","last_name":"Deux"}');

insert into public.user_roles (user_id, role_code)
values
    ('a2000000-0000-0000-0000-0000000000f2', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-0000000000f3', 'evaluator'),
    ('a4000000-0000-0000-0000-0000000000f4', 'evaluator'),
    ('a5000000-0000-0000-0000-0000000000f5', 'observer');

insert into public.recruitment_offers
    (id, reference, title, description, location, opens_at, closes_at)
values
    ('d1000000-0000-0000-0000-0000000000f1', 'CON-001', 'Offre consultation', 'Description', 'Niamey',
        now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
values ('d1000000-0000-0000-0000-0000000000f1', 'diplome', 'Diplôme', 10);

insert into public.offer_required_documents (offer_id, code, name, is_required)
values ('d1000000-0000-0000-0000-0000000000f1', 'cv', 'Curriculum vitae', false);

insert into public.offer_form_fields
    (offer_id, field_key, label, field_type, options, display_order)
values ('d1000000-0000-0000-0000-0000000000f1', 'city', 'Ville', 'text', '[]', 1);

-- Publication forcée : la publication réelle exige un avis PDF dans Storage.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference = 'CON-001';
alter table public.recruitment_offers enable trigger user;

select tap.make_app('b1000000-0000-0000-0000-0000000000f1', 'd1000000-0000-0000-0000-0000000000f1');
select tap.make_app('b2000000-0000-0000-0000-0000000000f2', 'd1000000-0000-0000-0000-0000000000f1');

create temp table fx as
select
    (select id from public.applications where candidate_id = 'b1000000-0000-0000-0000-0000000000f1') as app1,
    (select id from public.applications where candidate_id = 'b2000000-0000-0000-0000-0000000000f2') as app2;
grant select on fx to public;

-- Une pièce par dossier (insertion directe : le dépôt réel passe par Storage).
alter table public.application_documents disable trigger user;
insert into public.application_documents
    (application_id, required_document_id, storage_path, original_filename,
     mime_type, file_size_bytes, uploaded_by)
select a.app, (select id from public.offer_required_documents where code = 'cv'
               and offer_id = 'd1000000-0000-0000-0000-0000000000f1'),
       a.cand || '/' || a.app || '/' || gen_random_uuid() || '.pdf', 'cv.pdf', 'application/pdf', 1000, a.cand
from (
    select app1 as app, 'b1000000-0000-0000-0000-0000000000f1'::uuid as cand from fx
    union all
    select app2, 'b2000000-0000-0000-0000-0000000000f2'::uuid from fx
) a;
alter table public.application_documents enable trigger user;

create temp table fxd as
select
    (select id from public.application_documents where application_id = (select app1 from fx)) as doc1,
    (select id from public.application_documents where application_id = (select app2 from fx)) as doc2;
grant select on fxd to public;


-- Candidat 3 : brouillon non soumis.
insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('b3000000-0000-0000-0000-0000000000f3', 'con-c3@test.invalid', '+22770000313', now(), now(),
        '{"first_name":"Cheikh","last_name":"Trois"}');
select tap.make_app('b3000000-0000-0000-0000-0000000000f3', 'd1000000-0000-0000-0000-0000000000f1', false);
create temp table fx3 as
select (select id from public.applications where candidate_id = 'b3000000-0000-0000-0000-0000000000f3') as app3;
grant select on fx3 to public;

-- Réponse du candidat 1 (insertion directe : le dépôt réel passe par l'API).
alter table public.application_answers disable trigger user;
insert into public.application_answers (application_id, field_key, answer)
values ((select app1 from fx), 'city', '"Niamey"'::jsonb);
alter table public.application_answers enable trigger user;

-- Contrôle de contenu vérifié pour la pièce du dossier 1 (module J).
insert into public.application_document_checks
    (document_id, status, content_sha256, storage_object_id, storage_etag)
values ((select doc1 from fxd), 'verified', repeat('a', 64), gen_random_uuid(), 'etag');

-- Affectation de l'évaluateur a3 au dossier 1.
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select public.admin_assign_application(
    (select app1 from fx), 'a3000000-0000-0000-0000-0000000000f3', 'evaluator');
reset role;


-- ------------------------------------------------------------
-- G01 : permission d'export
-- ------------------------------------------------------------
select tap.ok(
    (select count(*) = 1 from public.permissions where code = 'applications.export'),
    'G01a la permission applications.export existe');
select tap.ok(
    (select array_agg(role_code order by role_code) = array['recruitment_admin', 'super_admin']
     from public.role_permissions where permission_code = 'applications.export'),
    'G01b détenue par super_admin et recruitment_admin uniquement');

-- ------------------------------------------------------------
-- G02 : fiche de consultation
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');
create temp table detail_admin as
select public.get_application_detail((select app1 from fx)) as d;
grant select on detail_admin to public;

select tap.ok(
    (select d -> 'application' ->> 'status' = 'submitted'
        and d -> 'application' ->> 'receipt_reference' is not null
        and d -> 'candidate' ->> 'first_name' = 'Aissa'
     from detail_admin),
    'G02a administrateur : statut, référence de reçu et copie du candidat');
select tap.ok(
    (select jsonb_array_length(d -> 'answers') = 1
        and d -> 'answers' -> 0 ->> 'field_key' = 'city'
        and d -> 'answers' -> 0 -> 'answer' = '"Niamey"'::jsonb
     from detail_admin),
    'G02b réponses du formulaire');
select tap.ok(
    (select jsonb_array_length(d -> 'documents') = 1
        and d -> 'documents' -> 0 ->> 'content_check' = 'verified'
        and (d -> 'documents' -> 0 ->> 'previewable')::boolean
        and d -> 'documents' -> 0 ->> 'original_filename' = 'cv.pdf'
     from detail_admin),
    'G02c pièce : contrôle de contenu et prévisualisation possible');
select tap.ok(
    (select jsonb_array_length(d -> 'status_history') >= 1 from detail_admin),
    'G02d historique des statuts présent');
select tap.ok(
    (select d::text !~* 'storage_path|storage_bucket|candidate-applications'
     from detail_admin),
    'G02e aucun chemin ni bucket de stockage dans la fiche');
select tap.ok(
    (select (select array_agg(k order by k) from jsonb_object_keys(d) as k)
        = array['answers','application','candidate','documents','form_fields','offer','status_history']
     from detail_admin),
    'G02f aucune évaluation, note ni décision dans la fiche');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.viewed'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'
       and entity_id = (select app1 from fx)
       and outcome = 'success'),
    'G02f2 consultation RPC réussie inscrite au journal');

select tap.login('a3000000-0000-0000-0000-0000000000f3');
select tap.ok(
    public.get_application_detail((select app1 from fx)) -> 'application' ->> 'status' = 'submitted',
    'G02g évaluateur affecté : fiche accessible');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000f4');
select tap.ok(
    (public.get_application_detail((select app1 from fx)) ->> '_access') = 'denied',
    'G02h évaluateur non affecté : refusé (refus retourné sans données)');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.viewed'
       and actor_id = 'a4000000-0000-0000-0000-0000000000f4'
       and entity_id = (select app1 from fx)
       and outcome = 'denied'),
    'G02h2 refus du personnel non affecté inscrit au journal');

select tap.login('a5000000-0000-0000-0000-0000000000f5');
select tap.ok(
    (public.get_application_detail((select app1 from fx)) ->> '_access') = 'denied',
    'G02i observateur non affecté : refusé (refus retourné sans données)');
reset role;

select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.ok(
    (public.get_application_detail((select app1 from fx)) ->> '_access') = 'denied',
    'G02j le candidat propriétaire n''utilise pas la fiche du personnel (refus retourné sans données)');
reset role;

select tap.login('b2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    (public.get_application_detail((select app1 from fx)) ->> '_access') = 'denied',
    'G02k un autre candidat : refusé (refus retourné sans données)');
reset role;

set local role anon;
select tap.refused(
    format($$select public.get_application_detail(%L)$$, (select app1 from fx)),
    'G02l anonyme : refusé');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    (public.get_application_detail((select app3 from fx3)) ->> '_access') = 'denied',
    'G02m dossier non soumis (brouillon) : refusé');
select tap.ok(
    (public.get_application_detail('99999999-9999-9999-9999-999999999999') ->> '_access') = 'denied',
    'G02n dossier inexistant : refusé comme un dossier non autorisé');
reset role;

-- ------------------------------------------------------------
-- G03 : prévisualisation d'une pièce
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    public.record_access_event('document_previewed', (select app1 from fx),
        (select doc1 from fxd), '{"ip":"41.203.12.0"}'::jsonb) = 'recorded',
    'G03a administrateur : prévisualisation enregistrée');
select tap.refused(
    format($$select public.record_access_event('document_previewed', %L)$$, (select app1 from fx)),
    'G03b prévisualisation sans pièce refusée');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.document_previewed'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'
       and entity_id = (select doc1 from fxd)
       and outcome = 'success' and context ->> 'ip' = '41.203.12.0'),
    'G03c entrée de journal : acteur, pièce, succès, contexte');

select tap.login('a4000000-0000-0000-0000-0000000000f4');
select tap.ok(
    public.record_access_event('document_previewed', (select app1 from fx),
        (select doc1 from fxd)) = 'denied',
    'G03d évaluateur non affecté : refus inscrit');
reset role;
select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.document_previewed' and outcome = 'denied'
       and actor_id = 'a4000000-0000-0000-0000-0000000000f4'),
    'G03e refus de prévisualisation présent au journal');

select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.ok(
    public.record_access_event('document_previewed', (select app1 from fx),
        (select doc1 from fxd)) = 'skipped',
    'G03f candidat propriétaire : non journalisé');
reset role;

-- ------------------------------------------------------------
-- G04 : autorisation d'export
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    public.authorize_application_export('d1000000-0000-0000-0000-0000000000f1') = 'authorized',
    'G04a administrateur recrutement : export autorisé');
select tap.refused(
    $$select public.authorize_application_export('99999999-9999-9999-9999-999999999999')$$,
    'G04b offre inexistante refusée');
reset role;

select tap.login('a3000000-0000-0000-0000-0000000000f3');
select tap.ok(
    public.authorize_application_export('d1000000-0000-0000-0000-0000000000f1') = 'denied',
    'G04c évaluateur : export refusé');
reset role;
select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'applications.exported' and outcome = 'denied'
       and actor_id = 'a3000000-0000-0000-0000-0000000000f3'
       and metadata ->> 'reason' = 'no_permission'),
    'G04d tentative de l''évaluateur inscrite au journal (denied)');

select tap.login('a5000000-0000-0000-0000-0000000000f5');
select tap.ok(
    public.authorize_application_export('d1000000-0000-0000-0000-0000000000f1') = 'denied',
    'G04e observateur : export refusé');
reset role;

select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.ok(
    public.authorize_application_export('d1000000-0000-0000-0000-0000000000f1') = 'denied',
    'G04f candidat : export refusé');
reset role;
select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'applications.exported' and outcome = 'denied'
       and actor_id = 'a5000000-0000-0000-0000-0000000000f5'),
    'G04e2 tentative de l''observateur inscrite au journal (denied)');
select tap.ok(
    (select count(*) = 0 from public.audit_logs
     where action = 'applications.exported'
       and actor_id = 'b1000000-0000-0000-0000-0000000000f1'),
    'G04g un candidat ne remplit pas le journal');

set local role anon;
select tap.refused(
    $$select public.authorize_application_export('d1000000-0000-0000-0000-0000000000f1')$$,
    'G04h anonyme : fonction inaccessible');
reset role;

-- ------------------------------------------------------------
-- G05 : journalisation de l'export
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select public.record_application_export(
    'd1000000-0000-0000-0000-0000000000f1', 'xlsx', 2,
    '{"scope":"matching","criteria_count":1}'::jsonb, '{"ip":"41.203.12.0","secret":"x"}'::jsonb);
select tap.refused(
    $$select public.record_application_export('d1000000-0000-0000-0000-0000000000f1', 'csv', 2)$$,
    'G05b format non autorisé refusé');
select tap.refused(
    $$select public.record_application_export('d1000000-0000-0000-0000-0000000000f1', 'pdf', -1)$$,
    'G05c nombre de lignes négatif refusé');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'applications.exported' and outcome = 'success'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'
       and entity_type = 'recruitment_offer'
       and entity_id = 'd1000000-0000-0000-0000-0000000000f1'
       and metadata ->> 'format' = 'xlsx'
       and (metadata ->> 'row_count')::int = 2
       and metadata -> 'criteria' ->> 'scope' = 'matching'
       and context = '{"ip":"41.203.12.0"}'::jsonb),
    'G05a export inscrit : format, nombre de lignes, critères, contexte filtré');

select tap.login('a3000000-0000-0000-0000-0000000000f3');
select tap.refused(
    $$select public.record_application_export('d1000000-0000-0000-0000-0000000000f1', 'pdf', 1)$$,
    'G05d évaluateur : inscription d''un export refusée');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000f2');
select public.record_application_export(
    'd1000000-0000-0000-0000-0000000000f1', 'pdf', 1, '[1,2]'::jsonb);
reset role;
select tap.ok(
    (select metadata -> 'criteria' = '{}'::jsonb from public.audit_logs
     where action = 'applications.exported' and metadata ->> 'format' = 'pdf'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'),
    'G05e critères non conformes remplacés par un objet vide');

-- ------------------------------------------------------------
-- G06 : plafond d'exports
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');
do $$
begin
    for i in 1..8 loop
        perform public.record_application_export(
            'd1000000-0000-0000-0000-0000000000f1', 'xlsx', 1);
    end loop;
end;
$$;
select tap.refused(
    $$select public.authorize_application_export('d1000000-0000-0000-0000-0000000000f1')$$,
    'G06a dixième export déjà inscrit : onzième refusé dans la fenêtre');
select tap.refused(
    $$select public.record_application_export('d1000000-0000-0000-0000-0000000000f1', 'xlsx', 1)$$,
    'G06c inscription directe au-delà du plafond refusée');
reset role;

select tap.ok(
    (select count(*) = 10 from public.audit_logs
     where action = 'applications.exported' and outcome = 'success'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'),
    'G06b dix exports inscrits pour l''administrateur');

rollback;
