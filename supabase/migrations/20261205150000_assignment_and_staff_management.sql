
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 012 : Gestion des affectations et des comptes du personnel
--
-- Objectifs (module A) :
--   * attribuer, désactiver et réactiver les affectations de dossiers
--     exclusivement par des fonctions sécurisées et journalisées ;
--   * désactiver automatiquement les affectations lorsqu'un rôle
--     d'évaluateur ou d'observateur est retiré, afin qu'une
--     ré-attribution ultérieure du rôle ne ressuscite jamais
--     d'anciennes affectations ;
--   * permettre la désactivation / réactivation d'un compte du
--     personnel avec effet immédiat sur toutes les permissions ;
--   * fournir des fonctions de consultation et de contrôle de
--     cohérence rôle / affectation.
--
-- Migration additive : aucune migration existante n'est modifiée.
-- ============================================================

begin;


-- ============================================================
-- 1. ÉTAT DES COMPTES DU PERSONNEL
-- ============================================================

create table public.staff_account_status (
    user_id uuid primary key
        references auth.users(id) on delete cascade,

    is_active boolean not null default true,

    deactivated_at timestamptz,
    deactivated_by uuid
        references auth.users(id) on delete set null,
    deactivation_reason text,

    reactivated_at timestamptz,
    reactivated_by uuid
        references auth.users(id) on delete set null,

    updated_at timestamptz not null default now(),

    constraint staff_account_status_reason_length
        check (
            deactivation_reason is null
            or char_length(deactivation_reason) <= 500
        )
);

alter table public.staff_account_status enable row level security;

revoke all on public.staff_account_status from anon, authenticated;

grant select on public.staff_account_status to authenticated;

-- Un utilisateur voit son propre état ; les gestionnaires de rôles
-- voient tous les états. Aucune écriture directe n'est possible :
-- seules les fonctions SECURITY DEFINER ci-dessous écrivent.
create policy staff_account_status_read
on public.staff_account_status
for select
to authenticated
using (
    user_id = (select auth.uid())
    or (select private.has_permission('roles.manage'))
);


-- ============================================================
-- 2. UN COMPTE DÉSACTIVÉ PERD IMMÉDIATEMENT TOUTES SES PERMISSIONS
-- ============================================================

-- Toutes les fonctions d'accès (can_review_application,
-- can_evaluate_application, can_read_assigned_profile, politiques
-- RLS...) s'appuient sur has_permission : la désactivation prend
-- donc effet à la requête suivante, sans attendre l'expiration
-- du jeton de session.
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
    );
$function$;

revoke all on function private.has_permission(text)
    from public, anon;

grant execute on function private.has_permission(text)
    to authenticated;


-- ============================================================
-- 3. TRAÇABILITÉ DES DÉSACTIVATIONS D'AFFECTATIONS
-- ============================================================

alter table public.application_assignments
    add column deactivated_at timestamptz,
    add column deactivated_by uuid
        references auth.users(id) on delete set null,
    add column deactivation_reason text;

alter table public.application_assignments
    add constraint application_assignments_reason_length
    check (
        deactivation_reason is null
        or char_length(deactivation_reason) <= 500
    );


-- ============================================================
-- 4. LES AFFECTATIONS NE SE MODIFIENT QUE PAR LES FONCTIONS
-- ============================================================

-- Les écritures directes (insertion, suppression) sont retirées :
-- une affectation ne se supprime pas, elle se désactive, afin de
-- conserver l'historique. Les fonctions SECURITY DEFINER
-- ci-dessous restent le seul chemin d'écriture.

drop policy if exists application_assignments_admin_insert
    on public.application_assignments;

drop policy if exists application_assignments_admin_delete
    on public.application_assignments;

revoke insert (application_id, user_id, assignment_type)
    on public.application_assignments from authenticated;

revoke insert, delete
    on public.application_assignments from authenticated;


-- ============================================================
-- 5. JOURNALISATION DES AFFECTATIONS (ACTIONS DISTINCTES)
-- ============================================================

