
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 001 : Identités, profils et permissions
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 1. Schéma privé pour les fonctions internes
-- ------------------------------------------------------------

create schema if not exists private;

revoke all on schema private from public;
grant usage on schema private to authenticated;


-- ------------------------------------------------------------
-- 2. Table des rôles
-- ------------------------------------------------------------

create table public.roles (
    code text primary key,
    name text not null,
    description text,
    is_system boolean not null default true,
    created_at timestamptz not null default now(),

    constraint roles_code_format
        check (code ~ '^[a-z][a-z0-9_]*$')
);


-- ------------------------------------------------------------
-- 3. Table des permissions
-- ------------------------------------------------------------

create table public.permissions (
    code text primary key,
    name text not null,
    description text,
    created_at timestamptz not null default now(),

    constraint permissions_code_format
        check (code ~ '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$')
);


-- ------------------------------------------------------------
-- 4. Association des rôles et permissions
-- ------------------------------------------------------------

create table public.role_permissions (
    role_code text not null
        references public.roles(code) on delete cascade,

    permission_code text not null
        references public.permissions(code) on delete cascade,

    created_at timestamptz not null default now(),

    primary key (role_code, permission_code)
);

create index role_permissions_permission_code_idx
    on public.role_permissions(permission_code);


-- ------------------------------------------------------------
-- 5. Profils utilisateurs
-- ------------------------------------------------------------

create table public.profiles (
    id uuid primary key
        references auth.users(id) on delete cascade,

    first_name text,
    last_name text,

    -- Coordonnées synchronisées depuis Supabase Auth.
    email text,
    phone text,

    -- Vérification officielle des coordonnées.
    email_verified_at timestamptz,
    phone_verified_at timestamptz,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint profiles_first_name_length
        check (first_name is null or char_length(first_name) <= 100),

    constraint profiles_last_name_length
        check (last_name is null or char_length(last_name) <= 100),

    constraint profiles_email_length
        check (email is null or char_length(email) <= 320),

    constraint profiles_phone_length
        check (phone is null or char_length(phone) <= 30)
);

create index profiles_email_idx
    on public.profiles(email);

create index profiles_phone_idx
    on public.profiles(phone);


-- ------------------------------------------------------------
-- 6. Rôles attribués aux utilisateurs
-- ------------------------------------------------------------

create table public.user_roles (
    user_id uuid not null
        references auth.users(id) on delete cascade,

    role_code text not null
        references public.roles(code) on delete restrict,

    assigned_by uuid
        references auth.users(id) on delete set null,

    assigned_at timestamptz not null default now(),

    primary key (user_id, role_code)
);

create index user_roles_role_code_idx
    on public.user_roles(role_code);


-- ------------------------------------------------------------
-- 7. Insérer les rôles de base
-- ------------------------------------------------------------

insert into public.roles (code, name, description)
values
(
    'candidate',
    'Candidat',
    'Utilisateur pouvant consulter les offres et soumettre des candidatures.'
),
(
    'super_admin',
    'Super administrateur',
    'Accès complet à la plateforme et gestion des administrateurs.'
),
(
    'recruitment_admin',
    'Administrateur recrutement',
    'Gestion des offres, des candidatures et des opérations de recrutement.'
),
(
    'evaluator',
    'Agent de sélection',
    'Consultation et évaluation des dossiers des candidats.'
),
(
    'observer',
    'Observateur',
    'Consultation des informations autorisées sans modification.'
);


-- ------------------------------------------------------------
-- 8. Insérer les permissions
-- ------------------------------------------------------------

insert into public.permissions (code, name, description)
values
(
    'profiles.read.all',
    'Consulter les profils',
    'Consulter les profils des candidats.'
),
(
    'profiles.update.all',
    'Modifier les profils',
    'Modifier les informations des profils.'
),
(
    'roles.manage',
    'Gérer les rôles',
    'Attribuer et retirer les rôles administratifs.'
),
(
    'offers.manage',
    'Gérer les offres',
    'Créer, modifier, publier et clôturer les offres.'
),
(
    'applications.read.all',
    'Consulter les candidatures',
    'Consulter les dossiers des candidats.'
),
(
    'profiles.read.assigned',
    'Consulter les profils attribués',
    'Consulter uniquement les profils des candidats attribués.'
),
(
    'applications.read.assigned',
    'Consulter les dossiers attribués',
    'Consulter uniquement les candidatures attribuées.'
),
(
    'applications.evaluate',
    'Évaluer les candidatures',
    'Attribuer des notes et réaliser les évaluations.'
),
(
    'applications.status.update',
    'Modifier les statuts',
    'Faire évoluer le statut des candidatures.'
),
(
    'applications.comment',
    'Ajouter des observations',
    'Laisser des observations internes sur les dossiers.'
),
(
    'notifications.read',
    'Consulter les notifications',
    'Consulter l''historique des notifications.'
),
(
    'audit_logs.read',
    'Consulter les journaux',
    'Consulter les historiques des actions administratives.'
);


-- ------------------------------------------------------------
-- 9. Attribuer toutes les permissions au super administrateur
-- ------------------------------------------------------------

insert into public.role_permissions (role_code, permission_code)
select 'super_admin', code
from public.permissions;


-- ------------------------------------------------------------
-- 10. Permissions de l'administrateur recrutement
-- ------------------------------------------------------------

