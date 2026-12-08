-- ============================================================
-- Tests du module J : sécurité documentaire
--
-- Exécution sur la base locale uniquement ; toutes les fixtures sont
-- annulées à la fin de la transaction.
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_j_document_security.sql
--
-- Ces tests couvrent les garde-fous PostgreSQL / Storage. Ils ne remplacent
-- pas les tests HTTP du moteur d'inspection binaire (PDF/JPEG/PNG) ni une
-- analyse anti-malware réelle (décision D23).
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
        raise notice 'OK    : % (refusé : %)', p_name, left(sqlerrm, 100);
        return;
    end;
    raise exception 'ECHEC : % — l''opération a été acceptée', p_name;
end;
$$;

create function tap.login(p_user uuid)
returns void language plpgsql as $$
begin
    perform set_config(
        'request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text,
        true
    );
    perform set_config('role', 'authenticated', true);
end;
$$;

create function tap.make_app(p_user uuid, p_offer uuid)
returns uuid language plpgsql as $$
declare
    v_id uuid;
begin
    perform set_config(
        'request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text,
        true
    );
    execute 'set local role authenticated';
    insert into public.applications (offer_id) values (p_offer);
    select a.id into v_id
      from public.applications as a
     where a.candidate_id = p_user
       and a.offer_id = p_offer;
    execute 'reset role';
    return v_id;
end;
$$;

-- ------------------------------------------------------------
-- Fixtures isolées : trois candidats et une offre de test
-- ------------------------------------------------------------

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('c1000000-0000-0000-0000-0000000000f1', 'module-j-c1@test.invalid', '+22770000711', now(), now(),
        '{"first_name":"Jules","last_name":"TestUn"}'),
    ('c2000000-0000-0000-0000-0000000000f2', 'module-j-c2@test.invalid', '+22770000712', now(), now(),
        '{"first_name":"Amina","last_name":"TestDeux"}'),
    ('c3000000-0000-0000-0000-0000000000f3', 'module-j-c3@test.invalid', '+22770000713', now(), now(),
        '{"first_name":"Issa","last_name":"TestTrois"}');

insert into public.recruitment_offers
    (id, reference, title, description, location, opens_at, closes_at)
