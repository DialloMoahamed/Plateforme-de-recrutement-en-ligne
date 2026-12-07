-- ============================================================
-- Tests du module M : portail public des offres (REC-01, REC-07)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_m_public_portal.sql
--
-- Fixtures : références PUB-*, comptes @test.invalid. Les filtres des
-- assertions se limitent à ces références (la base contient d'autres
-- offres).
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

-- ------------------------------------------------------------
-- Jeu de données fictif
-- ------------------------------------------------------------
--   b1 candidat vérifié   b2 candidat NON vérifié
--   PUB-OPEN    publiée, ouverte, avis public + annexe privée
--   PUB-DRAFT   brouillon          PUB-FUTURE  publiée, pas encore ouverte
--   PUB-CLOSED  publiée, clôturée  PUB-ARCH    archivée

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('b1000000-0000-0000-0000-0000000000a1', 'pub1@test.invalid', '+22770000101', now(), now(),
        '{"first_name":"Pub","last_name":"Verifie"}'),
    ('b2000000-0000-0000-0000-0000000000a2', 'pub2@test.invalid', '+22770000102', null, null,
        '{"first_name":"Pub","last_name":"NonVerifie"}');

insert into public.recruitment_offers
    (id, reference, title, summary, description, location, opens_at, closes_at)
values
    ('d1000000-0000-0000-0000-0000000000a1', 'PUB-OPEN', 'Administrateur civil', 'Résumé ouvert',
        'Description', 'Niamey', now() - interval '1 day', now() + interval '10 days'),
    ('d2000000-0000-0000-0000-0000000000a2', 'PUB-DRAFT', 'Offre brouillon', 'x',
        'Description', 'Niamey', now() - interval '1 day', now() + interval '10 days'),
    ('d3000000-0000-0000-0000-0000000000a3', 'PUB-FUTURE', 'Offre future', 'x',
        'Description', 'Zinder', now() + interval '5 days', now() + interval '20 days'),
    ('d4000000-0000-0000-0000-0000000000a4', 'PUB-CLOSED', 'Offre close', 'x',
        'Description', 'Maradi', now() - interval '20 days', now() - interval '1 day'),
    ('d5000000-0000-0000-0000-0000000000a5', 'PUB-ARCH', 'Offre archivée', 'x',
        'Description', 'Agadez', now() - interval '40 days', now() - interval '30 days');

insert into public.offer_required_documents (offer_id, code, name)
values ('d1000000-0000-0000-0000-0000000000a1', 'cv', 'Curriculum vitae');

-- Publication / clôture / archivage forcés : la publication réelle exige
-- un avis PDF présent dans Storage.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference in ('PUB-OPEN', 'PUB-FUTURE', 'PUB-CLOSED');
update public.recruitment_offers
set status = 'archived'
where reference = 'PUB-ARCH';
alter table public.recruitment_offers enable trigger user;

alter table public.offer_documents disable trigger user;
insert into public.offer_documents
    (id, offer_id, title, document_type, storage_path, original_filename, file_size_bytes, is_public)
values
    ('e1000000-0000-0000-0000-0000000000a1', 'd1000000-0000-0000-0000-0000000000a1',
        'Avis officiel', 'notice', 'offers/d1000000-0000-0000-0000-0000000000a1/e1000000-0000-0000-0000-0000000000a1.pdf', 'avis.pdf', 1000, true),
    ('e2000000-0000-0000-0000-0000000000a2', 'd1000000-0000-0000-0000-0000000000a1',
        'Annexe interne', 'annex', 'offers/d1000000-0000-0000-0000-0000000000a1/e2000000-0000-0000-0000-0000000000a2.pdf', 'annexe.pdf', 1000, false),
    ('e3000000-0000-0000-0000-0000000000a3', 'd2000000-0000-0000-0000-0000000000a2',
        'Avis brouillon', 'notice', 'offers/d2000000-0000-0000-0000-0000000000a2/e3000000-0000-0000-0000-0000000000a3.pdf', 'draft.pdf', 1000, true),
    ('e4000000-0000-0000-0000-0000000000a4', 'd4000000-0000-0000-0000-0000000000a4',
        'Avis clos', 'notice', 'offers/d4000000-0000-0000-0000-0000000000a4/e4000000-0000-0000-0000-0000000000a4.pdf', 'closed.pdf', 1000, true);
alter table public.offer_documents enable trigger user;

