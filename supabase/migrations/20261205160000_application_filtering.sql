
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 014 : Moteur de filtrage des candidatures (module B)
--
-- Le filtrage est un OUTIL D'AIDE À L'INSTRUCTION :
--   * il ne modifie jamais un statut ni une candidature ;
--   * il ne rejette et ne retient jamais un candidat ;
--   * il retourne, pour chaque dossier visible de l'appelant, s'il
--     correspond aux critères et le détail critère par critère.
--
-- Contrôle d'accès : la fonction de recherche s'exécute avec les
-- droits de l'appelant (SECURITY INVOKER). Les politiques RLS des
-- tables applications et application_answers déterminent donc seules
-- les dossiers visibles : administrateur (tous), évaluateur ou
-- observateur (dossiers attribués et actifs uniquement).
--
-- Champs filtrables : les champs actifs du formulaire de l'offre.
-- Aucune requête SQL dynamique : les critères sont des données.
-- ============================================================

begin;


-- ============================================================
-- 1. FONCTIONS UTILITAIRES DE CONVERSION SÛRE
-- ============================================================

create or replace function private.try_date(p_text text)
returns date
language plpgsql
immutable
set search_path = ''
as $function$
begin
    if p_text is null or p_text !~ '^\d{4}-\d{2}-\d{2}$' then
        return null;
    end if;

    return p_text::date;
exception
    when others then
        return null;
end;
$function$;

revoke all on function private.try_date(text) from public, anon;
grant execute on function private.try_date(text) to authenticated;


-- ============================================================
-- 2. ÉVALUATION D'UN CRITÈRE SUR UNE RÉPONSE
-- ============================================================

-- Opérateurs :
--   eq        égalité (texte : insensible à la casse et aux espaces
--             de bord ; liste : valeur exacte ; nombre et date : valeur)
--   in        choix parmi une liste de valeurs
--   contains  correspondance partielle insensible à la casse
--   gte       seuil minimal (nombre ou date, borne incluse)
--   lte       seuil maximal (nombre ou date, borne incluse)
--   between   intervalle {min?, max?} (nombre ou date, bornes incluses)
--
-- Une réponse absente ne correspond jamais (résultat faux).
create or replace function private.criterion_matches(
    p_answer jsonb,
    p_field_type text,
    p_operator text,
    p_value jsonb
)
returns boolean
language plpgsql
immutable
set search_path = ''
as $function$
declare
    v_num numeric;
    v_date date;
    v_text text;
    v_min_num numeric;
    v_max_num numeric;
    v_min_date date;
    v_max_date date;
