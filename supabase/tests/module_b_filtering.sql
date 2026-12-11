-- ============================================================
-- Tests du module B : filtrage et recherche des candidatures (REC-10)
--
-- Exécution (base locale ; tout est annulé à la fin) :
--
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--        -v ON_ERROR_STOP=1 -f supabase/tests/module_b_filtering.sql
--
-- Le script s'arrête à la première assertion en échec. Les comptes et
-- données de test existants ne sont pas modifiés.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- Outils d'assertion (supprimés à l'annulation finale)
-- ------------------------------------------------------------

create schema tap;
grant usage on schema tap to public;

create function tap.login(p_user uuid)
returns void
language plpgsql
as $$
begin
    perform set_config(
        'request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text,
        true
    );
    perform set_config('role', 'authenticated', true);
end;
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

-- Compare les prénoms retournés (triés) à une liste attendue.
create function tap.names_are(p_sql text, p_expected text, p_name text)
returns void
language plpgsql
as $$
declare
    v_actual text;
begin
    execute 'select coalesce(string_agg(n, '','' order by n), '''') from ('
            || p_sql || ') as t(n)'
        into v_actual;
    if v_actual is distinct from p_expected then
        raise exception 'ECHEC : % — obtenu [%], attendu [%]', p_name, v_actual, p_expected;
    end if;
    raise notice 'OK    : %', p_name;
end;
$$;

-- Compare les prénoms retournés dans l'ordre de la requête.
create function tap.order_is(p_sql text, p_expected text, p_name text)
returns void
language plpgsql
as $$
declare
    v_actual text;
begin
    execute 'select coalesce(string_agg(n, '','' order by o), '''') from ('
            || 'select n, row_number() over () as o from (' || p_sql
            || ') as r(n)) as t'
        into v_actual;
    if v_actual is distinct from p_expected then
        raise exception 'ECHEC : % — obtenu [%], attendu [%]', p_name, v_actual, p_expected;
    end if;
    raise notice 'OK    : %', p_name;
end;
$$;

-- Crée, en tant que candidat, un brouillon avec ses réponses, puis le soumet.
create function tap.make_app(p_user uuid, p_offer uuid, p_answers jsonb, p_submit boolean default true)
returns uuid
language plpgsql
as $$
declare
    v_id uuid;
    v_key text;
begin
    perform set_config(
        'request.jwt.claims',
        json_build_object('sub', p_user, 'role', 'authenticated')::text,
        true
    );
    execute 'set local role authenticated';

    insert into public.applications (offer_id) values (p_offer);

    select a.id into v_id
    from public.applications a
    where a.candidate_id = p_user and a.offer_id = p_offer;

    for v_key in select jsonb_object_keys(p_answers) loop
        insert into public.application_answers (application_id, field_key, answer)
        values (v_id, v_key, p_answers -> v_key);
    end loop;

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
--   a2 administrateur recrutement   a3 évaluateur 1 (affecté à C1 et C3)
--   a4 évaluateur 2 (non affecté)   b1..b6 candidats C1..C6