-- Objets Storage fictifs : une pièce de candidature et une annexe non publique.
insert into storage.objects (bucket_id, name)
values
    ('candidate-applications',
     'f1000000-0000-0000-0000-0000000000a1/f2000000-0000-0000-0000-0000000000a1/f3000000-0000-0000-0000-0000000000a1.pdf'),
    ('offer-documents',
     'offers/d1000000-0000-0000-0000-0000000000a1/e2000000-0000-0000-0000-0000000000a2.pdf');

-- ------------------------------------------------------------
-- M01 : anonyme — liste
-- ------------------------------------------------------------
set local role anon;

select tap.ok(
    (select count(*) from public.list_public_offers('PUB-', null, 50, 0)) = 1,
    'M01a anonyme : une seule offre PUB-* visible (publiée et ouverte)');
select tap.ok(
    (select reference from public.list_public_offers('PUB-', null, 50, 0)) = 'PUB-OPEN',
    'M01b anonyme : PUB-OPEN est l''offre visible');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-DRAFT', null, 50, 0)) = 0,
    'M01c anonyme : aucun brouillon');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-FUTURE', null, 50, 0)) = 0,
    'M01d anonyme : offre pas encore ouverte absente');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-CLOSED', null, 50, 0)) = 0,
    'M01e anonyme : offre clôturée absente du catalogue');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-ARCH', null, 50, 0)) = 0,
    'M01f anonyme : offre archivée absente');
select tap.ok(
    (select has_public_notice from public.list_public_offers('PUB-OPEN', null, 50, 0)),
    'M01g anonyme : avis public signalé');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-', 'Niamey', 50, 0)) = 1
    and (select count(*) from public.list_public_offers('PUB-', 'Zinder', 50, 0)) = 0,
    'M01h filtre par lieu');
select tap.ok(
    (select count(*) from public.list_public_offers('100%', null, 50, 0)) = 0,
    'M01i les caractères % et _ de la recherche sont littéraux');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-', null, 0, -5)) = 1,
    'M01j limite et décalage hors bornes ramenés dans les bornes');

-- ------------------------------------------------------------
-- M02 : anonyme — détail
-- ------------------------------------------------------------
select tap.ok(
    public.get_public_offer('d1000000-0000-0000-0000-0000000000a1') is not null,
    'M02a anonyme : détail d''une offre ouverte');
select tap.ok(
    jsonb_array_length(public.get_public_offer('d1000000-0000-0000-0000-0000000000a1') -> 'required_documents') = 1,
    'M02b pièces exigées présentes');
select tap.ok(
    jsonb_array_length(public.get_public_offer('d1000000-0000-0000-0000-0000000000a1') -> 'documents') = 1,
    'M02c seul le document public est listé');
select tap.ok(
    not (public.get_public_offer('d1000000-0000-0000-0000-0000000000a1') -> 'documents' -> 0 ? 'storage_path'),
    'M02d aucun chemin Storage dans le détail');
select tap.ok(
    not (public.get_public_offer('d1000000-0000-0000-0000-0000000000a1') ? 'created_by'),
    'M02e aucun identifiant d''agent dans le détail');
select tap.ok(
    public.get_public_offer('d2000000-0000-0000-0000-0000000000a2') is null,
    'M02f brouillon : détail refusé');
select tap.ok(
    public.get_public_offer('d3000000-0000-0000-0000-0000000000a3') is null,
    'M02g offre non encore ouverte : détail refusé');
select tap.ok(
    public.get_public_offer('d4000000-0000-0000-0000-0000000000a4') is null,
    'M02h offre clôturée : détail refusé');
select tap.ok(
    public.get_public_offer('d5000000-0000-0000-0000-0000000000a5') is null,
    'M02i offre archivée : détail refusé');

-- ------------------------------------------------------------
-- M03 : anonyme — aucune donnée candidat, aucune écriture
-- ------------------------------------------------------------
select tap.refused('select count(*) from public.profiles',
    'M03a anonyme : profils inaccessibles');
select tap.refused('select count(*) from public.applications',
    'M03b anonyme : candidatures inaccessibles');
select tap.refused('select count(*) from public.application_documents',
    'M03c anonyme : pièces de candidature inaccessibles');
select tap.refused(
    $$insert into public.applications (offer_id) values ('d1000000-0000-0000-0000-0000000000a1')$$,
    'M03d anonyme : ne crée aucune candidature');
