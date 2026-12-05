-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 007 : Renforcement de la gestion des accès
-- ============================================================

begin;


-- ============================================================
-- 1. PROTECTION DU DERNIER SUPER ADMINISTRATEUR
-- ============================================================

create or replace function private.prevent_last_super_admin_removal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_super_admin_count bigint;
begin
    if old.role_code = 'super_admin' then

        -- Sérialiser les suppressions et attributions
        -- du rôle super_admin pour éviter les courses concurrentes.
        perform pg_catalog.pg_advisory_xact_lock(71001, 1);

        select count(*)
        into v_super_admin_count
        from public.user_roles
        where role_code = 'super_admin';

        if v_super_admin_count <= 1 then
            raise exception using
                errcode = '23514',
                message = 'Impossible de retirer le dernier super administrateur.';
        end if;
    end if;

    return old;
end;
$function$;

revoke all on function private.prevent_last_super_admin_removal()
from public, anon, authenticated;

create trigger user_roles_prevent_last_super_admin_delete
before delete on public.user_roles
for each row
execute function private.prevent_last_super_admin_removal();


-- ============================================================
-- 2. FONCTION SÉCURISÉE D'ATTRIBUTION DES RÔLES
-- ============================================================

create or replace function public.admin_assign_user_role(
    p_user_id uuid,
    p_role_code text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_role_code text;
begin
    v_actor_id := (select auth.uid());

    -- Une session authentifiée est obligatoire.
    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    -- Seuls les comptes possédant roles.manage peuvent gérer les rôles.
    if not (select private.has_permission('roles.manage')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à gérer les rôles.';
    end if;

    if p_user_id is null then
        raise exception 'Identifiant utilisateur obligatoire.';
    end if;

    v_role_code := pg_catalog.btrim(p_role_code);

    if v_role_code is null or v_role_code = '' then
        raise exception 'Code du rôle obligatoire.';
    end if;

    -- Vérifier l'existence du compte.
    if not exists (
        select 1
        from auth.users as u
        where u.id = p_user_id
    ) then
        raise exception 'Utilisateur introuvable.';
    end if;

    -- Vérifier l'existence du rôle.
    if not exists (
        select 1
        from public.roles as r
        where r.code = v_role_code
    ) then
        raise exception 'Rôle inexistant : %.', v_role_code;
    end if;

    -- Synchroniser les opérations concernant le dernier rôle admin.
    if v_role_code = 'super_admin' then
        perform pg_catalog.pg_advisory_xact_lock(71001, 1);
    end if;

    -- Attribution idempotente.
    -- assigned_by ne peut pas être choisi par l'appelant.
    insert into public.user_roles (
        user_id,
        role_code,
        assigned_by
    )
    values (
        p_user_id,
        v_role_code,
        v_actor_id
    )
    on conflict (user_id, role_code) do nothing;

end;
$function$;

revoke all on function public.admin_assign_user_role(uuid, text)
from public, anon, authenticated;

grant execute on function public.admin_assign_user_role(uuid, text)
to authenticated;


-- ============================================================
-- 3. FONCTION SÉCURISÉE DE RÉVOCATION DES RÔLES
-- ============================================================

create or replace function public.admin_revoke_user_role(
    p_user_id uuid,
    p_role_code text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_role_code text;
    v_super_admin_count bigint;
    v_deleted_count integer;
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
            message = 'Vous n''êtes pas autorisé à gérer les rôles.';
    end if;

    if p_user_id is null then
        raise exception 'Identifiant utilisateur obligatoire.';
    end if;

    v_role_code := pg_catalog.btrim(p_role_code);

    if v_role_code is null or v_role_code = '' then
        raise exception 'Code du rôle obligatoire.';
    end if;

    -- Le rôle candidat est attribué automatiquement à l'inscription.
    -- Sa révocation est interdite par cette fonction d'administration.
    if v_role_code = 'candidate' then
        raise exception
            'Le rôle candidat ne peut pas être retiré par cette opération.';
    end if;

    if not exists (
        select 1
        from public.roles as r
        where r.code = v_role_code
    ) then
        raise exception 'Rôle inexistant : %.', v_role_code;
    end if;

    -- Protéger les opérations sur le rôle super_admin.
    if v_role_code = 'super_admin' then
        perform pg_catalog.pg_advisory_xact_lock(71001, 1);
    end if;

    if not exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = p_user_id
          and ur.role_code = v_role_code
    ) then
        raise exception
            'Ce rôle n''est pas attribué à cet utilisateur.';
    end if;

    -- La protection du dernier super_admin est vérifiée
    -- ici et également par le trigger BEFORE DELETE.
    if v_role_code = 'super_admin' then

        select count(*)
        into v_super_admin_count
        from public.user_roles
        where role_code = 'super_admin';

        if v_super_admin_count <= 1 then
            raise exception using
                errcode = '23514',
                message = 'Impossible de retirer le dernier super administrateur.';
        end if;
    end if;

    delete from public.user_roles
    where user_id = p_user_id
      and role_code = v_role_code;

    get diagnostics v_deleted_count = row_count;

    if v_deleted_count = 0 then
        raise exception
            'Aucune attribution de rôle n''a été supprimée.';
    end if;

end;
$function$;

revoke all on function public.admin_revoke_user_role(uuid, text)
from public, anon, authenticated;

grant execute on function public.admin_revoke_user_role(uuid, text)
to authenticated;


-- ============================================================
-- 4. FONCTION DE CONTRÔLE DES PROFILS ATTRIBUÉS
-- ============================================================

create or replace function private.can_read_assigned_profile(
    p_profile_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
    select exists (
        select 1
        from public.application_assignments as aa

        inner join public.applications as a
            on a.id = aa.application_id

        inner join public.user_roles as ur
            on ur.user_id = aa.user_id
           and ur.role_code = aa.assignment_type

        where a.candidate_id = p_profile_id

          and a.status <> 'draft'

          and aa.user_id = (select auth.uid())
          and aa.is_active = true

          and aa.assignment_type in (
              'evaluator',
              'observer'
          )

          and (
              select private.has_permission(
                  'profiles.read.assigned'
              )
          )
    );
$function$;

revoke all on function private.can_read_assigned_profile(uuid)
from public, anon;

grant execute on function private.can_read_assigned_profile(uuid)
to authenticated;


-- ============================================================
-- 5. RENFORCER L'ACCÈS AUX DOSSIERS ATTRIBUÉS
-- ============================================================

create or replace function private.can_review_application(
    p_application_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
    select exists (
        select 1
        from public.applications as a
        where a.id = p_application_id
          and (
              -- Accès global des administrateurs autorisés.
              (
                  select private.has_permission(
                      'applications.read.all'
                  )
              )

              or

              -- Accès limité aux dossiers attribués.
              (
                  (
                      select private.has_permission(
                          'applications.read.assigned'
                      )
                  )

                  and exists (
                      select 1
                      from public.application_assignments as aa

                      inner join public.user_roles as ur
                          on ur.user_id = aa.user_id
                         and ur.role_code = aa.assignment_type

                      where aa.application_id = a.id
                        and aa.user_id = (select auth.uid())
                        and aa.is_active = true
                        and aa.assignment_type in (
                            'evaluator',
                            'observer'
                        )
                        and a.status <> 'draft'
                  )
              )
          )
    );
$function$;

revoke all on function private.can_review_application(uuid)
from public, anon;

grant execute on function private.can_review_application(uuid)
to authenticated;


-- ============================================================
-- 6. RENFORCER LES DROITS D'ÉVALUATION
-- ============================================================

create or replace function private.can_evaluate_application(
    p_application_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
    select exists (
        select 1
        from public.applications as a
        where a.id = p_application_id
          and a.status = 'under_review'

          and (
              select private.has_permission(
                  'applications.evaluate'
              )
          )

          and (
              -- Administrateurs ayant un accès global.
              (
                  select private.has_permission(
                      'applications.read.all'
                  )
              )

              or

              -- Évaluateur affecté au dossier.
              (
                  (
                      select private.has_permission(
                          'applications.read.assigned'
                      )
                  )

                  and exists (
                      select 1
                      from public.application_assignments as aa

                      inner join public.user_roles as ur
                          on ur.user_id = aa.user_id
                         and ur.role_code = 'evaluator'

                      where aa.application_id = a.id
                        and aa.user_id = (select auth.uid())
                        and aa.assignment_type = 'evaluator'
                        and aa.is_active = true
                  )
              )
          )
    );
$function$;

revoke all on function private.can_evaluate_application(uuid)
from public, anon;

grant execute on function private.can_evaluate_application(uuid)
to authenticated;


-- ============================================================
-- 7. RENFORCER L'ACCÈS AUX CRITÈRES D'ÉVALUATION
-- ============================================================

create or replace function private.can_evaluate_offer(
    p_offer_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
    select
        (
            select private.has_permission('offers.manage')
        )

        or

        (
            (
                select private.has_permission(
                    'applications.evaluate'
                )
            )

            and (
                select private.has_permission(
                    'applications.read.assigned'
                )
            )

            and exists (
                select 1
                from public.applications as a

                inner join public.application_assignments as aa
                    on aa.application_id = a.id

                inner join public.user_roles as ur
                    on ur.user_id = aa.user_id
                   and ur.role_code = 'evaluator'

                where a.offer_id = p_offer_id
                  and a.status = 'under_review'
                  and aa.user_id = (select auth.uid())
                  and aa.assignment_type = 'evaluator'
                  and aa.is_active = true
            )
        );
$function$;

revoke all on function private.can_evaluate_offer(uuid)
from public, anon;

grant execute on function private.can_evaluate_offer(uuid)
to authenticated;


-- ============================================================
-- 8. METTRE À JOUR LA POLITIQUE RLS DES PROFILS
-- ============================================================

drop policy if exists profiles_select_own_or_authorized
on public.profiles;

create policy profiles_select_own_or_authorized
on public.profiles
for select
to authenticated
using (
    -- Chaque utilisateur peut consulter son propre profil.
    id = (select auth.uid())

    or

    -- Les administrateurs disposant de l'accès global.
    (
        select private.has_permission('profiles.read.all')
    )

    or

    -- Les agents peuvent consulter uniquement les profils
    -- liés à leurs dossiers actifs.
    (
        select private.can_read_assigned_profile(id)
    )
);


-- ============================================================
-- FIN DE LA MIGRATION 007
-- ============================================================

commit;