insert into auth.users
    (id, email, phone, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
values
    ('a2000000-0000-0000-0000-000000000002', 'ra@test.invalid',  '+22770000002', now(), now(), '{}'),
    ('a3000000-0000-0000-0000-000000000003', 'ev1@test.invalid', '+22770000003', now(), now(), '{}'),
    ('a4000000-0000-0000-0000-000000000004', 'ev2@test.invalid', '+22770000004', now(), now(), '{}'),
    ('b1000000-0000-0000-0000-000000000001', 'c1@test.invalid', '+22770000011', now(), now(), '{"first_name":"C1","last_name":"Test"}'),
    ('b2000000-0000-0000-0000-000000000002', 'c2@test.invalid', '+22770000012', now(), now(), '{"first_name":"C2","last_name":"Test"}'),
    ('b3000000-0000-0000-0000-000000000003', 'c3@test.invalid', '+22770000013', now(), now(), '{"first_name":"C3","last_name":"Test"}'),
    ('b4000000-0000-0000-0000-000000000004', 'c4@test.invalid', '+22770000014', now(), now(), '{"first_name":"C4","last_name":"Test"}'),
    ('b5000000-0000-0000-0000-000000000005', 'c5@test.invalid', '+22770000015', now(), now(), '{"first_name":"C5","last_name":"Test"}'),
    ('b6000000-0000-0000-0000-000000000006', 'c6@test.invalid', '+22770000016', now(), now(), '{"first_name":"C6","last_name":"Test"}');

insert into public.user_roles (user_id, role_code)
values
    ('a2000000-0000-0000-0000-000000000002', 'recruitment_admin'),
    ('a3000000-0000-0000-0000-000000000003', 'evaluator'),
    ('a4000000-0000-0000-0000-000000000004', 'evaluator');

insert into public.recruitment_offers
    (id, reference, title, description, opens_at, closes_at)
values
    ('c1000000-0000-0000-0000-000000000001', 'FLT-001', 'Offre filtrage', 'Description',
        now() - interval '1 day', now() + interval '10 days'),
    ('c2000000-0000-0000-0000-000000000002', 'FLT-002', 'Autre offre', 'Description',
        now() - interval '1 day', now() + interval '10 days');

insert into public.evaluation_criteria (offer_id, criterion_key, title, max_points)
select id, 'diplome', 'Diplôme', 10 from public.recruitment_offers
where reference like 'FLT-%';

insert into public.offer_form_fields
    (offer_id, field_key, label, field_type, options, display_order)
values
    ('c1000000-0000-0000-0000-000000000001', 'experience_years', 'Expérience (années)', 'number', '[]', 1),
    ('c1000000-0000-0000-0000-000000000001', 'diploma_level', 'Niveau de diplôme', 'select',
        '["licence","master","doctorat"]', 2),
    ('c1000000-0000-0000-0000-000000000001', 'city', 'Ville', 'text', '[]', 3),
    ('c1000000-0000-0000-0000-000000000001', 'available_from', 'Disponible à partir du', 'date', '[]', 4),
    ('c1000000-0000-0000-0000-000000000001', 'motivation', 'Motivation', 'textarea', '[]', 5),
    ('c2000000-0000-0000-0000-000000000002', 'city', 'Ville', 'text', '[]', 1);

-- Publication forcée : la publication réelle exige un avis PDF dans Storage.
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers
set status = 'published', published_at = now()
where reference like 'FLT-%';
alter table public.recruitment_offers enable trigger user;

select tap.make_app('b1000000-0000-0000-0000-000000000001', 'c1000000-0000-0000-0000-000000000001',
    '{"experience_years":2,"diploma_level":"licence","city":"Niamey","available_from":"2027-01-10","motivation":"Passion pour le service public"}');
select tap.make_app('b2000000-0000-0000-0000-000000000002', 'c1000000-0000-0000-0000-000000000001',
    '{"experience_years":5,"diploma_level":"master","city":"Zinder","available_from":"2027-02-01"}');
select tap.make_app('b3000000-0000-0000-0000-000000000003', 'c1000000-0000-0000-0000-000000000001',
    '{"experience_years":8,"diploma_level":"master","city":"Niamey","available_from":"2027-01-15"}');
select tap.make_app('b4000000-0000-0000-0000-000000000004', 'c1000000-0000-0000-0000-000000000001',
    '{"experience_years":12,"diploma_level":"doctorat","city":"Maradi","available_from":"2026-12-20"}');
select tap.make_app('b5000000-0000-0000-0000-000000000005', 'c1000000-0000-0000-0000-000000000001',
    '{"experience_years":5,"diploma_level":"licence","city":"Niamey"}');
-- C6 : brouillon, jamais soumis.
select tap.make_app('b6000000-0000-0000-0000-000000000006', 'c1000000-0000-0000-0000-000000000001',
    '{"experience_years":20,"diploma_level":"doctorat","city":"Niamey"}', false);

-- Instantané pour vérifier que la recherche ne modifie rien.
create temp table before_status as
    select id, status from public.applications;
create temp table before_counts as
    select (select count(*) from public.application_status_history) as history,
           (select count(*) from public.application_decisions) as decisions;
grant select on before_status, before_counts to public;


-- ============================================================
-- B01 à B07 : opérateurs et combinaisons (administrateur recrutement)
-- ============================================================

select tap.login('a2000000-0000-0000-0000-000000000002');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":5},
                        {"field_key":"diploma_level","operator":"in","value":["master","doctorat"]}]')$$,
    'C2,C3,C4', 'B01 seuil minimal ET choix dans une liste');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_match_mode => 'any',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":10},
                        {"field_key":"city","operator":"contains","value":"ZIND"}]')$$,
    'C2,C4', 'B02 combinaison OU, correspondance insensible à la casse');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"experience_years","operator":"between","value":{"min":3,"max":8}}]')$$,
    'C2,C3,C5', 'B03 intervalle numérique, bornes incluses');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"city","operator":"eq","value":" NIAMEY "}]')$$,
    'C1,C3,C5', 'B04 égalité de texte insensible à la casse');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"available_from","operator":"gte","value":"2027-01-12"}]')$$,
    'C2,C3', 'B05 seuil de date ; réponse absente jamais retenue');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"available_from","operator":"between","value":{"min":"2027-01-01","max":"2027-01-31"}}]')$$,
    'C1,C3', 'B06 intervalle de dates');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"experience_years","operator":"eq","value":5}]')$$,
    'C2,C5', 'B06b égalité numérique');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_scope => 'non_matching',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":5},
                        {"field_key":"diploma_level","operator":"in","value":["master","doctorat"]}]')$$,
    'C1,C5', 'B07a portée « non correspondants »');