select tap.refused(
    $$select * from public.resolve_public_offer_document(
        'd1000000-0000-0000-0000-0000000000a1', 'e1000000-0000-0000-0000-0000000000a1')$$,
    'M03e anonyme : ne peut pas résoudre un chemin Storage');
select tap.ok(
    (select count(*) from storage.objects
     where bucket_id = 'candidate-applications'
       and name like 'f1000000-%') = 0,
    'M03f anonyme : aucune pièce de candidature visible dans Storage');
select tap.ok(
    (select count(*) from storage.objects
     where bucket_id = 'offer-documents'
       and name = 'offers/d1000000-0000-0000-0000-0000000000a1/e2000000-0000-0000-0000-0000000000a2.pdf') = 0,
    'M03g anonyme : annexe non publique invisible dans Storage');

reset role;

-- ------------------------------------------------------------
-- M04 : résolution des documents (service_role uniquement)
-- ------------------------------------------------------------
set local role service_role;

select tap.ok(
    (select count(*) from public.resolve_public_offer_document(
        'd1000000-0000-0000-0000-0000000000a1', 'e1000000-0000-0000-0000-0000000000a1')) = 1,
    'M04a avis public d''une offre ouverte résolu');
select tap.ok(
    (select count(*) from public.resolve_public_offer_document(
        'd1000000-0000-0000-0000-0000000000a1', 'e2000000-0000-0000-0000-0000000000a2')) = 0,
    'M04b document non public refusé');
select tap.ok(
    (select count(*) from public.resolve_public_offer_document(
        'd2000000-0000-0000-0000-0000000000a2', 'e3000000-0000-0000-0000-0000000000a3')) = 0,
    'M04c avis d''un brouillon refusé');
select tap.ok(
    (select count(*) from public.resolve_public_offer_document(
        'd4000000-0000-0000-0000-0000000000a4', 'e4000000-0000-0000-0000-0000000000a4')) = 0,
    'M04d avis d''une offre clôturée refusé');
select tap.ok(
    (select count(*) from public.resolve_public_offer_document(
        'd2000000-0000-0000-0000-0000000000a2', 'e1000000-0000-0000-0000-0000000000a1')) = 0,
    'M04e document associé à une autre offre refusé');

reset role;

-- ------------------------------------------------------------
-- M05 : authentifié — fonction de résolution inaccessible
-- ------------------------------------------------------------
select tap.login('b1000000-0000-0000-0000-0000000000a1');
select tap.refused(
    $$select * from public.resolve_public_offer_document(
        'd1000000-0000-0000-0000-0000000000a1', 'e1000000-0000-0000-0000-0000000000a1')$$,
    'M05a candidat : ne peut pas résoudre un chemin Storage');
select tap.ok(
    (select count(*) from public.list_public_offers('PUB-', null, 50, 0)) = 1,
    'M05b candidat : même catalogue public');
reset role;

-- ------------------------------------------------------------
-- M06 : candidature — vérification des coordonnées et période (base)
-- ------------------------------------------------------------
select tap.login('b2000000-0000-0000-0000-0000000000a2');
select tap.refused(
    $$insert into public.applications (offer_id) values ('d1000000-0000-0000-0000-0000000000a1')$$,
    'M06a candidat non vérifié : brouillon refusé');
reset role;

select tap.login('b1000000-0000-0000-0000-0000000000a1');
select tap.refused(
    $$insert into public.applications (offer_id) values ('d3000000-0000-0000-0000-0000000000a3')$$,
    'M06b offre non encore ouverte : brouillon refusé');
select tap.refused(
    $$insert into public.applications (offer_id) values ('d4000000-0000-0000-0000-0000000000a4')$$,
    'M06c offre clôturée : brouillon refusé');
select tap.refused(
    $$insert into public.applications (offer_id) values ('d2000000-0000-0000-0000-0000000000a2')$$,
    'M06d offre en brouillon : candidature refusée');
insert into public.applications (offer_id) values ('d1000000-0000-0000-0000-0000000000a1');
select tap.ok(
    (select count(*) from public.applications
     where offer_id = 'd1000000-0000-0000-0000-0000000000a1'
       and candidate_id = 'b1000000-0000-0000-0000-0000000000a1') = 1,
    'M06e candidat vérifié : brouillon créé sur une offre ouverte');
reset role;

rollback;