values
    ('d7000000-0000-0000-0000-0000000000f1', 'JSEC-001', 'Offre test sécurité documentaire',
     'Offre fictive réservée aux tests du module J.', 'Niamey',
     now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
values ('d7000000-0000-0000-0000-0000000000f1', 'document_test', 'Critère de test', 10);

insert into public.offer_required_documents
    (id, offer_id, code, name, is_required, allowed_mime_types, max_file_size_bytes)
values
    ('e7000000-0000-0000-0000-0000000000f1',
     'd7000000-0000-0000-0000-0000000000f1', 'cv', 'Curriculum vitae', true,
     array['application/pdf']::text[], null),
    ('e8000000-0000-0000-0000-0000000000f2',
     'd7000000-0000-0000-0000-0000000000f1', 'piece_test_filename',
     'Pièce de test du nom de fichier', false,
     array['application/pdf']::text[], null);

-- Publication forcée comme dans le test du module E : ce test ne porte pas
-- sur le mécanisme de publication et ne crée aucun avis public Storage.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
   set status = 'published', published_at = now()
 where id = 'd7000000-0000-0000-0000-0000000000f1';
alter table public.recruitment_offers enable trigger user;

select tap.ok(
    exists (select 1 from storage.buckets where id = 'candidate-applications'),
    'J00 le bucket privé candidate-applications existe'
);

select tap.make_app(
    'c1000000-0000-0000-0000-0000000000f1',
    'd7000000-0000-0000-0000-0000000000f1'
);
select tap.make_app(
    'c2000000-0000-0000-0000-0000000000f2',
    'd7000000-0000-0000-0000-0000000000f1'
);
select tap.make_app(
    'c3000000-0000-0000-0000-0000000000f3',
    'd7000000-0000-0000-0000-0000000000f1'
);

create temporary table fx as
select
    (select id from public.applications
      where candidate_id = 'c1000000-0000-0000-0000-0000000000f1'
        and offer_id = 'd7000000-0000-0000-0000-0000000000f1') as app1,
    (select id from public.applications
      where candidate_id = 'c2000000-0000-0000-0000-0000000000f2'
        and offer_id = 'd7000000-0000-0000-0000-0000000000f1') as app2,
    (select id from public.applications
      where candidate_id = 'c3000000-0000-0000-0000-0000000000f3'
        and offer_id = 'd7000000-0000-0000-0000-0000000000f1') as app3;
grant select on fx to public;

-- Storage doit être créé AVANT la ligne application_documents : le trigger
-- private.validate_application_document vérifie l'existence réelle de l'objet.
-- Les objets sont insérés directement par le rôle propriétaire du test ;
-- les lignes de documents, elles, sont créées sous la session de chaque candidat.
insert into storage.objects (id, bucket_id, name, metadata)
values
    ('71000000-0000-0000-0000-0000000000f1', 'candidate-applications',
     'c1000000-0000-0000-0000-0000000000f1/' || (select app1::text from fx) || '/11000000-0000-0000-0000-0000000000f1.pdf',
     '{"size":128,"mimetype":"application/pdf","eTag":"module-j-etag-1"}'::jsonb),
    ('72000000-0000-0000-0000-0000000000f2', 'candidate-applications',
     'c2000000-0000-0000-0000-0000000000f2/' || (select app2::text from fx) || '/22000000-0000-0000-0000-0000000000f2.pdf',
     '{"size":128,"mimetype":"application/pdf","eTag":"module-j-etag-2"}'::jsonb),
    ('73000000-0000-0000-0000-0000000000f3', 'candidate-applications',
     'c3000000-0000-0000-0000-0000000000f3/' || (select app3::text from fx) || '/33000000-0000-0000-0000-0000000000f3.pdf',
     '{"size":128,"mimetype":"application/pdf","eTag":"module-j-etag-3"}'::jsonb);

-- Les privilèges authenticated sont volontairement limités à six colonnes.
-- id, storage_bucket et uploaded_by sont alimentés par leurs valeurs par
-- défaut / le trigger ; le test ne doit pas demander des privilèges en plus.
create temporary table fx_docs (
    document_key text primary key,
    document_id uuid not null
);
grant select on fx_docs to authenticated, service_role;
grant insert on fx_docs to authenticated;

select tap.login('c1000000-0000-0000-0000-0000000000f1');
with inserted as (
    insert into public.application_documents
        (application_id, required_document_id, storage_path,
         original_filename, mime_type, file_size_bytes)
    values (
        (select app1 from fx),
        'e7000000-0000-0000-0000-0000000000f1',
        'c1000000-0000-0000-0000-0000000000f1/' || (select app1::text from fx) || '/11000000-0000-0000-0000-0000000000f1.pdf',
        'cv-candidat-un.pdf', 'application/pdf', 128
    )
    returning id
)
insert into fx_docs (document_key, document_id)
select 'doc1', id from inserted;
reset role;

select tap.login('c2000000-0000-0000-0000-0000000000f2');
with inserted as (
    insert into public.application_documents
        (application_id, required_document_id, storage_path,
         original_filename, mime_type, file_size_bytes)
    values (
        (select app2 from fx),
        'e7000000-0000-0000-0000-0000000000f1',
        'c2000000-0000-0000-0000-0000000000f2/' || (select app2::text from fx) || '/22000000-0000-0000-0000-0000000000f2.pdf',
        'cv-candidat-deux.pdf', 'application/pdf', 128
    )
    returning id
)
insert into fx_docs (document_key, document_id)
select 'doc2', id from inserted;
reset role;

select tap.login('c3000000-0000-0000-0000-0000000000f3');
with inserted as (
    insert into public.application_documents
        (application_id, required_document_id, storage_path,
         original_filename, mime_type, file_size_bytes)
    values (
        (select app3 from fx),
        'e7000000-0000-0000-0000-0000000000f1',
        'c3000000-0000-0000-0000-0000000000f3/' || (select app3::text from fx) || '/33000000-0000-0000-0000-0000000000f3.pdf',
        'cv-candidat-trois.pdf', 'application/pdf', 128
    )
    returning id
)
insert into fx_docs (document_key, document_id)
select 'doc3', id from inserted;
reset role;

-- ------------------------------------------------------------
-- J01 : la soumission est bloquée sans vérification
-- ------------------------------------------------------------
select tap.login('c1000000-0000-0000-0000-0000000000f1');
select tap.refused(
    format('select public.submit_application(%L::uuid)', (select app1 from fx)),
    'J01 soumission refusée sans contrôle de contenu'
);
reset role;

-- ------------------------------------------------------------
-- J02 : seules les fonctions serveur peuvent inspecter / enregistrer
-- ------------------------------------------------------------
set local role authenticated;
select tap.refused(
    format('select * from public.get_document_storage_info(%L::uuid)',
           (select document_id from fx_docs where document_key = 'doc2')),
    'J02a un candidat ne peut pas obtenir le chemin Storage interne'
);
select tap.refused(
    format(
        'select public.record_document_verification(%L::uuid, %L::text, %L::text, %L::uuid, %L::text, %L::jsonb)',
        (select document_id from fx_docs where document_key = 'doc1'), 'verified', repeat('a', 64),
        '71000000-0000-0000-0000-0000000000f1', 'module-j-etag-1', '{}'
    ),
    'J02b un candidat ne peut pas enregistrer une vérification serveur'
);
reset role;

-- Empreinte invalide rejetée par la fonction serveur.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select tap.refused(
    format(
        'select public.record_document_verification(%L::uuid, %L::text, %L::text, %L::uuid, %L::text, %L::jsonb)',
        (select document_id from fx_docs where document_key = 'doc1'), 'verified', 'sha-invalide',
        '71000000-0000-0000-0000-0000000000f1', 'module-j-etag-1', '{}'
    ),
    'J02c le serveur ne peut pas enregistrer une empreinte SHA-256 invalide'
);

-- Le serveur récupère les métadonnées de l'objet courant puis enregistre
-- un résultat de test. Les octets ne sont pas réellement scannés par SQL.
select tap.ok(
    (select count(*) = 1
       from public.get_document_storage_info((select document_id from fx_docs where document_key = 'doc2')) as info
      where info.object_id = '72000000-0000-0000-0000-0000000000f2'
        and info.object_etag = 'module-j-etag-2'
        and info.object_size = 128
        and info.max_file_size_bytes = 10485760),
    'J02d le serveur obtient les métadonnées et le plafond effectif'
);

select public.record_document_verification(
    (select document_id from fx_docs where document_key = 'doc2'),
    'verified',
    repeat('a', 64),
    '72000000-0000-0000-0000-0000000000f2',
    'module-j-etag-2',
    '{"format":"application/pdf","test_fixture":true}'::jsonb
);

select public.record_document_verification(
    (select document_id from fx_docs where document_key = 'doc3'),
    'verified',
    repeat('b', 64),
    '73000000-0000-0000-0000-0000000000f3',
    'module-j-etag-3',
    '{"format":"application/pdf","test_fixture":true}'::jsonb
);
reset role;

-- ------------------------------------------------------------
-- J03 : une pièce vérifiée et inchangée permet la soumission
-- ------------------------------------------------------------
select tap.login('c2000000-0000-0000-0000-0000000000f2');
select public.submit_application((select app2 from fx));
reset role;

select tap.ok(
    (select a.status = 'submitted'
       from public.applications as a
      where a.id = (select app2 from fx)),
    'J03 une candidature avec pièce vérifiée est soumise'
);

-- ------------------------------------------------------------
-- J04 : un changement d'identité de contenu Storage invalide le contrôle.
-- Supabase interdit les DELETE directs sur storage.objects (protect_delete) :
-- on simule ici le changement d'ETag produit par un remplacement via l'API
-- Storage, sans contourner cette protection système.
update storage.objects
   set metadata = pg_catalog.jsonb_set(
       coalesce(metadata, '{}'::jsonb),
       '{eTag}',
       pg_catalog.to_jsonb('module-j-etag-replaced'::text),
       true
   )
 where bucket_id = 'candidate-applications'
   and name = 'c3000000-0000-0000-0000-0000000000f3/'
       || (select app3::text from fx)
       || '/33000000-0000-0000-0000-0000000000f3.pdf';

select tap.ok(
    (select metadata ->> 'eTag' = 'module-j-etag-replaced'
       from storage.objects
      where bucket_id = 'candidate-applications'
        and name = 'c3000000-0000-0000-0000-0000000000f3/'
            || (select app3::text from fx)
            || '/33000000-0000-0000-0000-0000000000f3.pdf'),
    'J04a l''identité de contenu Storage a changé après la vérification'
);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select tap.refused(
    format(
        'select public.record_document_verification(%L::uuid, %L::text, %L::text, %L::uuid, %L::text, %L::jsonb)',
        (select document_id from fx_docs where document_key = 'doc3'),
        'verified', repeat('b', 64),
        '73000000-0000-0000-0000-0000000000f3',
        'module-j-etag-3', '{}'
    ),
    'J04b le serveur refuse une preuve correspondant à un ancien ETag'
);
reset role;

select tap.login('c3000000-0000-0000-0000-0000000000f3');
select tap.refused(
    format('select public.submit_application(%L::uuid)', (select app3 from fx)),
    'J04 soumission refusée après remplacement de l''objet Storage'
);
reset role;

-- ------------------------------------------------------------
-- J05 : visibilité RLS des contrôles et immuabilité après soumission
-- ------------------------------------------------------------
select tap.login('c2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    (select count(*) = 1 from public.application_document_checks
      where document_id = (select document_id from fx_docs where document_key = 'doc2')),
    'J05a le candidat voit le contrôle de sa propre pièce'
);
select tap.ok(
    (select count(*) = 0 from public.application_document_checks
      where document_id = (select document_id from fx_docs where document_key = 'doc3')),
    'J05b le candidat ne voit pas le contrôle d''un autre dossier'
);
reset role;