create or replace function private.audit_application_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if tg_op = 'INSERT' then

        perform private.write_audit_log(
            'application.assignment_created',
            'application_assignment',
            new.id,
            jsonb_build_object(
                'application_id', new.application_id,
                'assigned_user_id', new.user_id,
                'assignment_type', new.assignment_type
            )
        );

        return new;

    elsif tg_op = 'UPDATE' then

        if old.is_active is distinct from new.is_active then

            perform private.write_audit_log(
                case
                    when new.is_active
                    then 'application.assignment_reactivated'
                    else 'application.assignment_deactivated'
                end,
                'application_assignment',
                new.id,
                jsonb_build_object(
                    'application_id', new.application_id,
                    'assigned_user_id', new.user_id,
                    'assignment_type', new.assignment_type,
                    'reason', new.deactivation_reason
                )
            );

        else

            perform private.write_audit_log(
                'application.assignment_updated',
                'application_assignment',
                new.id,
                jsonb_build_object(
                    'application_id', new.application_id,
                    'old_user_id', old.user_id,
                    'new_user_id', new.user_id,
                    'old_type', old.assignment_type,
                    'new_type', new.assignment_type,
                    'old_active', old.is_active,
                    'new_active', new.is_active
                )
            );

        end if;

        return new;

    elsif tg_op = 'DELETE' then

        perform private.write_audit_log(
            'application.assignment_deleted',
            'application_assignment',
            old.id,
            jsonb_build_object(
                'application_id', old.application_id,
                'assigned_user_id', old.user_id,
                'assignment_type', old.assignment_type
            )
        );

        return old;
    end if;

    return null;
end;
$function$;

revoke all on function private.audit_application_assignment()
    from public, anon, authenticated;


-- ============================================================
-- 6. RETRAIT D'UN RÔLE : DÉSACTIVATION DES AFFECTATIONS ASSOCIÉES
-- ============================================================

create or replace function private.deactivate_assignments_on_role_removal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if old.role_code in ('evaluator', 'observer') then

        update public.application_assignments
        set
            is_active = false,
            deactivated_at = pg_catalog.now(),
            deactivated_by = (select auth.uid()),
            deactivation_reason = 'Rôle retiré'
        where user_id = old.user_id
          and assignment_type = old.role_code
          and is_active = true;

    end if;

    return old;
end;
$function$;

revoke all on function private.deactivate_assignments_on_role_removal()
    from public, anon, authenticated;

create trigger user_roles_deactivate_assignments
after delete on public.user_roles
for each row
execute function private.deactivate_assignments_on_role_removal();


-- ============================================================
-- 7. ATTRIBUER UN DOSSIER
-- ============================================================

create or replace function public.admin_assign_application(
    p_application_id uuid,
    p_user_id uuid,
    p_assignment_type text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_type text;
    v_candidate_id uuid;
    v_status text;
    v_assignment_id uuid;
    v_is_active boolean;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('applications.assign')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à attribuer des dossiers.';
    end if;

    if p_application_id is null or p_user_id is null then
        raise exception 'Dossier et agent obligatoires.';
    end if;

    v_type := pg_catalog.btrim(p_assignment_type);

    if v_type is null or v_type not in ('evaluator', 'observer') then
        raise exception 'Type d''attribution invalide.';
    end if;

    select a.candidate_id, a.status
    into v_candidate_id, v_status
    from public.applications as a
    where a.id = p_application_id
    for share;

    if not found then
        raise exception 'Dossier introuvable.';
    end if;

    if v_status = 'draft' then
        raise exception 'Un dossier doit être soumis avant attribution.';
    end if;

    -- Garde-fou : un agent ne traite pas son propre dossier.
    if v_candidate_id = p_user_id then
        raise exception
            'Un agent ne peut pas être affecté à sa propre candidature.';
    end if;

    if not exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = p_user_id
          and ur.role_code = v_type
    ) then
        raise exception
            'Le compte sélectionné ne possède pas le rôle requis.';
    end if;

    if exists (
        select 1
        from public.staff_account_status as s
        where s.user_id = p_user_id
          and s.is_active = false
    ) then
        raise exception 'Le compte sélectionné est désactivé.';
    end if;

    insert into public.application_assignments (
        application_id,
        user_id,
        assignment_type,
        assigned_by
    )
    values (
        p_application_id,
        p_user_id,
        v_type,
        v_actor_id
    )
    on conflict (application_id, user_id, assignment_type) do nothing
    returning id into v_assignment_id;

    if v_assignment_id is null then

        select aa.id, aa.is_active
        into v_assignment_id, v_is_active
        from public.application_assignments as aa
        where aa.application_id = p_application_id
          and aa.user_id = p_user_id
          and aa.assignment_type = v_type
        for update;

        if not v_is_active then
            update public.application_assignments
            set
                is_active = true,
                assigned_by = v_actor_id,
                assigned_at = pg_catalog.now(),
                deactivated_at = null,
                deactivated_by = null,
                deactivation_reason = null
            where id = v_assignment_id;
        end if;

    end if;

    return v_assignment_id;
