-- ============================================================
-- Tests du module E : reçus de soumission et pièces du dossier (REC-04)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_e_receipts.sql
--
-- Fixtures : offre RCP-001, comptes @test.invalid. Les assertions sont
-- limitées à ces données (la base contient d'autres candidatures).
-- La génération des PDF (TypeScript) n'est pas couverte ici.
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
--   b1 candidat (soumis)  b2 autre candidat (soumis)  b3 candidat (brouillon)

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('a2000000-0000-0000-0000-0000000000e2', 'rcp-ra@test.invalid',  '+22770000202', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-0000000000e3', 'rcp-ev1@test.invalid', '+22770000203', now(), now(), '{}'),
    ('a4000000-0000-0000-0000-0000000000e4', 'rcp-ev2@test.invalid', '+22770000204', now(), now(), '{}'),
    ('a5000000-0000-0000-0000-0000000000e5', 'rcp-ob@test.invalid',  '+22770000205', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-0000000000e1', 'rcp-c1@test.invalid', '+22770000211', now(), now(),
        '{"first_name":"Aissa","last_name":"Un"}'),
    ('b2000000-0000-0000-0000-0000000000e2', 'rcp-c2@test.invalid', '+22770000212', now(), now(),
        '{"first_name":"Bako","last_name":"Deux"}'),
    ('b3000000-0000-0000-0000-0000000000e3', 'rcp-c3@test.invalid', '+22770000213', now(), now(),
        '{"first_name":"Cheick","last_name":"Trois"}');

insert into public.user_roles (user_id, role_code)
values
    ('a2000000-0000-0000-0000-0000000000e2', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-0000000000e3', 'evaluator'),
    ('a4000000-0000-0000-0000-0000000000e4', 'evaluator'),
    ('a5000000-0000-0000-0000-0000000000e5', 'observer');

insert into public.recruitment_offers
    (id, reference, title, description, location, opens_at, closes_at)
values
    ('d1000000-0000-0000-0000-0000000000e1', 'RCP-001', 'Offre reçus', 'Description', 'Niamey',
        now() - interval '1 day', now() + interval '10 days');

-- La soumission fige les critères d'évaluation : l'offre doit en avoir au moins un.
insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
values ('d1000000-0000-0000-0000-0000000000e1', 'diplome', 'Diplôme', 10);

insert into public.offer_required_documents (offer_id, code, name, is_required)
values ('d1000000-0000-0000-0000-0000000000e1', 'cv', 'Curriculum vitae', false);

-- Publication forcée : la publication réelle exige un avis PDF dans Storage.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference = 'RCP-001';
alter table public.recruitment_offers enable trigger user;

select tap.make_app('b1000000-0000-0000-0000-0000000000e1', 'd1000000-0000-0000-0000-0000000000e1');
select tap.make_app('b2000000-0000-0000-0000-0000000000e2', 'd1000000-0000-0000-0000-0000000000e1');
select tap.make_app('b3000000-0000-0000-0000-0000000000e3', 'd1000000-0000-0000-0000-0000000000e1', false);

create temp table fx as
select
    (select id from public.applications where candidate_id = 'b1000000-0000-0000-0000-0000000000e1'
        and offer_id = 'd1000000-0000-0000-0000-0000000000e1') as app1,
    (select id from public.applications where candidate_id = 'b2000000-0000-0000-0000-0000000000e2'
        and offer_id = 'd1000000-0000-0000-0000-0000000000e1') as app2,
    (select id from public.applications where candidate_id = 'b3000000-0000-0000-0000-0000000000e3'
        and offer_id = 'd1000000-0000-0000-0000-0000000000e1') as app3;
grant select on fx to public;

-- Affectation de l'évaluateur a3 au dossier de b1 (par l'administrateur).
select tap.login('a2000000-0000-0000-0000-0000000000e2');
select public.admin_assign_application(
    (select app1 from fx), 'a3000000-0000-0000-0000-0000000000e3', 'evaluator');
reset role;

-- ------------------------------------------------------------
-- E01 : création automatique du reçu
-- ------------------------------------------------------------
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id in (select app1 from fx union select app2 from fx)) = 2,
    'E01a un reçu par candidature soumise');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id = (select app3 from fx)) = 0,
    'E01b aucun reçu pour un brouillon');
select tap.ok(
    (select r.reference ~ '^RC-[0-9]{4}-[0-9]{6,}$'
     from public.application_receipts r where r.application_id = (select app1 from fx)),
    'E01c format de la référence');
select tap.ok(
    (select r.issued_at = a.submitted_at
     from public.application_receipts r
     join public.applications a on a.id = r.application_id
     where r.application_id = (select app1 from fx)),
    'E01d le reçu est horodaté à l''instant de soumission');
select tap.ok(
    (select count(distinct reference) from public.application_receipts
     where application_id in (select app1 from fx union select app2 from fx)) = 2,
    'E01e références uniques');
select tap.ok(
    (select content_hash = encode(sha256(convert_to(payload::text, 'UTF8')), 'hex')
     from public.application_receipts where application_id = (select app1 from fx)),
    'E01f empreinte cohérente avec le contenu');
select tap.ok(
    (select array(select k from jsonb_object_keys(payload) k order by k)
     from public.application_receipts where application_id = (select app1 from fx))
    = array['application_id', 'candidate', 'documents', 'offer', 'submitted_at'],
    'E01g le contenu ne comporte que les rubriques prévues (aucune donnée interne)');