select tap.ok(
    (select count(*) = 5 and count(*) filter (where matches_filter) = 3
     from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_scope => 'all',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":5},
                        {"field_key":"diploma_level","operator":"in","value":["master","doctorat"]}]')),
    'B07b portée « tous » : 5 dossiers dont 3 correspondants');

select tap.ok(
    (select criteria_results = '[{"field_key":"experience_years","operator":"gte","matched":true},
                                 {"field_key":"diploma_level","operator":"in","matched":false}]'::jsonb
     from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_scope => 'all',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":5},
                        {"field_key":"diploma_level","operator":"in","value":["master","doctorat"]}]')
     where candidate_first_name = 'C5'),
    'B07c résultats transparents critère par critère');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001')$$,
    'C1,C2,C3,C4,C5', 'B07d sans critère : tous les dossiers soumis');

-- B08 : statuts (le changement est fait par l'administrateur, pas par la recherche).
-- (module D : le changement de statut passe par change_application_status)
select tap.ok(
    (public.change_application_status(
        (select id from public.applications
         where candidate_id = 'b1000000-0000-0000-0000-000000000001'),
        'under_review') ->> 'ok')::boolean,
    'B08a mise en examen par l''administrateur (module D)');

select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_statuses => array['under_review'])$$,
    'C1', 'B08 filtre par statut');

-- B09 : recherche texte
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_search => 'zind')$$,
    'C2', 'B09a recherche dans les réponses');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_search => 'c4')$$,
    'C4', 'B09b recherche par nom du candidat');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_search => 'service public')$$,
    'C1', 'B09c recherche dans une zone de texte');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_search => 'nia%')$$,
    '', 'B09d « % » est un caractère ordinaire, pas un joker');

-- B10 : tri et pagination
select tap.order_is(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'field:experience_years', p_sort_direction => 'desc')$$,
    'C4,C3,C5,C2,C1', 'B10a tri numérique décroissant');
select tap.order_is(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'field:experience_years', p_sort_direction => 'asc')$$,
    'C1,C2,C5,C3,C4', 'B10b tri numérique croissant');
select tap.order_is(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'field:available_from', p_sort_direction => 'asc')$$,
    'C4,C1,C3,C2,C5', 'B10c tri par date, valeurs absentes en dernier');
select tap.order_is(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'field:city', p_sort_direction => 'asc')$$,
    'C4,C1,C3,C5,C2', 'B10d tri textuel');
select tap.order_is(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'field:experience_years', p_sort_direction => 'desc',
        p_limit => 2, p_offset => 2)$$,
    'C5,C2', 'B10e pagination');
select tap.ok(
    (select count(*) = 1 and bool_and(total_count = 5)
     from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_limit => 2, p_offset => 4)),
    'B10f dernière page : 1 ligne, total_count = 5');
select tap.ok(
    (select count(*) = 0 from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_limit => 2, p_offset => 10)),
    'B10g page au-delà du résultat : vide');

-- B15 : un brouillon n'est jamais retourné.
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_scope => 'all')$$,
    'C1,C2,C3,C4,C5', 'B15 le brouillon de C6 n''est jamais retourné');

-- B16 : valeurs hostiles traitées comme des données.
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"city","operator":"contains","value":"x''; drop table public.applications; --"}]')$$,
    '', 'B16a valeur hostile dans un critère : aucun résultat, aucune erreur');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_search => 'x'' or ''1''=''1')$$,
    '', 'B16b recherche hostile : aucun résultat, aucune erreur');
