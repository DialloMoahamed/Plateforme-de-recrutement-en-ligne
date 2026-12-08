-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 018 : Module K — authentification et récupération
--
-- Contenu :
--   1. Unicité de l'e-mail et du téléphone sur public.profiles
--      (défense en profondeur ; auth.users reste la source).
--   2. Limitation des tentatives côté application (connexion,
--      récupération, contrôle de coordonnées) — service_role seul.
--   3. Contrôle « e-mail / téléphone déjà utilisé » (REC-03).
--   4. État du compte de l'appelant (vérifications, niveau MFA).
--   5. Politique MFA par rôle, DÉSACTIVÉE par défaut (décision D13
--      ouverte) et appliquée par has_permission lorsqu'elle est activée.
--
-- Hypothèses provisoires (voir docs/DECISIONS_CLIENT.md, D24 à D27) :
--   - seuils de limitation de tentatives ;
--   - aucune adresse e-mail ou téléphone en clair dans la table des
--     tentatives : l'API fournit des empreintes HMAC.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 1. UNICITÉ DES COORDONNÉES SUR LES PROFILS
-- ------------------------------------------------------------

do $check$
begin
    if exists (
        select 1 from public.profiles
        where email is not null
        group by pg_catalog.lower(email)
        having count(*) > 1
    ) then
        raise exception using
            message = 'Migration 018 impossible : des e-mails en double existent dans public.profiles. Résolvez les doublons avant de relancer.';
    end if;

    if exists (
        select 1 from public.profiles
        where phone is not null and phone <> ''
        group by phone
        having count(*) > 1
    ) then
        raise exception using
            message = 'Migration 018 impossible : des téléphones en double existent dans public.profiles. Résolvez les doublons avant de relancer.';
    end if;
end;
$check$;

create unique index profiles_email_unique_idx
    on public.profiles (pg_catalog.lower(email))
    where email is not null;

create unique index profiles_phone_unique_idx
    on public.profiles (phone)
    where phone is not null and phone <> '';


-- ------------------------------------------------------------
-- 2. LIMITATION DES TENTATIVES
-- ------------------------------------------------------------

-- Une ligne par tentative. subject_hash et ip_hash sont des empreintes
-- calculées par l'API (HMAC) : ni e-mail, ni téléphone, ni IP en clair.

create table public.auth_attempts (
    id bigint generated always as identity primary key,
    scope text not null,
    subject_hash text not null,
    ip_hash text not null,
    created_at timestamptz not null default now(),

    constraint auth_attempts_scope_check
        check (scope in ('login', 'recovery', 'contact_check')),
    constraint auth_attempts_subject_check
        check (char_length(subject_hash) between 8 and 128),
    constraint auth_attempts_ip_check
        check (char_length(ip_hash) between 8 and 128)
);

create index auth_attempts_subject_idx
    on public.auth_attempts (scope, subject_hash, created_at desc);

create index auth_attempts_ip_idx
    on public.auth_attempts (scope, ip_hash, created_at desc);

alter table public.auth_attempts enable row level security;

-- Aucune politique : ni anon ni authenticated n'accède à la table.
revoke all on public.auth_attempts from public, anon, authenticated;
grant select, insert, delete on public.auth_attempts to service_role;


-- Seuils provisoires (D26) :
--   login          : 5 tentatives / 15 min par compte ; 30 / 15 min par IP
--   recovery       : 3 demandes / 60 min par compte ; 10 / 60 min par IP
--   contact_check  : 10 contrôles / 10 min par IP
-- Les tentatives bloquées sont aussi comptées (un attaquant qui insiste
-- prolonge son propre blocage seulement dans la fenêtre glissante).

create or replace function public.auth_throttle_begin(
    p_scope text,
    p_subject_hash text,
    p_ip_hash text
)
returns table (allowed boolean, retry_after_seconds integer)
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_subject_limit integer;
    v_ip_limit integer;
    v_window interval;
    v_subject_count integer;
    v_ip_count integer;
    v_oldest timestamptz;