begin
    if p_answer is null or p_answer = 'null'::jsonb then
        return false;
    end if;

    case p_field_type

        when 'number' then

            if pg_catalog.jsonb_typeof(p_answer) <> 'number' then
                return false;
            end if;

            v_num := (p_answer #>> '{}')::numeric;

            case p_operator
                when 'eq' then
                    return v_num = (p_value #>> '{}')::numeric;
                when 'gte' then
                    return v_num >= (p_value #>> '{}')::numeric;
                when 'lte' then
                    return v_num <= (p_value #>> '{}')::numeric;
                when 'between' then
                    v_min_num := (p_value ->> 'min')::numeric;
                    v_max_num := (p_value ->> 'max')::numeric;
                    return (v_min_num is null or v_num >= v_min_num)
                       and (v_max_num is null or v_num <= v_max_num);
                else
                    return false;
            end case;

        when 'date' then

            if pg_catalog.jsonb_typeof(p_answer) <> 'string' then
                return false;
            end if;

            v_date := private.try_date(p_answer #>> '{}');

            if v_date is null then
                return false;
            end if;

            case p_operator
                when 'eq' then
                    return v_date = private.try_date(p_value #>> '{}');
                when 'gte' then
                    return v_date >= private.try_date(p_value #>> '{}');
                when 'lte' then
                    return v_date <= private.try_date(p_value #>> '{}');
                when 'between' then
                    v_min_date := private.try_date(p_value ->> 'min');
                    v_max_date := private.try_date(p_value ->> 'max');
                    return (v_min_date is null or v_date >= v_min_date)
                       and (v_max_date is null or v_date <= v_max_date);
                else
                    return false;
            end case;

        when 'select', 'radio' then

            if pg_catalog.jsonb_typeof(p_answer) <> 'string' then
                return false;
            end if;

            case p_operator
                when 'eq' then
                    return p_answer = p_value;
                when 'in' then
                    return p_value @> pg_catalog.jsonb_build_array(p_answer);
                else
                    return false;
            end case;

        when 'text', 'textarea' then

            if pg_catalog.jsonb_typeof(p_answer) <> 'string' then
                return false;
            end if;

            v_text := pg_catalog.lower(pg_catalog.btrim(p_answer #>> '{}'));

            case p_operator
                when 'eq' then
                    return v_text = pg_catalog.lower(
                        pg_catalog.btrim(p_value #>> '{}')
                    );
                when 'contains' then
                    return pg_catalog.strpos(
                        v_text,
                        pg_catalog.lower(pg_catalog.btrim(p_value #>> '{}'))
                    ) > 0;
                when 'in' then
                    return exists (
                        select 1
                        from pg_catalog.jsonb_array_elements_text(p_value) as e(item)
                        where pg_catalog.lower(pg_catalog.btrim(e.item)) = v_text
                    );
                else
                    return false;
            end case;

        else
            return false;

    end case;
end;
$function$;

revoke all on function private.criterion_matches(jsonb, text, text, jsonb)
    from public, anon;
grant execute on function private.criterion_matches(jsonb, text, text, jsonb)
    to authenticated;


-- ============================================================
-- 3. VALIDATION DES CRITÈRES D'UNE OFFRE
-- ============================================================

-- Retourne la liste normalisée des critères ou lève une exception
-- en français décrivant la première anomalie.
create or replace function private.validate_filter_criteria(
    p_offer_id uuid,
    p_criteria jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
    v_item jsonb;
    v_index integer := 0;
    v_key text;
    v_operator text;
    v_value jsonb;
    v_type text;
    v_options jsonb;
    v_normalized jsonb := '[]'::jsonb;
    v_elem jsonb;
    v_min jsonb;
    v_max jsonb;
    v_scalar_ok boolean;
begin
    if p_criteria is null then
        return '[]'::jsonb;
    end if;

    if pg_catalog.jsonb_typeof(p_criteria) <> 'array' then
        raise exception 'Les critères doivent former une liste.';
    end if;

    if pg_catalog.jsonb_array_length(p_criteria) > 20 then
        raise exception 'Un filtre ne peut pas comporter plus de 20 critères.';
    end if;

    for v_item in
        select e.value
        from pg_catalog.jsonb_array_elements(p_criteria) as e(value)
    loop
        v_index := v_index + 1;

        if pg_catalog.jsonb_typeof(v_item) <> 'object' then
            raise exception 'Critère % : objet attendu.', v_index;
        end if;

        if exists (
            select 1
            from pg_catalog.jsonb_object_keys(v_item) as k(name)
            where k.name not in ('field_key', 'operator', 'value')
        ) then
            raise exception 'Critère % : propriété inconnue.', v_index;
        end if;

        if pg_catalog.jsonb_typeof(v_item -> 'field_key') is distinct from 'string'
           or pg_catalog.jsonb_typeof(v_item -> 'operator') is distinct from 'string'
           or not (v_item ? 'value') then
            raise exception
                'Critère % : field_key, operator et value sont obligatoires.', v_index;
        end if;

        v_key := v_item ->> 'field_key';
        v_operator := v_item ->> 'operator';
        v_value := v_item -> 'value';

        select f.field_type, f.options
        into v_type, v_options
        from public.offer_form_fields as f
        where f.offer_id = p_offer_id
          and f.field_key = v_key
          and f.is_active = true;

        if not found then
            raise exception
                'Critère % : le champ « % » n''existe pas ou n''est plus actif pour cette offre.',
                v_index, v_key;
        end if;

        if not (
            (v_type in ('text', 'textarea')
                and v_operator in ('eq', 'contains', 'in'))
            or (v_type in ('number', 'date')
                and v_operator in ('eq', 'gte', 'lte', 'between'))
            or (v_type in ('select', 'radio')
                and v_operator in ('eq', 'in'))
        ) then
            raise exception
                'Critère % : l''opérateur « % » n''est pas disponible pour un champ de type « % ».',
                v_index, v_operator, v_type;
        end if;

        -- ----- Valeurs scalaires -----
        if v_operator in ('eq', 'gte', 'lte', 'contains') then

            v_scalar_ok := case v_type
                when 'number' then
                    pg_catalog.jsonb_typeof(v_value) = 'number'
                when 'date' then
                    pg_catalog.jsonb_typeof(v_value) = 'string'
                    and private.try_date(v_value #>> '{}') is not null
                when 'select' then
                    pg_catalog.jsonb_typeof(v_value) = 'string'
                    and v_options @> pg_catalog.jsonb_build_array(v_value)
                when 'radio' then
                    pg_catalog.jsonb_typeof(v_value) = 'string'
                    and v_options @> pg_catalog.jsonb_build_array(v_value)
                else
                    pg_catalog.jsonb_typeof(v_value) = 'string'
                    and pg_catalog.char_length(pg_catalog.btrim(v_value #>> '{}'))
                        between 1 and 200
            end;

            if not coalesce(v_scalar_ok, false) then
                raise exception
                    'Critère % : valeur invalide pour le champ « % » (type %).',
                    v_index, v_key, v_type;
            end if;

        -- ----- Liste de valeurs -----
        elsif v_operator = 'in' then

            if pg_catalog.jsonb_typeof(v_value) <> 'array'
               or pg_catalog.jsonb_array_length(v_value) not between 1 and 50 then
                raise exception
                    'Critère % : une liste de 1 à 50 valeurs est attendue.', v_index;
            end if;

            for v_elem in
                select e.value
                from pg_catalog.jsonb_array_elements(v_value) as e(value)
            loop
                if pg_catalog.jsonb_typeof(v_elem) <> 'string'
                   or pg_catalog.char_length(pg_catalog.btrim(v_elem #>> '{}'))
                      not between 1 and 200
                   or (
                       v_type in ('select', 'radio')
                       and not (v_options @> pg_catalog.jsonb_build_array(v_elem))
                   ) then
                    raise exception
                        'Critère % : valeur de liste invalide pour le champ « % ».',
                        v_index, v_key;
                end if;
            end loop;

        -- ----- Intervalle -----
        else

            if pg_catalog.jsonb_typeof(v_value) <> 'object'
               or exists (
                   select 1
                   from pg_catalog.jsonb_object_keys(v_value) as k(name)
                   where k.name not in ('min', 'max')
               )
               or not (v_value ? 'min' or v_value ? 'max') then
                raise exception
                    'Critère % : un intervalle {"min": ..., "max": ...} est attendu (au moins une borne).',
                    v_index;
            end if;

            v_min := v_value -> 'min';
            v_max := v_value -> 'max';

            if (v_value ? 'min' and not (
                    case v_type
                        when 'number' then pg_catalog.jsonb_typeof(v_min) = 'number'
                        else pg_catalog.jsonb_typeof(v_min) = 'string'
                             and private.try_date(v_min #>> '{}') is not null
                    end))
               or (v_value ? 'max' and not (
                    case v_type
                        when 'number' then pg_catalog.jsonb_typeof(v_max) = 'number'
                        else pg_catalog.jsonb_typeof(v_max) = 'string'
                             and private.try_date(v_max #>> '{}') is not null
                    end)) then
                raise exception
                    'Critère % : bornes invalides pour le champ « % » (type %).',
                    v_index, v_key, v_type;
            end if;

            if v_value ? 'min' and v_value ? 'max' then
                if (
                    case v_type
                        when 'number' then
                            (v_min #>> '{}')::numeric > (v_max #>> '{}')::numeric
                        else
                            private.try_date(v_min #>> '{}')
                            > private.try_date(v_max #>> '{}')
                    end
                ) then
                    raise exception
                        'Critère % : la borne minimale dépasse la borne maximale.',
                        v_index;
                end if;
            end if;

        end if;

        v_normalized := v_normalized || pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'field_key', v_key,
                'operator', v_operator,
                'value', v_value
            )
        );
    end loop;

    return v_normalized;
end;
$function$;

revoke all on function private.validate_filter_criteria(uuid, jsonb)
    from public, anon;
grant execute on function private.validate_filter_criteria(uuid, jsonb)
    to authenticated;


-- ============================================================
-- 4. FILTRES ENREGISTRÉS PAR OFFRE
-- ============================================================

create table public.offer_application_filters (
    id uuid primary key default gen_random_uuid(),

    offer_id uuid not null
        references public.recruitment_offers(id) on delete cascade,

    name text not null,

    -- all : tous les critères doivent correspondre ;
    -- any : au moins un critère doit correspondre.
    match_mode text not null default 'all',

    criteria jsonb not null default '[]'::jsonb,

    created_by uuid
        references auth.users(id) on delete set null,
    updated_by uuid
        references auth.users(id) on delete set null,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint offer_application_filters_name_check
        check (char_length(btrim(name)) between 2 and 100),

    constraint offer_application_filters_mode_check
        check (match_mode in ('all', 'any')),

    constraint offer_application_filters_criteria_check
        check (
            jsonb_typeof(criteria) = 'array'
            and jsonb_array_length(criteria) <= 20
        )
);

create unique index offer_application_filters_name_uidx
    on public.offer_application_filters (offer_id, lower(btrim(name)));

create trigger offer_application_filters_updated_at
before update on public.offer_application_filters
for each row
execute function private.set_updated_at();

alter table public.offer_application_filters enable row level security;

revoke all on public.offer_application_filters from anon, authenticated;

grant select on public.offer_application_filters to authenticated;

-- Lecture : gestionnaires d'offres, administrateurs ayant accès à tous
-- les dossiers, ou agents ayant au moins un dossier actif sur l'offre
-- (la sous-requête applique les politiques RLS de l'appelant).
-- Aucune écriture directe : voir admin_save_offer_filter.
create policy offer_application_filters_read
on public.offer_application_filters
for select
to authenticated
using (
    (select private.has_permission('offers.manage'))
    or (select private.has_permission('applications.read.all'))
    or (
        (select private.has_permission('applications.read.assigned'))
        and exists (
            select 1
            from public.applications as a
            where a.offer_id = offer_application_filters.offer_id
        )
    )
);


-- ============================================================
-- 5. ENREGISTRER / SUPPRIMER UN FILTRE
-- ============================================================

create or replace function public.admin_save_offer_filter(
    p_offer_id uuid,
    p_name text,
    p_match_mode text,
    p_criteria jsonb,
    p_filter_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_name text;
    v_mode text;
    v_criteria jsonb;
    v_id uuid;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('offers.manage')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à gérer les filtres.';
    end if;

    if p_offer_id is null or not exists (
        select 1 from public.recruitment_offers as o where o.id = p_offer_id
    ) then
        raise exception 'Offre introuvable.';
    end if;

    v_name := pg_catalog.btrim(p_name);

    if v_name is null or pg_catalog.char_length(v_name) not between 2 and 100 then
        raise exception 'Le nom du filtre doit comporter de 2 à 100 caractères.';
    end if;

    v_mode := coalesce(pg_catalog.btrim(p_match_mode), 'all');

    if v_mode not in ('all', 'any') then
        raise exception 'Le mode de combinaison doit valoir « all » ou « any ».';
    end if;

    v_criteria := private.validate_filter_criteria(p_offer_id, p_criteria);

    if p_filter_id is null then

        if (
            select count(*)
            from public.offer_application_filters as f
            where f.offer_id = p_offer_id
        ) >= 50 then
            raise exception 'Une offre ne peut pas avoir plus de 50 filtres.';
        end if;

        begin
            insert into public.offer_application_filters (
                offer_id, name, match_mode, criteria, created_by, updated_by
            )
            values (
                p_offer_id, v_name, v_mode, v_criteria, v_actor_id, v_actor_id
            )
            returning id into v_id;
        exception
            when unique_violation then
                raise exception
                    'Un filtre portant ce nom existe déjà pour cette offre.';
        end;

    else

        begin
            update public.offer_application_filters
            set
                name = v_name,
                match_mode = v_mode,
                criteria = v_criteria,
                updated_by = v_actor_id
            where id = p_filter_id
              and offer_id = p_offer_id
            returning id into v_id;
        exception
            when unique_violation then
                raise exception
                    'Un filtre portant ce nom existe déjà pour cette offre.';
        end;

        if v_id is null then
            raise exception 'Filtre introuvable pour cette offre.';
        end if;

    end if;

    perform private.write_audit_log(
        case when p_filter_id is null
             then 'offer.filter_created'
             else 'offer.filter_updated'
        end,
        'offer_filter',
        v_id,
        pg_catalog.jsonb_build_object(
            'offer_id', p_offer_id,
            'name', v_name,
            'match_mode', v_mode,
            'criteria_count', pg_catalog.jsonb_array_length(v_criteria)
        )
    );

    return v_id;
end;
$function$;

revoke all on function public.admin_save_offer_filter(uuid, text, text, jsonb, uuid)
    from public, anon, authenticated;

grant execute on function public.admin_save_offer_filter(uuid, text, text, jsonb, uuid)
    to authenticated;


create or replace function public.admin_delete_offer_filter(
    p_filter_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_offer_id uuid;
    v_name text;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('offers.manage')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à gérer les filtres.';
    end if;

    delete from public.offer_application_filters
    where id = p_filter_id
    returning offer_id, name into v_offer_id, v_name;

    if not found then
        raise exception 'Filtre introuvable.';
    end if;

    perform private.write_audit_log(
        'offer.filter_deleted',
        'offer_filter',
        p_filter_id,
        pg_catalog.jsonb_build_object(
            'offer_id', v_offer_id,
            'name', v_name
        )
    );
end;
$function$;

revoke all on function public.admin_delete_offer_filter(uuid)
    from public, anon, authenticated;

grant execute on function public.admin_delete_offer_filter(uuid)
    to authenticated;


-- ============================================================
-- 6. RECHERCHE ET FILTRAGE DES CANDIDATURES
-- ============================================================

-- SECURITY INVOKER : les politiques RLS de l'appelant s'appliquent.
-- Les brouillons ne sont jamais retournés.
--
-- Paramètres
--   p_filter_id       filtre enregistré (exclusif avec p_criteria)
--   p_criteria        critères ad hoc (liste d'objets, voir validation)
--   p_match_mode      all | any (critères ad hoc uniquement)
--   p_scope           matching (défaut) | non_matching | all
--   p_statuses        restreint à ces statuts (hors brouillon)
--   p_search          texte (2 à 100 caractères) cherché dans le nom du
--                     candidat et dans les réponses texte, zone de texte
--                     et listes
--   p_sort_field      submitted_at | status | last_name | first_name |
--                     field:<clé d'un champ actif>
--   p_sort_direction  asc | desc
--   p_limit           1 à 100
create or replace function public.search_applications(
    p_offer_id uuid,
    p_filter_id uuid default null,
    p_criteria jsonb default null,
    p_match_mode text default 'all',
    p_scope text default 'matching',
    p_statuses text[] default null,
    p_search text default null,
    p_sort_field text default 'submitted_at',
    p_sort_direction text default 'desc',
    p_limit integer default 25,
    p_offset integer default 0
)
returns table (
    application_id uuid,
    status text,
    submitted_at timestamptz,
    candidate_first_name text,
    candidate_last_name text,
    matches_filter boolean,
    criteria_results jsonb,
    total_count bigint
)
language plpgsql
stable
set search_path = ''
as $function$
#variable_conflict use_column
declare
    v_criteria jsonb;
    v_mode text;
    v_scope text;
    v_search text;
    v_sort_key text;
    v_sort_type text;
    v_dir text;
    v_limit integer;
    v_offset integer;
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (
        (select private.has_permission('applications.read.all'))
        or (select private.has_permission('applications.read.assigned'))
    ) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à consulter les candidatures.';
    end if;

    if p_offer_id is null then
        raise exception 'Offre obligatoire.';
    end if;

    -- Un appelant qui ne gère pas les offres et n'a aucun dossier visible
    -- sur cette offre reçoit un résultat vide, sans validation des critères :
    -- cela évite de révéler la structure du formulaire d'une offre dont il
    -- n'a pas la charge.
    if not (
        (select private.has_permission('offers.manage'))
        or exists (
            select 1
            from public.applications as visible
            where visible.offer_id = p_offer_id
        )
    ) then
        return;
    end if;

    -- ----- Critères -----
    if p_filter_id is not null and p_criteria is not null then
        raise exception
            'Indiquez soit un filtre enregistré, soit des critères, pas les deux.';
    end if;

    if p_filter_id is not null then

        select f.criteria, f.match_mode
        into v_criteria, v_mode
        from public.offer_application_filters as f
        where f.id = p_filter_id
          and f.offer_id = p_offer_id;

        if not found then
            raise exception 'Filtre introuvable pour cette offre.';
        end if;

    else

        v_mode := coalesce(pg_catalog.btrim(p_match_mode), 'all');

        if v_mode not in ('all', 'any') then
            raise exception
                'Le mode de combinaison doit valoir « all » ou « any ».';
        end if;

        v_criteria := private.validate_filter_criteria(p_offer_id, p_criteria);

    end if;

    -- ----- Portée -----
    v_scope := coalesce(pg_catalog.btrim(p_scope), 'matching');

    if v_scope not in ('matching', 'non_matching', 'all') then
        raise exception
            'La portée doit valoir « matching », « non_matching » ou « all ».';
    end if;

    -- ----- Statuts -----
    if p_statuses is not null and (
        pg_catalog.cardinality(p_statuses) = 0
        or exists (
            select 1
            from pg_catalog.unnest(p_statuses) as s(code)
            where s.code is null
               or s.code not in (
                    'submitted', 'under_review', 'shortlisted',
                    'waitlisted', 'accepted', 'rejected'
               )
        )
    ) then
        raise exception 'Liste de statuts invalide.';
    end if;

    -- ----- Recherche texte -----
    v_search := pg_catalog.lower(pg_catalog.btrim(p_search));

    if v_search is not null and v_search <> ''
       and pg_catalog.char_length(v_search) not between 2 and 100 then
        raise exception
            'Le texte recherché doit comporter de 2 à 100 caractères.';
    end if;

    if v_search = '' then
        v_search := null;
    end if;

    -- ----- Tri -----
    v_dir := pg_catalog.lower(coalesce(pg_catalog.btrim(p_sort_direction), 'desc'));

    if v_dir not in ('asc', 'desc') then
        raise exception 'Le sens du tri doit valoir « asc » ou « desc ».';
    end if;

    v_sort_key := null;
    v_sort_type := null;

    if p_sort_field is null or p_sort_field in
       ('submitted_at', 'status', 'last_name', 'first_name') then

        null;

    elsif p_sort_field like 'field:%' then

        select f.field_key, f.field_type
        into v_sort_key, v_sort_type
        from public.offer_form_fields as f
        where f.offer_id = p_offer_id
          and f.field_key = pg_catalog.substr(p_sort_field, 7)
          and f.is_active = true;

        if not found then
            raise exception 'Champ de tri inconnu ou inactif.';
        end if;

    else
        raise exception 'Champ de tri non autorisé.';
    end if;

    -- ----- Pagination -----
    v_limit := coalesce(p_limit, 25);
    v_offset := coalesce(p_offset, 0);

    if v_limit not between 1 and 100 then
        raise exception 'La taille de page doit être comprise entre 1 et 100.';
    end if;

    if v_offset < 0 then
        raise exception 'Le décalage ne peut pas être négatif.';
    end if;

    return query
    with crit as (
        select
            t.ordinality as ord,
            t.c ->> 'field_key' as field_key,
            t.c ->> 'operator' as operator,
            t.c -> 'value' as value,
            f.field_type
        from pg_catalog.jsonb_array_elements(v_criteria)
            with ordinality as t(c, ordinality)
        inner join public.offer_form_fields as f
            on f.offer_id = p_offer_id
           and f.field_key = t.c ->> 'field_key'
           and f.is_active = true
    ),
    base as (
        select
            a.id,
            a.status,
            a.submitted_at,
            a.candidate_snapshot ->> 'first_name' as first_name,
            a.candidate_snapshot ->> 'last_name' as last_name
        from public.applications as a
        where a.offer_id = p_offer_id
          and a.status <> 'draft'
          and (p_statuses is null or a.status = any (p_statuses))
          and (
              v_search is null
              or pg_catalog.strpos(
                     pg_catalog.lower(coalesce(a.candidate_snapshot ->> 'first_name', '')),
                     v_search) > 0
              or pg_catalog.strpos(
                     pg_catalog.lower(coalesce(a.candidate_snapshot ->> 'last_name', '')),
                     v_search) > 0
              or exists (
                  select 1
                  from public.application_answers as sa
                  inner join public.offer_form_fields as sf
                      on sf.offer_id = a.offer_id
                     and sf.field_key = sa.field_key
                     and sf.is_active = true
                     and sf.field_type in ('text', 'textarea', 'select', 'radio')
                  where sa.application_id = a.id
                    and pg_catalog.jsonb_typeof(sa.answer) = 'string'
                    and pg_catalog.strpos(
                            pg_catalog.lower(sa.answer #>> '{}'),
                            v_search) > 0
              )
          )
    ),
    evaluated as (
        select
            b.id,
            b.status,
            b.submitted_at,
            b.first_name,
            b.last_name,
            case
                when count(c.ord) = 0 then true
                when v_mode = 'all' then bool_and(m.ok)
                else bool_or(m.ok)
            end as matched,
            coalesce(
                pg_catalog.jsonb_agg(
                    pg_catalog.jsonb_build_object(
                        'field_key', c.field_key,
                        'operator', c.operator,
                        'matched', m.ok
                    )
                    order by c.ord
                ) filter (where c.ord is not null),
                '[]'::jsonb
            ) as results
        from base as b
        left join crit as c
            on true
        left join public.application_answers as ans
            on ans.application_id = b.id
           and ans.field_key = c.field_key
        left join lateral (
            select coalesce(
                private.criterion_matches(
                    ans.answer, c.field_type, c.operator, c.value
                ),
                false
            ) as ok
        ) as m
            on c.ord is not null
        group by b.id, b.status, b.submitted_at, b.first_name, b.last_name
    ),
    scoped as (
        select e.*
        from evaluated as e
        where v_scope = 'all'
           or (v_scope = 'matching' and e.matched)
           or (v_scope = 'non_matching' and not e.matched)
    ),
    sortable as (
        select
            s.*,
            case when v_sort_type = 'number'
                 then (sv.answer #>> '{}')::numeric end as sort_num,
            case when v_sort_type = 'date'
                 then private.try_date(sv.answer #>> '{}') end as sort_date,
            case when v_sort_type in ('text', 'textarea', 'select', 'radio')
                 then pg_catalog.lower(sv.answer #>> '{}') end as sort_text
        from scoped as s
        left join public.application_answers as sv
            on v_sort_key is not null
           and sv.application_id = s.id
           and sv.field_key = v_sort_key
           and (v_sort_type <> 'number'
                or pg_catalog.jsonb_typeof(sv.answer) = 'number')
    )
    select
        z.id,
        z.status,
        z.submitted_at,
        z.first_name,
        z.last_name,
        z.matched,
        z.results,
        pg_catalog.count(*) over ()
    from sortable as z
    order by
        case when p_sort_field = 'status' and v_dir = 'asc' then z.status end asc,
        case when p_sort_field = 'status' and v_dir = 'desc' then z.status end desc,
        case when p_sort_field = 'last_name' and v_dir = 'asc'
             then pg_catalog.lower(z.last_name) end asc nulls last,
        case when p_sort_field = 'last_name' and v_dir = 'desc'
             then pg_catalog.lower(z.last_name) end desc nulls last,
        case when p_sort_field = 'first_name' and v_dir = 'asc'
             then pg_catalog.lower(z.first_name) end asc nulls last,
        case when p_sort_field = 'first_name' and v_dir = 'desc'
             then pg_catalog.lower(z.first_name) end desc nulls last,
        case when v_sort_type = 'number' and v_dir = 'asc' then z.sort_num end asc nulls last,
        case when v_sort_type = 'number' and v_dir = 'desc' then z.sort_num end desc nulls last,
        case when v_sort_type = 'date' and v_dir = 'asc' then z.sort_date end asc nulls last,
        case when v_sort_type = 'date' and v_dir = 'desc' then z.sort_date end desc nulls last,
        case when v_sort_type in ('text', 'textarea', 'select', 'radio')
                  and v_dir = 'asc' then z.sort_text end asc nulls last,
        case when v_sort_type in ('text', 'textarea', 'select', 'radio')
                  and v_dir = 'desc' then z.sort_text end desc nulls last,
        case when v_dir = 'asc' then z.submitted_at end asc,
        case when v_dir = 'desc' then z.submitted_at end desc,
        z.id
    limit v_limit
    offset v_offset;
end;
$function$;

revoke all on function public.search_applications(
    uuid, uuid, jsonb, text, text, text[], text, text, text, integer, integer
) from public, anon, authenticated;

grant execute on function public.search_applications(
    uuid, uuid, jsonb, text, text, text[], text, text, text, integer, integer
) to authenticated;


-- ============================================================
-- FIN DE LA MIGRATION 014
-- ============================================================

commit;
