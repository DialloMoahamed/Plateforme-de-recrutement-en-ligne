-- ============================================================
-- Tests du module I : journal d'audit (REC-14, cahier §5.9)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_i_audit.sql
--
-- Fixtures : offre AUD-001, comptes @test.invalid. Les assertions sont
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
    ('a2000000-0000-0000-0000-0000000000f2', 'aud-ra@test.invalid',  '+22770000302', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-0000000000f3', 'aud-ev1@test.invalid', '+22770000303', now(), now(), '{}'),
    ('a4000000-0000-0000-0000-0000000000f4', 'aud-ev2@test.invalid', '+22770000304', now(), now(), '{}'),
    ('a5000000-0000-0000-0000-0000000000f5', 'aud-ob@test.invalid',  '+22770000305', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-0000000000f1', 'aud-c1@test.invalid', '+22770000311', now(), now(),
        '{"first_name":"Aissa","last_name":"Un"}'),
    ('b2000000-0000-0000-0000-0000000000f2', 'aud-c2@test.invalid', '+22770000312', now(), now(),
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
    ('d1000000-0000-0000-0000-0000000000f1', 'AUD-001', 'Offre audit', 'Description', 'Niamey',
        now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
values ('d1000000-0000-0000-0000-0000000000f1', 'diplome', 'Diplôme', 10);

insert into public.offer_required_documents (offer_id, code, name, is_required)
values ('d1000000-0000-0000-0000-0000000000f1', 'cv', 'Curriculum vitae', false);

-- Publication forcée : la publication réelle exige un avis PDF dans Storage.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference = 'AUD-001';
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

-- Affectation de l'évaluateur a3 au dossier 1.
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select public.admin_assign_application(
    (select app1 from fx), 'a3000000-0000-0000-0000-0000000000f3', 'evaluator');
reset role;

-- ------------------------------------------------------------
-- I01 : colonnes outcome et context
-- ------------------------------------------------------------
select tap.ok(
    (select count(*) = 2 from information_schema.columns
     where table_schema = 'public' and table_name = 'audit_logs'
       and column_name in ('outcome', 'context')),
    'I01a colonnes outcome et context présentes');
select tap.ok(
    (select count(*) > 0 and bool_and(outcome = 'success' and context = '{}'::jsonb)
     from public.audit_logs),
    'I01b entrées existantes : outcome=success, contexte vide');
select tap.refused(
    $$insert into public.audit_logs (actor_type, action, entity_type, outcome)
      values ('system', 'test.x', 'test', 'bizarre')$$,
    'I01c outcome hors liste refusé');

-- ------------------------------------------------------------
-- I02 : immuabilité du journal
-- ------------------------------------------------------------
select private.write_audit_log('aud.test_marker', 'test', null, '{}');

select tap.refused(
    $$update public.audit_logs set action = 'falsifie' where action = 'aud.test_marker'$$,
    'I02a propriétaire : UPDATE refusé');
select tap.refused(
    $$delete from public.audit_logs where action = 'aud.test_marker'$$,
    'I02b propriétaire : DELETE refusé');
select tap.refused(
    $$truncate public.audit_logs$$,
    'I02c propriétaire : TRUNCATE refusé');

set local role service_role;
select tap.refused(
    $$update public.audit_logs set action = 'falsifie' where action = 'aud.test_marker'$$,
    'I02d service_role : UPDATE refusé');
select tap.refused(
    $$delete from public.audit_logs where action = 'aud.test_marker'$$,
    'I02e service_role : DELETE refusé');
select tap.refused(
    $$insert into public.audit_logs (actor_type, action, entity_type)
      values ('system', 'aud.forge', 'test')$$,
    'I02f service_role : INSERT direct refusé');
reset role;

select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.refused(
    $$update public.audit_logs set action = 'falsifie' where action = 'aud.test_marker'$$,
    'I02g administrateur : UPDATE refusé');
select tap.refused(
    $$delete from public.audit_logs where action = 'aud.test_marker'$$,
    'I02h administrateur : DELETE refusé');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'aud.test_marker'),
    'I02i l''entrée de contrôle est intacte');

-- ------------------------------------------------------------
-- I03 : journalisation des accès aux dossiers
-- ------------------------------------------------------------

-- Évaluateur affecté : téléchargement d'une pièce de son dossier.
select tap.login('a3000000-0000-0000-0000-0000000000f3');
select tap.ok(
    public.record_access_event('document_downloaded', (select app1 from fx),
        (select doc1 from fxd),
        '{"ip":"41.203.12.0","user_agent":"test-agent","secret":"x"}'::jsonb)
        = 'recorded',
    'I03a évaluateur affecté : téléchargement enregistré');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.document_downloaded'
       and actor_id = 'a3000000-0000-0000-0000-0000000000f3'
       and entity_type = 'application_document'
       and entity_id = (select doc1 from fxd)
       and outcome = 'success'
       and context = '{"ip":"41.203.12.0","user_agent":"test-agent"}'::jsonb
       and (metadata ->> 'application_id')::uuid = (select app1 from fx)),
    'I03b entrée : acteur, pièce, succès, contexte filtré (clé « secret » écartée)');