select tap.ok(to_regclass('public.applications') is not null, 'B16c la table des candidatures existe toujours');

reset role;


-- ============================================================
-- B12 : validation des entrées
-- ============================================================

select tap.login('a2000000-0000-0000-0000-000000000002');

select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"inconnu","operator":"eq","value":1}]')$$,
    'B12a champ inconnu');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"diploma_level","operator":"gte","value":"master"}]')$$,
    'B12b opérateur indisponible pour une liste');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":"cinq"}]')$$,
    'B12c valeur de mauvais type');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"experience_years","operator":"between","value":{"min":9,"max":3}}]')$$,
    'B12d intervalle inversé');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"city","operator":"eq","value":"x","extra":1}]')$$,
    'B12e propriété inconnue');
select tap.refused(
    format($$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => %L::jsonb)$$,
        (select jsonb_agg('{"field_key":"city","operator":"eq","value":"x"}'::jsonb)
         from generate_series(1, 21))),
    'B12f plus de 20 critères');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'candidate_snapshot')$$,
    'B12g champ de tri non autorisé');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_sort_field => 'field:inconnu')$$,
    'B12h champ de tri inconnu');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001', p_limit => 0)$$,
    'B12i taille de page nulle');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001', p_limit => 101)$$,
    'B12j taille de page trop grande');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001', p_offset => -1)$$,
    'B12k décalage négatif');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"diploma_level","operator":"eq","value":"bac"}]')$$,
    'B12l valeur absente des options de la liste');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"available_from","operator":"eq","value":"2027-13-45"}]')$$,
    'B12m date invalide');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"city","operator":"in","value":[]}]')$$,
    'B12n liste vide');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_sort_direction => 'sideways')$$,
    'B12o sens de tri invalide');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_scope => 'rien')$$,
    'B12p portée invalide');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_statuses => array['draft'])$$,
    'B12q statut brouillon refusé');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_search => 'a')$$,
    'B12r texte recherché trop court');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_match_mode => 'xor')$$,
    'B12s mode de combinaison invalide');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_filter_id => gen_random_uuid(), p_criteria => '[]')$$,
    'B12t filtre enregistré et critères exclusifs');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001',
        p_filter_id => gen_random_uuid())$$,
    'B12u filtre enregistré inexistant');

reset role;


-- ============================================================
-- B13 : filtres enregistrés et leurs permissions
-- ============================================================

select tap.login('a2000000-0000-0000-0000-000000000002');
select public.admin_save_offer_filter(
    'c1000000-0000-0000-0000-000000000001', 'Profil senior', 'all',
    '[{"field_key":"experience_years","operator":"gte","value":5},
      {"field_key":"diploma_level","operator":"in","value":["master","doctorat"]}]') as filter_id \gset

select tap.refused(
    $$select public.admin_save_offer_filter('c1000000-0000-0000-0000-000000000001',
        ' profil SENIOR ', 'all', '[]')$$,
    'B13a nom de filtre déjà utilisé (insensible à la casse)');
select tap.refused(
    $$select public.admin_save_offer_filter('c1000000-0000-0000-0000-000000000001',
        'Critère faux', 'all', '[{"field_key":"nope","operator":"eq","value":1}]')$$,
    'B13b filtre enregistré avec un critère invalide refusé');
select tap.refused(
    $$insert into public.offer_application_filters (offer_id, name, criteria)
      values ('c1000000-0000-0000-0000-000000000001', 'direct', '[]')$$,
    'B13c écriture directe dans la table des filtres refusée');

select tap.names_are(
    format($$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_filter_id => %L)$$, :'filter_id'),
    'C2,C3,C4', 'B13d recherche avec un filtre enregistré');

-- Un filtre d'une autre offre ne s'applique pas.
select tap.refused(
    format($$select * from public.search_applications(
        'c2000000-0000-0000-0000-000000000002', p_filter_id => %L)$$, :'filter_id'),
    'B13e filtre d''une autre offre refusé');

-- Mise à jour.
select public.admin_save_offer_filter(
    'c1000000-0000-0000-0000-000000000001', 'Profil senior', 'any',
    '[{"field_key":"experience_years","operator":"gte","value":10}]',
    :'filter_id'::uuid);
select tap.names_are(
    format($$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_filter_id => %L)$$, :'filter_id'),
    'C4', 'B13f mise à jour d''un filtre');
reset role;