end;
$function$;

revoke all on function public.admin_assign_application(uuid, uuid, text)
    from public, anon, authenticated;

grant execute on function public.admin_assign_application(uuid, uuid, text)
    to authenticated;


-- ============================================================
-- 8. DÉSACTIVER / RÉACTIVER UNE AFFECTATION
-- ============================================================

create or replace function public.admin_set_assignment_active(
    p_assignment_id uuid,
    p_active boolean,
    p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_reason text;
    v_assignment public.application_assignments%rowtype;
    v_candidate_id uuid;
    v_status text;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('applications.assign')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à gérer les attributions.';
    end if;

    if p_assignment_id is null or p_active is null then
        raise exception 'Attribution et état obligatoires.';
    end if;

    v_reason := nullif(pg_catalog.btrim(p_reason), '');

    if v_reason is not null and pg_catalog.char_length(v_reason) > 500 then
        raise exception 'Le motif ne doit pas dépasser 500 caractères.';
    end if;

    select *
    into v_assignment
    from public.application_assignments as aa
    where aa.id = p_assignment_id
    for update;

    if not found then
        raise exception 'Attribution introuvable.';
    end if;

    -- Opération idempotente.
    if v_assignment.is_active = p_active then
        return;
    end if;

    if not p_active then

        if v_reason is null or pg_catalog.char_length(v_reason) < 3 then
            raise exception
                'Un motif d''au moins 3 caractères est obligatoire pour désactiver une attribution.';
        end if;

        update public.application_assignments
        set
            is_active = false,
            deactivated_at = pg_catalog.now(),
            deactivated_by = v_actor_id,
            deactivation_reason = v_reason
        where id = p_assignment_id;

    else

        select a.candidate_id, a.status
        into v_candidate_id, v_status
        from public.applications as a
        where a.id = v_assignment.application_id;

        if v_status = 'draft' then
            raise exception 'Un dossier doit être soumis avant attribution.';
        end if;

        if v_candidate_id = v_assignment.user_id then
            raise exception
                'Un agent ne peut pas être affecté à sa propre candidature.';
        end if;

        if not exists (
            select 1
            from public.user_roles as ur
            where ur.user_id = v_assignment.user_id
              and ur.role_code = v_assignment.assignment_type
        ) then
            raise exception
                'Le compte ne possède plus le rôle requis.';
        end if;

        if exists (
            select 1
            from public.staff_account_status as s
            where s.user_id = v_assignment.user_id
              and s.is_active = false
        ) then
            raise exception 'Le compte sélectionné est désactivé.';
        end if;

        update public.application_assignments
        set
            is_active = true,
            assigned_by = v_actor_id,
            assigned_at = pg_catalog.now(),
            deactivated_at = null,
            deactivated_by = null,
            deactivation_reason = null
        where id = p_assignment_id;

    end if;
end;
$function$;

revoke all on function public.admin_set_assignment_active(uuid, boolean, text)
    from public, anon, authenticated;

grant execute on function public.admin_set_assignment_active(uuid, boolean, text)
    to authenticated;


-- ============================================================
-- 9. DÉSACTIVER / RÉACTIVER UN COMPTE DU PERSONNEL
-- ============================================================

create or replace function public.admin_set_staff_account_active(
    p_user_id uuid,
    p_active boolean,
    p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_reason text;
    v_current_active boolean;
    v_other_active_super_admins bigint;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('roles.manage')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à gérer les comptes.';
    end if;

    if p_user_id is null or p_active is null then
        raise exception 'Compte et état obligatoires.';
    end if;

    v_reason := nullif(pg_catalog.btrim(p_reason), '');

    if v_reason is not null and pg_catalog.char_length(v_reason) > 500 then
        raise exception 'Le motif ne doit pas dépasser 500 caractères.';
    end if;

    if not p_active and p_user_id = v_actor_id then
        raise exception
            'Vous ne pouvez pas désactiver votre propre compte.';
    end if;

    if not p_active
       and (v_reason is null or pg_catalog.char_length(v_reason) < 3) then
        raise exception
            'Un motif d''au moins 3 caractères est obligatoire pour désactiver un compte.';
    end if;

    -- Même verrou que la gestion des rôles super_admin :
    -- sérialise les désactivations concurrentes.
    perform pg_catalog.pg_advisory_xact_lock(71001, 1);

    -- Nouvelle vérification après obtention du verrou : l'acteur
    -- a pu être désactivé par une opération concurrente.
    if not (select private.has_permission('roles.manage')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à gérer les comptes.';
    end if;

    if not exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = p_user_id
          and ur.role_code <> 'candidate'
    ) then
        raise exception
            'Ce compte n''est pas un compte du personnel.';
    end if;

    select s.is_active
    into v_current_active
    from public.staff_account_status as s
    where s.user_id = p_user_id
    for update;

    if not found then
        v_current_active := true;
    end if;

    -- Opération idempotente.
    if v_current_active = p_active then
        return;
    end if;

    if not p_active then

        if exists (
            select 1
            from public.user_roles as ur
            where ur.user_id = p_user_id
              and ur.role_code = 'super_admin'
        ) then

            select count(*)
            into v_other_active_super_admins
            from public.user_roles as ur
            where ur.role_code = 'super_admin'
              and ur.user_id <> p_user_id
              and not exists (
                  select 1
                  from public.staff_account_status as s
                  where s.user_id = ur.user_id
                    and s.is_active = false
              );

            if v_other_active_super_admins < 1 then
                raise exception using
                    errcode = '23514',
                    message = 'Impossible de désactiver le dernier super administrateur actif.';
            end if;

        end if;

        insert into public.staff_account_status (
            user_id,
            is_active,
            deactivated_at,
            deactivated_by,
            deactivation_reason,
            updated_at
        )
        values (
            p_user_id,
            false,
            pg_catalog.now(),
            v_actor_id,
            v_reason,
            pg_catalog.now()
        )
        on conflict (user_id) do update
        set
            is_active = false,
            deactivated_at = excluded.deactivated_at,
            deactivated_by = excluded.deactivated_by,
            deactivation_reason = excluded.deactivation_reason,
            updated_at = excluded.updated_at;

        -- Toutes les affectations actives du compte sont désactivées.
        update public.application_assignments
        set
            is_active = false,
            deactivated_at = pg_catalog.now(),
            deactivated_by = v_actor_id,
            deactivation_reason = 'Compte désactivé'
        where user_id = p_user_id
          and is_active = true;

        perform private.write_audit_log(
            'staff.account_deactivated',
            'staff_account',
            p_user_id,
            jsonb_build_object('reason', v_reason)
        );

    else

        update public.staff_account_status
        set
            is_active = true,
            reactivated_at = pg_catalog.now(),
            reactivated_by = v_actor_id,
            updated_at = pg_catalog.now()
        where user_id = p_user_id;

        -- Les affectations ne sont volontairement pas réactivées
        -- automatiquement : chaque réactivation est une décision.

        perform private.write_audit_log(
            'staff.account_reactivated',
            'staff_account',
            p_user_id,
            jsonb_build_object('reason', v_reason)
        );

    end if;
end;
$function$;

revoke all on function public.admin_set_staff_account_active(uuid, boolean, text)
    from public, anon, authenticated;

grant execute on function public.admin_set_staff_account_active(uuid, boolean, text)
    to authenticated;


-- ============================================================
-- 10. CONSULTATION DU PERSONNEL (CHOIX DES AGENTS À AFFECTER)
-- ============================================================

create or replace function public.admin_list_staff(
    p_role_code text default null,
    p_include_inactive boolean default false,
    p_limit integer default 50,
    p_offset integer default 0
)
returns table (
    user_id uuid,
    first_name text,
    last_name text,
    email text,
    role_codes text[],
    is_active boolean,
    active_assignment_count bigint,
    total_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
#variable_conflict use_column
declare
    v_role text;
    v_limit integer;
    v_offset integer;
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (
        (select private.has_permission('roles.manage'))
        or (select private.has_permission('applications.assign'))
    ) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à consulter le personnel.';
    end if;

    v_role := nullif(pg_catalog.btrim(p_role_code), '');

    if v_role is not null and not exists (
        select 1 from public.roles as r where r.code = v_role
    ) then
        raise exception 'Rôle inexistant.';
    end if;

    v_limit := least(greatest(coalesce(p_limit, 50), 1), 100);
    v_offset := greatest(coalesce(p_offset, 0), 0);

    return query
    with staff as (
        select
            p.id as uid,
            p.first_name as fname,
            p.last_name as lname,
            p.email as mail,
            array_agg(ur.role_code order by ur.role_code)
                filter (where ur.role_code <> 'candidate') as roles,
            coalesce(bool_and(s.is_active), true) as active
        from public.profiles as p
        inner join public.user_roles as ur
            on ur.user_id = p.id
        left join public.staff_account_status as s
            on s.user_id = p.id
        group by p.id, p.first_name, p.last_name, p.email
        having count(*) filter (where ur.role_code <> 'candidate') > 0
    ),
    filtered as (
        select st.*
        from staff as st
        where (v_role is null or v_role = any (st.roles))
          and (p_include_inactive or st.active)
    )
    select
        f.uid,
        f.fname,
        f.lname,
        f.mail,
        f.roles,
        f.active,
        (
            select count(*)
            from public.application_assignments as aa
            where aa.user_id = f.uid
              and aa.is_active = true
        ),
        count(*) over ()
    from filtered as f
    order by f.lname nulls last, f.fname nulls last, f.uid
    limit v_limit
    offset v_offset;
end;
$function$;

revoke all on function public.admin_list_staff(text, boolean, integer, integer)
    from public, anon, authenticated;

grant execute on function public.admin_list_staff(text, boolean, integer, integer)
    to authenticated;


-- ============================================================
-- 11. CONSULTATION DES ATTRIBUTIONS D'UN DOSSIER
-- ============================================================

create or replace function public.admin_list_application_assignments(
    p_application_id uuid
)
returns table (
    assignment_id uuid,
    user_id uuid,
    first_name text,
    last_name text,
    assignment_type text,
    is_active boolean,
    role_consistent boolean,
    account_active boolean,
    assigned_by uuid,
    assigned_at timestamptz,
    deactivated_at timestamptz,
    deactivated_by uuid,
    deactivation_reason text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
#variable_conflict use_column
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('applications.assign')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à consulter les attributions.';
    end if;

    if p_application_id is null then
        raise exception 'Dossier obligatoire.';
    end if;

    return query
    select
        aa.id,
        aa.user_id,
        p.first_name,
        p.last_name,
        aa.assignment_type,
        aa.is_active,
        exists (
            select 1
            from public.user_roles as ur
            where ur.user_id = aa.user_id
              and ur.role_code = aa.assignment_type
        ),
        not exists (
            select 1
            from public.staff_account_status as s
            where s.user_id = aa.user_id
              and s.is_active = false
        ),
        aa.assigned_by,
        aa.assigned_at,
        aa.deactivated_at,
        aa.deactivated_by,
        aa.deactivation_reason
    from public.application_assignments as aa
    left join public.profiles as p
        on p.id = aa.user_id
    where aa.application_id = p_application_id
    order by aa.assigned_at, aa.id;
end;
$function$;

revoke all on function public.admin_list_application_assignments(uuid)
    from public, anon, authenticated;

grant execute on function public.admin_list_application_assignments(uuid)
    to authenticated;


-- ============================================================
-- 12. CONTRÔLE DE COHÉRENCE RÔLE / AFFECTATION
-- ============================================================

-- Retourne les affectations actives incohérentes. Le résultat doit
-- toujours être vide ; toute ligne signale une anomalie à traiter.
create or replace function public.admin_assignment_consistency_report()
returns table (
    assignment_id uuid,
    application_id uuid,
    user_id uuid,
    assignment_type text,
    problem text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
#variable_conflict use_column
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (
        (select private.has_permission('roles.manage'))
        or (select private.has_permission('applications.assign'))
    ) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à consulter ce rapport.';
    end if;

    return query
    select
        aa.id,
        aa.application_id,
        aa.user_id,
        aa.assignment_type,
        case
            when not exists (
                select 1
                from public.user_roles as ur
                where ur.user_id = aa.user_id
                  and ur.role_code = aa.assignment_type
            ) then 'role_missing'
            when exists (
                select 1
                from public.staff_account_status as s
                where s.user_id = aa.user_id
                  and s.is_active = false
            ) then 'account_deactivated'
            when exists (
                select 1
                from public.applications as a
                where a.id = aa.application_id
                  and a.candidate_id = aa.user_id
            ) then 'own_application'
        end
    from public.application_assignments as aa
    where aa.is_active = true
      and (
          not exists (
              select 1
              from public.user_roles as ur
              where ur.user_id = aa.user_id
                and ur.role_code = aa.assignment_type
          )
          or exists (
              select 1
              from public.staff_account_status as s
              where s.user_id = aa.user_id
                and s.is_active = false
          )
          or exists (
              select 1
              from public.applications as a
              where a.id = aa.application_id
                and a.candidate_id = aa.user_id
          )
      )
    order by aa.assigned_at, aa.id;
end;
$function$;

revoke all on function public.admin_assignment_consistency_report()
    from public, anon, authenticated;

grant execute on function public.admin_assignment_consistency_report()
    to authenticated;


-- ============================================================
-- FIN DE LA MIGRATION 012
-- ============================================================

commit;