-- Évaluateur non affecté : refus journalisé.
select tap.login('a4000000-0000-0000-0000-0000000000f4');
select tap.ok(
    public.record_access_event('viewed', (select app1 from fx)) = 'denied',
    'I03c évaluateur non affecté : accès refusé et signalé');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.viewed'
       and actor_id = 'a4000000-0000-0000-0000-0000000000f4'
       and outcome = 'denied'
       and metadata ->> 'reason' = 'no_access'),
    'I03d refus inscrit au journal (outcome=denied, reason=no_access)');

-- Administrateur : consultation et pièce d'un autre dossier (incohérence).
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    public.record_access_event('viewed', (select app2 from fx)) = 'recorded',
    'I03e administrateur : consultation enregistrée');
select tap.ok(
    public.record_access_event('document_downloaded', (select app1 from fx),
        (select doc2 from fxd)) = 'denied',
    'I03f pièce n''appartenant pas au dossier : refusée');
select tap.ok(
    public.record_access_event('receipt_downloaded', (select app1 from fx)) = 'recorded'
    and public.record_access_event('dossier_downloaded', (select app1 from fx)) = 'recorded',
    'I03g administrateur : reçu et dossier PDF enregistrés');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'application.document_downloaded'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'
       and outcome = 'denied' and metadata ->> 'reason' = 'document_mismatch'),
    'I03h incohérence pièce/dossier : reason=document_mismatch');

-- Observateur non affecté : refus journalisé aussi (rôle du personnel).
select tap.login('a5000000-0000-0000-0000-0000000000f5');
select tap.ok(
    public.record_access_event('dossier_downloaded', (select app1 from fx)) = 'denied',
    'I03i observateur non affecté : refusé');
reset role;

-- Candidats : rien n'est journalisé, aucune fuite d'information.
select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.ok(
    public.record_access_event('viewed', (select app1 from fx)) = 'skipped',
    'I03j candidat sur son propre dossier : non journalisé');
select tap.ok(
    public.record_access_event('viewed', (select app2 from fx)) = 'skipped',
    'I03k candidat sur le dossier d''un autre : non journalisé, réponse neutre');
reset role;

select tap.ok(
    (select count(*) = 0 from public.audit_logs
     where actor_id = 'b1000000-0000-0000-0000-0000000000f1'
       and action in ('application.viewed', 'application.document_downloaded',
                      'application.receipt_downloaded', 'application.dossier_downloaded')),
    'I03l aucune entrée au nom du candidat');

-- Entrées invalides.
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.refused(
    format($$select public.record_access_event('inconnu', %L)$$, (select app1 from fx)),
    'I03m événement inconnu refusé');
select tap.refused(
    format($$select public.record_access_event('document_downloaded', %L)$$, (select app1 from fx)),
    'I03n téléchargement sans pièce refusé');
select tap.refused(
    format($$select public.record_access_event('viewed', %L, %L)$$, (select app1 from fx), (select doc1 from fxd)),
    'I03o consultation avec pièce refusée');
reset role;

-- Contexte : valeurs tronquées.
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select public.record_access_event('viewed', (select app1 from fx),
    null, jsonb_build_object('ip', repeat('9', 100), 'user_agent', repeat('u', 500)));
reset role;
select tap.ok(
    (select length(context ->> 'ip') = 45 and length(context ->> 'user_agent') = 200
     from public.audit_logs
     where action = 'application.viewed'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'
     order by id desc limit 1),
    'I03p contexte tronqué (ip 45, user_agent 200)');

-- Anonyme.
set local role anon;
select tap.refused(
    format($$select public.record_access_event('viewed', %L)$$, (select app1 from fx)),
    'I03q anonyme : fonction inaccessible');
reset role;

-- ------------------------------------------------------------
-- I04 : connexions du personnel
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');
select tap.ok(public.record_staff_login('{"ip":"41.203.12.0"}') = true,
    'I04a administrateur : connexion enregistrée');