select tap.ok(
    (select payload -> 'offer' ->> 'reference'
     from public.application_receipts where application_id = (select app1 from fx)) = 'RCP-001'
    and
    (select payload -> 'candidate' ->> 'email'
     from public.application_receipts where application_id = (select app1 from fx)) = 'rcp-c1@test.invalid',
    'E01h contenu issu des données figées');

-- ------------------------------------------------------------
-- E02 : la soumission ne peut pas être répétée
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000e1');
select tap.refused(
    format('select public.submit_application(%L)', (select app1 from fx)),
    'E02a seconde soumission refusée');
reset role;
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id = (select app1 from fx)) = 1,
    'E02b toujours un seul reçu');

-- ------------------------------------------------------------
-- E03 : visibilité du reçu selon le rôle
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000e1');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id = (select app1 from fx)) = 1,
    'E03a candidat : voit son reçu');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id = (select app2 from fx)) = 0,
    'E03b candidat : ne voit pas le reçu d''un autre');
reset role;

select tap.login('b3000000-0000-0000-0000-0000000000e3');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id in (select app1 from fx union select app2 from fx)) = 0,
    'E03c candidat (brouillon) : aucun reçu d''autrui');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000e2');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id in (select app1 from fx union select app2 from fx)) = 2,
    'E03d administrateur recrutement : voit les reçus');
reset role;

select tap.login('a3000000-0000-0000-0000-0000000000e3');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id = (select app1 from fx)) = 1
    and
    (select count(*) from public.application_receipts
     where application_id = (select app2 from fx)) = 0,
    'E03e évaluateur affecté : uniquement le dossier attribué');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000e4');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id in (select app1 from fx union select app2 from fx)) = 0,
    'E03f évaluateur non affecté : aucun reçu');
reset role;

select tap.login('a5000000-0000-0000-0000-0000000000e5');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id in (select app1 from fx union select app2 from fx)) = 0,
    'E03g observateur non affecté : aucun reçu');
reset role;

set local role anon;
select tap.refused('select count(*) from public.application_receipts',
    'E03h anonyme : reçus inaccessibles');
reset role;

-- ------------------------------------------------------------
-- E04 : immuabilité
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000e1');
select tap.refused(
    format('update public.application_receipts set reference = %L where application_id = %L',
        'RC-2026-999999', (select app1 from fx)),
    'E04a candidat : ne modifie pas son reçu');
select tap.refused(
    format('delete from public.application_receipts where application_id = %L', (select app1 from fx)),
    'E04b candidat : ne supprime pas son reçu');
select tap.refused(
    format('insert into public.application_receipts (application_id, reference, issued_at, payload, content_hash) values (%L, %L, now(), %L, %L)',
        (select app3 from fx), 'RC-2026-999998', '{}', repeat('a', 64)),
    'E04c candidat : ne fabrique pas de reçu');
reset role;

select tap.refused(
    format('update public.application_receipts set payload = %L where application_id = %L',
        '{}', (select app1 from fx)),
    'E04d même un rôle privilégié ne modifie pas un reçu');

-- ------------------------------------------------------------
-- E05 : un profil modifié ne change pas le reçu
-- ------------------------------------------------------------
create temp table before_hash as
select content_hash from public.application_receipts
where application_id = (select app1 from fx);
grant select on before_hash to public;

update public.profiles
set first_name = 'Modifie'
where id = 'b1000000-0000-0000-0000-0000000000e1';

select tap.ok(
    (select r.content_hash = b.content_hash
        and r.payload -> 'candidate' ->> 'first_name' = 'Aissa'
     from public.application_receipts r, before_hash b
     where r.application_id = (select app1 from fx)),
    'E05 le reçu reste inchangé après modification du profil');

-- ------------------------------------------------------------
-- E06 : reprise idempotente et journal d'audit
-- ------------------------------------------------------------
select tap.ok(
    private.issue_application_receipt((select app1 from fx)) is null,
    'E06a une seconde émission ne crée rien');
select tap.ok(
    (select count(*) from public.application_receipts
     where application_id = (select app1 from fx)) = 1,
    'E06b toujours un seul reçu');
select tap.ok(
    (select count(*) from public.audit_logs
     where action = 'application.receipt_issued'
       and entity_id = (select id from public.application_receipts
                        where application_id = (select app1 from fx))) = 1,
    'E06c émission journalisée');
select tap.refused(
    format('select private.issue_application_receipt(%L)', (select app3 from fx)),
    'E06d aucun reçu pour un brouillon');

-- ------------------------------------------------------------
-- E07 : pièces du dossier (fonction réservée aux accès autorisés)
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000e1');
select tap.ok(
    (select count(*) from public.get_application_dossier_documents((select app1 from fx))) = 1,
    'E07a candidat : pièces de son dossier');
select tap.ok(
    (select count(*) from public.get_application_dossier_documents((select app2 from fx))) = 0,
    'E07b candidat : rien pour le dossier d''un autre');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000e2');
select tap.ok(
    (select count(*) from public.get_application_dossier_documents((select app2 from fx))) = 1,
    'E07c administrateur : pièces du dossier');
reset role;

select tap.login('a4000000-0000-0000-0000-0000000000e4');
select tap.ok(
    (select count(*) from public.get_application_dossier_documents((select app1 from fx))) = 0,
    'E07d évaluateur non affecté : rien');
reset role;

set local role anon;
select tap.refused(
    format('select * from public.get_application_dossier_documents(%L)', (select app1 from fx)),
    'E07e anonyme : fonction inaccessible');
reset role;

rollback;