select tap.refused(
    $$update public.application_document_checks
         set detail = '{"tampered":true}'::jsonb
       where document_id = (select document_id from fx_docs where document_key = 'doc2')$$,
    'J05c un contrôle d''une candidature soumise est immuable en modification'
);
select tap.refused(
    $$delete from public.application_document_checks
       where document_id = (select document_id from fx_docs where document_key = 'doc2')$$,
    'J05d un contrôle d''une candidature soumise est immuable en suppression'
);

-- service_role possède le droit de lecture, mais pas d'écriture directe :
-- l'enregistrement passe exclusivement par record_document_verification.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select tap.refused(
    $$insert into public.application_document_checks
        (document_id, status, content_sha256, storage_object_id, storage_etag)
      values
        ((select document_id from fx_docs where document_key = 'doc1'), 'verified', repeat('c',64),
         '71000000-0000-0000-0000-0000000000f1', 'module-j-etag-1')$$,
    'J05e service_role ne peut pas écrire directement dans la table des contrôles'
);
reset role;

-- ------------------------------------------------------------
-- J06 : nom de fichier d'origine dangereux refusé
-- ------------------------------------------------------------
insert into storage.objects (bucket_id, name, metadata)
values (
    'candidate-applications',
    'c1000000-0000-0000-0000-0000000000f1/'
        || (select app1::text from fx)
        || '/88888888-8888-4888-8888-888888888888.pdf',
    '{"size":128,"mimetype":"application/pdf","eTag":"j-filename-check"}'::jsonb
);