begin
    if p_scope = 'login' then
        v_subject_limit := 5;  v_ip_limit := 30; v_window := interval '15 minutes';
    elsif p_scope = 'recovery' then
        v_subject_limit := 3;  v_ip_limit := 10; v_window := interval '60 minutes';
    elsif p_scope = 'contact_check' then
        -- Pas de limite par sujet : seule l'IP est limitée.
        v_subject_limit := 2147483647; v_ip_limit := 10;
        v_window := interval '10 minutes';
    else
        raise exception using errcode = '22023',
            message = 'Portée de limitation inconnue.';
    end if;

    -- Sérialise les tentatives concurrentes sur le même compte et la
    -- même IP : deux requêtes simultanées ne dépassent pas la limite.
    perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_scope || ':' || p_subject_hash, 0));
    perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_scope || ':ip:' || p_ip_hash, 0));

    select count(*), min(a.created_at)
      into v_subject_count, v_oldest
    from public.auth_attempts as a
    where a.scope = p_scope
      and a.subject_hash = p_subject_hash
      and a.created_at > pg_catalog.now() - v_window;

    select count(*) into v_ip_count
    from public.auth_attempts as a
    where a.scope = p_scope
      and a.ip_hash = p_ip_hash
      and a.created_at > pg_catalog.now() - v_window;

    insert into public.auth_attempts (scope, subject_hash, ip_hash)
    values (p_scope, p_subject_hash, p_ip_hash);

    if v_subject_count >= v_subject_limit or v_ip_count >= v_ip_limit then
        return query select
            false,
            greatest(1, pg_catalog.ceil(extract(epoch from (
                coalesce(v_oldest, pg_catalog.now()) + v_window
                - pg_catalog.now()
            )))::integer);
        return;
    end if;

    return query select true, 0;
end;
$function$;

-- Efface les tentatives d'un compte après une connexion réussie.
create or replace function public.auth_throttle_release(
    p_scope text,
    p_subject_hash text
)
returns void
language sql
security definer
set search_path = ''
as $function$
    delete from public.auth_attempts as a
    where a.scope = p_scope
      and a.subject_hash = p_subject_hash;
$function$;

create or replace function public.auth_purge_attempts(
    p_older_than interval default interval '7 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_count integer;
begin
    delete from public.auth_attempts as a
    where a.created_at < pg_catalog.now() - p_older_than;
    get diagnostics v_count = row_count;
    return v_count;
end;
$function$;

-- Journal : un blocage est consigné (sans e-mail ni IP en clair).
create or replace function public.auth_record_throttled(
    p_scope text,
    p_context jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
    insert into public.audit_logs (
        actor_id, actor_type, action, entity_type, entity_id,
        outcome, context
    )
    values (
        null, 'system', 'auth.throttled', 'auth', null,
        'denied',
        pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
            'scope', pg_catalog.left(p_scope, 30),
            'ip', pg_catalog.left(nullif(p_context ->> 'ip', ''), 45),
            'user_agent', pg_catalog.left(
                nullif(p_context ->> 'user_agent', ''), 200)
        ))
    );
end;
$function$;

revoke all on function public.auth_throttle_begin(text, text, text)
    from public, anon, authenticated;
revoke all on function public.auth_throttle_release(text, text)
    from public, anon, authenticated;
revoke all on function public.auth_purge_attempts(interval)
    from public, anon, authenticated;
revoke all on function public.auth_record_throttled(text, jsonb)
    from public, anon, authenticated;

grant execute on function public.auth_throttle_begin(text, text, text)
    to service_role;
grant execute on function public.auth_throttle_release(text, text)
    to service_role;
grant execute on function public.auth_purge_attempts(interval)
    to service_role;
grant execute on function public.auth_record_throttled(text, jsonb)
    to service_role;


-- ------------------------------------------------------------
-- 3. CONTRÔLE « DÉJÀ UTILISÉ » (REC-03)
-- ------------------------------------------------------------

-- Fonction réservée au serveur (service_role) : l'API la protège par la
-- limitation « contact_check ». Elle révèle l'existence d'un compte ;
-- ce compromis est documenté (D27).