-- Attribution de C1 et C3 à l'évaluateur 1.
select tap.login('a2000000-0000-0000-0000-000000000002');
select public.admin_assign_application(a.id, 'a3000000-0000-0000-0000-000000000003', 'evaluator')
from public.applications a
where a.candidate_id in ('b1000000-0000-0000-0000-000000000001',
                         'b3000000-0000-0000-0000-000000000003');
reset role;

-- Évaluateur 1 : lecture des filtres oui, gestion non.
select tap.login('a3000000-0000-0000-0000-000000000003');
select tap.ok((select count(*) = 1 from public.offer_application_filters
                where offer_id = 'c1000000-0000-0000-0000-000000000001'),
    'B13g évaluateur avec dossiers sur l''offre : lit les filtres');
select tap.refused(
    $$select public.admin_save_offer_filter('c1000000-0000-0000-0000-000000000001',
        'Intrus', 'all', '[]')$$,
    'B13h évaluateur : création de filtre refusée');
select tap.refused(
    format($$select public.admin_delete_offer_filter(%L)$$, :'filter_id'),
    'B13i évaluateur : suppression de filtre refusée');
reset role;

-- Évaluateur 2 (aucun dossier) et candidat : aucune lecture.
select tap.login('a4000000-0000-0000-0000-000000000004');
select tap.ok((select count(*) = 0 from public.offer_application_filters
                where offer_id = 'c1000000-0000-0000-0000-000000000001'),
    'B13j évaluateur sans dossier : filtres invisibles');
reset role;
select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.ok((select count(*) = 0 from public.offer_application_filters
                where offer_id = 'c1000000-0000-0000-0000-000000000001'),
    'B13k candidat : filtres invisibles');
reset role;


-- ============================================================
-- B11 : permissions sur les résultats
-- ============================================================

select tap.login('a3000000-0000-0000-0000-000000000003');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001')$$,
    'C1,C3', 'B11a évaluateur : uniquement ses dossiers attribués');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001',
        p_criteria => '[{"field_key":"experience_years","operator":"gte","value":5}]')$$,
    'C3', 'B11b évaluateur : le filtre ne révèle pas les dossiers non attribués');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_search => 'zind')$$,
    '', 'B11c évaluateur : la recherche ne révèle pas les dossiers non attribués');
select tap.ok(
    (select coalesce(max(total_count), 0) = 2 from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_scope => 'all')),
    'B11d évaluateur : le total ne révèle pas les dossiers non attribués');
reset role;

select tap.login('a4000000-0000-0000-0000-000000000004');
select tap.names_are(
    $$select candidate_first_name from public.search_applications(
        'c1000000-0000-0000-0000-000000000001', p_scope => 'all')$$,
    '', 'B11e évaluateur sans attribution : aucun résultat');
reset role;

select tap.login('b1000000-0000-0000-0000-000000000001');
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001')$$,
    'B11f candidat : recherche refusée');
reset role;

set local role anon;
select tap.refused(
    $$select * from public.search_applications('c1000000-0000-0000-0000-000000000001')$$,
    'B11g anonyme : recherche refusée');
reset role;

-- ============================================================
-- B14 : la recherche ne décide rien, et les filtres sont journalisés
-- ============================================================

select tap.ok(
    not exists (
        select 1
        from public.applications as a
        inner join before_status as b on b.id = a.id
        where a.status <> b.status
          and a.candidate_id <> 'b1000000-0000-0000-0000-000000000001'
    )
    and (select status from public.applications
         where candidate_id = 'b1000000-0000-0000-0000-000000000001') = 'under_review',
    'B14a aucun statut modifié par les recherches (seul le changement manuel de C1)');

select tap.ok(
    (select count(*) = 1 from public.application_status_history
        where new_status = 'under_review')
    and (select decisions = (select count(*) from public.application_decisions)
         from before_counts),
    'B14b seul le changement manuel est historisé ; aucune décision créée');

select tap.login('a2000000-0000-0000-0000-000000000002');
select public.admin_delete_offer_filter(:'filter_id'::uuid);
reset role;

select tap.ok(
    (select count(*) = 1 from public.audit_logs where action = 'offer.filter_created')
    and (select count(*) = 1 from public.audit_logs where action = 'offer.filter_updated')
    and (select count(*) = 1 from public.audit_logs where action = 'offer.filter_deleted'),
    'B14c création, mise à jour et suppression de filtre journalisées');

rollback;

\echo 'TOUS LES TESTS DU MODULE B SONT PASSÉS'