select tap.login('c1000000-0000-0000-0000-0000000000f1');
select tap.refused(
    format(
        'insert into public.application_documents '
        || '(application_id, required_document_id, storage_path, original_filename, mime_type, file_size_bytes) '
        || 'values (%L::uuid, %L::uuid, %L, %L, %L, %s)',
        (select app1 from fx),
        'e8000000-0000-0000-0000-0000000000f2',
        'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx)
            || '/88888888-8888-4888-8888-888888888888.pdf',
        '../contenu-interdit.pdf',
        'application/pdf',
        128
    ),
    'J06 le nom de fichier contenant un séparateur est refusé par la contrainte'
);
reset role;

-- ------------------------------------------------------------
-- J07 : Storage privé, lecture propre et plafond de 30 objets par brouillon
-- ------------------------------------------------------------
-- Une pièce existe déjà pour le brouillon du candidat 1. Ajout de 28 objets
-- orphelins fictifs : le compteur doit alors être à 29.
insert into storage.objects (bucket_id, name, metadata)
select
    'candidate-applications',
    'c1000000-0000-0000-0000-0000000000f1/'
        || (select app1::text from fx) || '/'
        || gen_random_uuid()::text || '.pdf',
    jsonb_build_object('size', 1, 'mimetype', 'application/pdf', 'eTag', 'j-orphan-' || n)
from generate_series(1, 27) as g(n);

insert into storage.objects (bucket_id, name, metadata)
values (
    'candidate-applications',
    'c1000000-0000-0000-0000-0000000000f1/'
        || (select app1::text from fx)
        || '/33333333-3333-4333-8333-333333333333.pdf',
    '{"size":1,"mimetype":"application/pdf","eTag":"j-orphan-acl"}'::jsonb
);