create or replace function public.check_contact_availability(
    p_email text default null,
    p_phone text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
    v_email text := nullif(pg_catalog.lower(pg_catalog.btrim(p_email)), '');
    v_phone text := nullif(
        pg_catalog.regexp_replace(coalesce(p_phone, ''), '[\s().-]', '', 'g'),
        '');
begin
    if v_email is null and v_phone is null then
        raise exception using errcode = '22023',
            message = 'Indiquez un e-mail ou un téléphone.';
    end if;

    return pg_catalog.jsonb_build_object(
        'email_taken', case when v_email is null then null else exists (
            select 1 from public.profiles as p
            where pg_catalog.lower(p.email) = v_email) end,
        'phone_taken', case when v_phone is null then null else exists (
            select 1 from public.profiles as p
            where p.phone in (
                v_phone,
                pg_catalog.ltrim(v_phone, '+'),
                '+' || pg_catalog.ltrim(v_phone, '+'))) end
    );
end;
$function$;

revoke all on function public.check_contact_availability(text, text)
    from public, anon, authenticated;
grant execute on function public.check_contact_availability(text, text)
    to service_role;


-- ------------------------------------------------------------
-- 4. POLITIQUE MFA PAR RÔLE (D13 : désactivée par défaut)
-- ------------------------------------------------------------

create table public.mfa_policy (
    role_code text primary key
        references public.roles (code) on delete cascade,
    required boolean not null default false,
    updated_by uuid references auth.users (id) on delete set null,
    updated_at timestamptz not null default now(),

    constraint mfa_policy_not_candidate
        check (role_code <> 'candidate')
);

insert into public.mfa_policy (role_code, required)
select r.code, false
from public.roles as r
where r.code <> 'candidate'
on conflict (role_code) do nothing;

alter table public.mfa_policy enable row level security;

revoke all on public.mfa_policy from public, anon, authenticated;
grant select on public.mfa_policy to authenticated;

create policy mfa_policy_read_role_managers
on public.mfa_policy
for select
to authenticated
using ((select private.has_permission('roles.manage')));


-- Niveau d'assurance de la session courante (claim « aal » du jeton).
create or replace function private.session_aal()
returns text
language sql
stable
set search_path = ''
as $function$
    select coalesce(
        nullif(
            (nullif(pg_catalog.current_setting('request.jwt.claims', true), '')
                ::jsonb) ->> 'aal',
            ''),
        'aal1');
$function$;

revoke all on function private.session_aal() from public, anon;
grant execute on function private.session_aal() to authenticated;


-- has_permission : un rôle dont la MFA est exigée ne donne aucun droit
-- tant que la session n'est pas en aal2. Sans exigence (état par défaut),
-- le comportement est identique à la migration 012.
create or replace function private.has_permission(
    p_permission_code text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
    select exists (
        select 1
        from public.user_roles as ur
        inner join public.role_permissions as rp
            on rp.role_code = ur.role_code
        where ur.user_id = (select auth.uid())
          and rp.permission_code = p_permission_code
          and not exists (
              select 1
              from public.staff_account_status as s
              where s.user_id = ur.user_id
                and s.is_active = false
          )
          and (
              (select private.session_aal()) = 'aal2'
              or not exists (
                  select 1
                  from public.mfa_policy as m
                  where m.role_code = ur.role_code
                    and m.required
              )
          )
    );
$function$;

revoke all on function private.has_permission(text)
    from public, anon;
grant execute on function private.has_permission(text)
    to authenticated;


-- Modification de la politique : permission roles.manage, session aal2
-- exigée pour ne pas pouvoir s'enfermer dehors, journalisation.
create or replace function public.admin_set_mfa_requirement(
    p_role_code text,
    p_required boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor uuid := (select auth.uid());
    v_previous boolean;
begin
    if v_actor is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('roles.manage')) then
        raise exception using errcode = '42501',
            message = 'Permission refusée.';
    end if;

    select m.required into v_previous
    from public.mfa_policy as m
    where m.role_code = p_role_code
    for update;

    if not found then
        raise exception using errcode = '22023',
            message = 'Rôle inconnu ou non concerné par la MFA.';
    end if;

    if p_required and (select private.session_aal()) <> 'aal2' then
        raise exception using errcode = '42501',
            message = 'Exiger la MFA demande une session déjà vérifiée par MFA (aal2).';
    end if;

    if v_previous = p_required then
        return;
    end if;

    update public.mfa_policy
       set required = p_required,
           updated_by = v_actor,
           updated_at = pg_catalog.now()
     where role_code = p_role_code;

    insert into public.audit_logs (
        actor_id, actor_type, action, entity_type, entity_id, metadata
    )
    values (
        v_actor, 'user', 'security.mfa_policy_changed', 'role', null,
        pg_catalog.jsonb_build_object(
            'role_code', p_role_code,
            'required_before', v_previous,
            'required_after', p_required
        )
    );
end;
$function$;

revoke all on function public.admin_set_mfa_requirement(text, boolean)
    from public, anon, authenticated;
grant execute on function public.admin_set_mfa_requirement(text, boolean)
    to authenticated;


-- ------------------------------------------------------------
-- 5. ÉTAT DU COMPTE DE L'APPELANT
-- ------------------------------------------------------------

create or replace function public.my_account_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
    v_user uuid := (select auth.uid());
    v_profile public.profiles%rowtype;
    v_staff boolean;
    v_mfa_required boolean;
begin
    if v_user is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    select * into v_profile from public.profiles as p where p.id = v_user;

    select
        coalesce(bool_or(ur.role_code <> 'candidate'), false),
        coalesce(bool_or(m.required), false)
      into v_staff, v_mfa_required
    from public.user_roles as ur
    left join public.mfa_policy as m on m.role_code = ur.role_code
    where ur.user_id = v_user;

    return pg_catalog.jsonb_build_object(
        'email_verified', v_profile.email_verified_at is not null,
        'phone_verified', v_profile.phone_verified_at is not null,
        'contacts_verified',
            v_profile.email_verified_at is not null
            and v_profile.phone_verified_at is not null,
        'is_staff', v_staff,
        'mfa_required', v_mfa_required,
        'aal', (select private.session_aal())
    );
end;
$function$;

revoke all on function public.my_account_status()
    from public, anon, authenticated;
grant execute on function public.my_account_status()
    to authenticated;

commit;