insert into public.role_permissions (role_code, permission_code)
values
('recruitment_admin', 'profiles.read.all'),
('recruitment_admin', 'offers.manage'),
('recruitment_admin', 'applications.read.all'),
('recruitment_admin', 'applications.evaluate'),
('recruitment_admin', 'applications.status.update'),
('recruitment_admin', 'applications.comment'),
('recruitment_admin', 'notifications.read'),
('recruitment_admin', 'audit_logs.read');


-- ------------------------------------------------------------
-- 11. Permissions de l'évaluateur
-- ------------------------------------------------------------

insert into public.role_permissions (role_code, permission_code)
values
('evaluator', 'profiles.read.assigned'),
('evaluator', 'applications.read.assigned'),
('evaluator', 'applications.evaluate'),
('evaluator', 'applications.comment');


-- ------------------------------------------------------------
-- 12. Permissions de l'observateur
-- ------------------------------------------------------------

insert into public.role_permissions (role_code, permission_code)
values
('observer', 'profiles.read.assigned'),
('observer', 'applications.read.assigned');


-- ------------------------------------------------------------
-- 13. Fonction privée de vérification des permissions
-- ------------------------------------------------------------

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
    );
$function$;

revoke all on function private.has_permission(text)
    from public, anon;

grant execute on function private.has_permission(text)
    to authenticated;


-- ------------------------------------------------------------
-- 14. Fonction de mise à jour automatique des dates
-- ------------------------------------------------------------

create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    new.updated_at := pg_catalog.now();
    return new;
end;
$function$;

revoke all on function private.set_updated_at()
    from public, anon, authenticated;

create trigger profiles_set_updated_at
before update on public.profiles
for each row
execute function private.set_updated_at();


-- ------------------------------------------------------------
-- 15. Synchronisation des utilisateurs Supabase Auth
-- ------------------------------------------------------------

create or replace function private.sync_auth_user_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    insert into public.profiles (
        id,
        first_name,
        last_name,
        email,
        phone,
        email_verified_at,
        phone_verified_at
    )
    values (
        new.id,
        nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'first_name'), ''),
        nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'last_name'), ''),
        new.email,
        new.phone,
        new.email_confirmed_at,
        new.phone_confirmed_at
    )
    on conflict (id) do update
    set
        email = excluded.email,
        phone = excluded.phone,
        email_verified_at = excluded.email_verified_at,
        phone_verified_at = excluded.phone_verified_at;

    -- Le rôle candidat est attribué uniquement à l'inscription.
    -- Aucun rôle administratif n'est attribué automatiquement.
    if tg_op = 'INSERT' then
        insert into public.user_roles (user_id, role_code)
        values (new.id, 'candidate')
        on conflict (user_id, role_code) do nothing;
    end if;

    return new;
end;
$function$;

revoke all on function private.sync_auth_user_profile()
    from public, anon, authenticated;

create trigger auth_user_profile_after_insert
after insert on auth.users
for each row
execute function private.sync_auth_user_profile();

create trigger auth_user_profile_after_contact_update
after update of email, phone, email_confirmed_at, phone_confirmed_at
on auth.users
for each row
execute function private.sync_auth_user_profile();


-- ------------------------------------------------------------
-- 16. Activer la sécurité RLS
-- ------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.roles enable row level security;
alter table public.permissions enable row level security;
alter table public.role_permissions enable row level security;
alter table public.user_roles enable row level security;


-- ------------------------------------------------------------
-- 17. Définir les privilèges SQL
-- ------------------------------------------------------------

revoke all on table public.profiles,
    public.roles,
    public.permissions,
    public.role_permissions,
    public.user_roles
from anon, authenticated;

-- Les utilisateurs authentifiés peuvent lire les informations
-- auxquelles les politiques RLS leur donnent accès.
grant select on public.profiles
to authenticated;

grant update (first_name, last_name)
on public.profiles
to authenticated;

grant select on public.roles to authenticated;
grant select on public.permissions to authenticated;
grant select on public.role_permissions to authenticated;
grant select on public.user_roles to authenticated;


-- ------------------------------------------------------------
-- 18. Politiques RLS des profils
-- ------------------------------------------------------------

create policy profiles_select_own_or_authorized
on public.profiles
for select
to authenticated
using (
    id = (select auth.uid())
    or (select private.has_permission('profiles.read.all'))
);

create policy profiles_update_own_or_authorized
on public.profiles
for update
to authenticated
using (
    id = (select auth.uid())
    or (select private.has_permission('profiles.update.all'))
)
with check (
    id = (select auth.uid())
    or (select private.has_permission('profiles.update.all'))
);


-- ------------------------------------------------------------
-- 19. Politiques RLS des rôles
-- ------------------------------------------------------------

create policy roles_read_authenticated
on public.roles
for select
to authenticated
using (true);


-- ------------------------------------------------------------
-- 20. Politiques RLS des permissions
-- ------------------------------------------------------------

create policy permissions_read_authenticated
on public.permissions
for select
to authenticated
using (true);


-- ------------------------------------------------------------
-- 21. Politiques RLS des associations rôles/permissions
-- ------------------------------------------------------------

create policy role_permissions_read_authenticated
on public.role_permissions
for select
to authenticated
using (true);


-- ------------------------------------------------------------
-- 22. Politiques RLS des rôles utilisateurs
-- ------------------------------------------------------------

create policy user_roles_read_own_or_super_admin
on public.user_roles
for select
to authenticated
using (
    user_id = (select auth.uid())
    or (select private.has_permission('roles.manage'))
);


commit;