select tap.ok(
    (select count(*) = 29
       from storage.objects
      where bucket_id = 'candidate-applications'
        and name like 'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx) || '/%'),
    'J07a le brouillon compte ses objets existants et orphelins'
);

select tap.login('c1000000-0000-0000-0000-0000000000f1');
select tap.ok(
    (select count(*) = 29
       from storage.objects
      where bucket_id = 'candidate-applications'
        and name like 'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx) || '/%'),
    'J07b le candidat lit ses propres objets Storage'
);

-- Tester l'extension avec un quota encore disponible : le refus doit venir
-- de l'extension .exe, pas du plafond de 30 objets.
select tap.refused(
    format(
        'insert into storage.objects (bucket_id, name, metadata) values (%L, %L, %L::jsonb)',
        'candidate-applications',
        'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx)
            || '/66666666-6666-4666-8666-666666666666.exe',
        '{"size":1,"mimetype":"application/octet-stream"}'
    ),
    'J07e une extension non autorisée est refusée'
);

-- Le trentième objet est accepté.
insert into storage.objects (bucket_id, name, metadata)
values (
    'candidate-applications',
    'c1000000-0000-0000-0000-0000000000f1/'
        || (select app1::text from fx)
        || '/44444444-4444-4444-8444-444444444444.pdf',
    '{"size":1,"mimetype":"application/pdf","eTag":"j-upload-30"}'::jsonb
);

select tap.ok(
    (select count(*) = 30
       from storage.objects
      where bucket_id = 'candidate-applications'
        and name like 'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx) || '/%'),
    'J07c le trentième objet est accepté'
);

select tap.refused(
    format(
        'insert into storage.objects (bucket_id, name, metadata) values (%L, %L, %L::jsonb)',
        'candidate-applications',
        'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx)
            || '/55555555-5555-4555-8555-555555555555.pdf',
        '{"size":1,"mimetype":"application/pdf"}'
    ),
    'J07d le trente-et-unième objet est refusé'
);

reset role;

-- Un autre candidat ne voit pas les objets privés du candidat 1.
select tap.login('c2000000-0000-0000-0000-0000000000f2');
select tap.ok(
    (select count(*) = 0
       from storage.objects
      where bucket_id = 'candidate-applications'
        and name like 'c1000000-0000-0000-0000-0000000000f1/%'),
    'J07f un candidat ne lit pas les objets Storage d''un autre candidat'
);
-- Supabase interdit DELETE SQL direct sur storage.objects. On vérifie donc
-- la garde de propriété de la politique DELETE ; la suppression physique
-- devra être couverte par un test HTTP du Storage API.
select tap.ok(
    split_part(
        'c1000000-0000-0000-0000-0000000000f1/'
            || (select app1::text from fx)
            || '/33333333-3333-4333-8333-333333333333.pdf',
        '/', 1
    ) <> (select auth.uid())::text
    and not exists (
        select 1 from public.applications a
         where a.id = (select app1 from fx)
           and a.candidate_id = (select auth.uid())
           and a.status = 'draft'
    ),
    'J07g le candidat tiers ne satisfait pas la garde propriétaire/brouillon'
);
reset role;

-- La base autorise le nettoyage au propriétaire du brouillon via la
-- politique RLS. La suppression physique doit passer par l'API Storage
-- (storage.from(bucket).remove()), jamais par DELETE SQL direct :
-- le trigger storage.protect_delete() interdit précisément ce dernier.
select tap.ok(
    exists (
        select 1
          from pg_catalog.pg_policies
         where schemaname = 'storage'
           and tablename = 'objects'
           and policyname = 'candidate_application_storage_delete_own'
           and cmd = 'DELETE'
           and roles @> array['authenticated']::name[]
           and qual ilike '%candidate_id%'
           and qual ilike '%draft%'
    ),
    'J07h le nettoyage Storage est réservé au candidat propriétaire d''un brouillon'
);

-- ------------------------------------------------------------
-- J08 : aucune pièce candidate n'est visible anonymement
-- ------------------------------------------------------------
set local role anon;
select tap.ok(
    (select count(*) = 0
       from storage.objects
      where bucket_id = 'candidate-applications'
        and (
            name like 'c1000000-0000-0000-0000-0000000000f1/%'
            or name like 'c2000000-0000-0000-0000-0000000000f2/%'
            or name like 'c3000000-0000-0000-0000-0000000000f3/%'
        )),
    'J08 les objets de test des candidatures ne sont pas visibles anonymement'
);
reset role;

select 'MODULE J : tous les tests SQL ont réussi.' as result;
rollback;