select tap.ok(public.record_staff_login('{"ip":"41.203.12.0"}') = false,
    'I04b doublon sous 60 s ignoré');
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs
     where action = 'auth.staff_login'
       and actor_id = 'a2000000-0000-0000-0000-0000000000f2'
       and outcome = 'success' and context ->> 'ip' = '41.203.12.0'),
    'I04c une seule entrée auth.staff_login');

select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.ok(public.record_staff_login() = false,
    'I04d candidat : rien d''inscrit');
reset role;

-- Compte du personnel désactivé : tentative inscrite en « denied ».
-- Désactivation insérée directement (la fonction admin_set_staff_account_active
-- exige roles.manage ; elle est testée dans module_a_assignments.sql).
insert into public.staff_account_status
    (user_id, is_active, deactivated_at, deactivation_reason)
values ('a5000000-0000-0000-0000-0000000000f5', false, now(), 'Test module I')
on conflict (user_id) do update
    set is_active = false, deactivated_at = now(), deactivation_reason = 'Test module I';
select tap.login('a5000000-0000-0000-0000-0000000000f5');
select tap.ok(public.record_staff_login() = true,
    'I04e compte désactivé : tentative inscrite');
reset role;
select tap.ok(
    (select outcome = 'denied' from public.audit_logs
     where action = 'auth.staff_login'
       and actor_id = 'a5000000-0000-0000-0000-0000000000f5'),
    'I04f compte désactivé : outcome=denied');

set local role anon;
select tap.refused($$select public.record_staff_login()$$,
    'I04g anonyme : fonction inaccessible');
reset role;

-- ------------------------------------------------------------
-- I05 : consultation filtrée du journal
-- ------------------------------------------------------------
select tap.login('a2000000-0000-0000-0000-0000000000f2');

select tap.ok(
    (select count(*) = 1 from public.admin_list_audit_logs(
        p_action => 'application.document_downloaded',
        p_outcome => 'success',
        p_actor_id => 'a3000000-0000-0000-0000-0000000000f3')),
    'I05a filtres action + résultat + acteur');

select tap.ok(
    (select count(*) >= 2 from public.admin_list_audit_logs(p_outcome => 'denied')),
    'I05b filtre outcome=denied');

select tap.ok(
    (select count(*) = 1 and max(total_count) >= 2
     from public.admin_list_audit_logs(p_outcome => 'denied', p_limit => 1)),
    'I05c pagination : limit=1, total_count conservé');

select tap.ok(
    (select count(*) >= 1 from public.admin_list_audit_logs(
        p_entity_id => (select doc1 from fxd))),
    'I05d filtre par entité');

select tap.ok(
    (select count(*) = 0 from public.admin_list_audit_logs(
        p_from => now() + interval '1 day')),
    'I05e filtre par période');

select tap.ok(
    (select bool_and(created_at >= lag_ok) from (
        select created_at,
               coalesce(lead(created_at) over (order by id desc), created_at) as lag_ok
        from public.admin_list_audit_logs(p_limit => 20)) t),
    'I05f tri antéchronologique');

select tap.refused($$select * from public.admin_list_audit_logs(p_limit => 0)$$,
    'I05g limite 0 refusée');
select tap.refused($$select * from public.admin_list_audit_logs(p_limit => 201)$$,
    'I05h limite 201 refusée');
select tap.refused($$select * from public.admin_list_audit_logs(p_offset => -1)$$,
    'I05i décalage négatif refusé');
select tap.refused($$select * from public.admin_list_audit_logs(p_outcome => 'autre')$$,
    'I05j résultat invalide refusé');
select tap.refused(
    $$select * from public.admin_list_audit_logs(p_from => now(), p_to => now() - interval '1 hour')$$,
    'I05k période inversée refusée');
reset role;

-- Sans permission audit_logs.read.
select tap.login('b1000000-0000-0000-0000-0000000000f1');
select tap.refused($$select * from public.admin_list_audit_logs()$$,
    'I05l candidat : consultation refusée');
reset role;

select tap.login('a5000000-0000-0000-0000-0000000000f5');
select tap.refused($$select * from public.admin_list_audit_logs()$$,
    'I05m observateur : consultation refusée');
reset role;

select tap.login('a3000000-0000-0000-0000-0000000000f3');
select tap.refused($$select * from public.admin_list_audit_logs()$$,
    'I05n évaluateur : consultation refusée');
reset role;

set local role anon;
select tap.refused($$select * from public.admin_list_audit_logs()$$,
    'I05o anonyme : consultation refusée');
reset role;

rollback;
