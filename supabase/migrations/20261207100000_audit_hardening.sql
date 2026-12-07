-- ============================================================
-- MODULE I : JOURNAL D'AUDIT (cahier des charges §5.9, REC-14)
--
-- Cette migration complète la table public.audit_logs (migration 006)
-- sans la remplacer :
--
--   1. colonnes « résultat » (outcome) et « contexte technique » (context) ;
--   2. immuabilité réelle du journal : aucune modification, suppression ou
--      vidage, y compris par service_role et par le propriétaire des tables ;
--   3. journalisation des lectures sensibles (consultation d'un dossier,
--      téléchargement d'une pièce, du reçu, du dossier PDF) ;
--   4. journalisation des connexions du personnel ;
--   5. consultation filtrée et paginée du journal.
--
-- Hypothèses provisoires (voir docs/DECISIONS_CLIENT.md, D10 et D21) :
--   - l'adresse IP est conservée tronquée (calculée par l'API) ;
--   - aucune purge du journal n'est prévue tant que D10 est ouverte.
-- ============================================================


-- ============================================================
-- 1. COLONNES RÉSULTAT ET CONTEXTE
-- ============================================================

alter table public.audit_logs
    add column outcome text not null default 'success',
    add column context jsonb not null default '{}'::jsonb;

alter table public.audit_logs
    add constraint audit_logs_outcome_check
        check (outcome in ('success', 'denied')),
    add constraint audit_logs_context_check
        check (
            pg_catalog.jsonb_typeof(context) = 'object'
            and pg_catalog.octet_length(context::text) <= 1000
        );

create index audit_logs_denied_idx
    on public.audit_logs(created_at desc)
    where outcome <> 'success';


-- ============================================================
-- 2. IMMUABILITÉ DU JOURNAL
-- ============================================================

create or replace function private.prevent_audit_log_change()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    raise exception using
        errcode = '42501',
        message = 'Le journal d''audit est en lecture seule : '
                  'aucune modification ni suppression n''est possible.';
end;
$function$;

revoke all on function private.prevent_audit_log_change()
    from public, anon, authenticated;

create trigger audit_logs_no_update_delete
before update or delete on public.audit_logs
for each row
execute function private.prevent_audit_log_change();

create trigger audit_logs_no_truncate
before truncate on public.audit_logs
for each statement
execute function private.prevent_audit_log_change();

-- Défense en profondeur : même la clé service_role n'écrit pas
-- directement dans le journal. Toutes les écritures passent par des
-- fonctions SECURITY DEFINER (private.write_audit_log, triggers, et les
-- fonctions ci-dessous).
revoke insert, update, delete, truncate
on public.audit_logs
from anon, authenticated, service_role;

-- Conséquence assumée : un compte qui possède des entrées dans le
-- journal ne peut pas être supprimé de auth.users (la clé étrangère
-- actor_id tente un UPDATE, refusé). Un compte se désactive
-- (admin_set_staff_account_active) ; la suppression des données
-- personnelles relève de la décision D10.


-- ============================================================
-- 3. JOURNALISATION DES ACCÈS AUX DOSSIERS
-- ============================================================

-- p_event : viewed | document_downloaded | receipt_downloaded
--           | dossier_downloaded
--
-- Retour :
--   'recorded' : accès du personnel autorisé, inscrit au journal ;
--   'denied'   : accès du personnel refusé, inscrit au journal ;
--   'skipped'  : rien d'inscrit (le candidat qui consulte son propre
--                dossier, ou un compte sans rôle du personnel).
--
-- L'acteur est toujours auth.uid() : il ne peut pas être falsifié.
-- p_context est filtré (seules les clés ip et user_agent, tronquées, sont
-- retenues) ; il est fourni par le serveur d'application et reste une
-- information indicative.

create or replace function public.record_access_event(
    p_event text,
    p_application_id uuid,
    p_document_id uuid default null,
    p_context jsonb default '{}'::jsonb
)
returns text
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_action text;
    v_is_owner boolean;
    v_is_staff boolean;
    v_allowed boolean;
    v_reason text;
    v_context jsonb;
    v_entity_type text;
    v_entity_id uuid;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if p_application_id is null then
        raise exception 'La candidature est obligatoire.';
    end if;

    v_action := case p_event
        when 'viewed' then 'application.viewed'
        when 'document_downloaded' then 'application.document_downloaded'
        when 'receipt_downloaded' then 'application.receipt_downloaded'
        when 'dossier_downloaded' then 'application.dossier_downloaded'
        else null
    end;

    if v_action is null then
        raise exception 'Type d''événement d''accès inconnu.';
    end if;

    if (p_event = 'document_downloaded') <> (p_document_id is not null) then
        raise exception
            'Le document est obligatoire pour un téléchargement de pièce, '
            'et interdit pour les autres événements.';
    end if;

    select exists (
        select 1
        from public.applications as a
        where a.id = p_application_id
          and a.candidate_id = v_actor_id
    )
    into v_is_owner;

    if v_is_owner then
        return 'skipped';
    end if;

    -- Personnel : tout compte possédant un rôle autre que « candidate »,
    -- même désactivé (une tentative d'un compte désactivé doit rester
    -- visible dans le journal).
    select exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = v_actor_id
          and ur.role_code <> 'candidate'
    )
    into v_is_staff;

    if not v_is_staff then
        return 'skipped';
    end if;

    v_allowed := (select private.can_access_application(p_application_id));

    if not v_allowed then
        v_reason := 'no_access';
    elsif p_document_id is not null and not exists (
        select 1
        from public.application_documents as d
        where d.id = p_document_id
          and d.application_id = p_application_id
    ) then
        v_allowed := false;
        v_reason := 'document_mismatch';
    end if;

    v_context := pg_catalog.jsonb_strip_nulls(
        pg_catalog.jsonb_build_object(
            'ip',
            pg_catalog.left(
                nullif(p_context ->> 'ip', ''), 45
            ),
            'user_agent',
            pg_catalog.left(
                nullif(p_context ->> 'user_agent', ''), 200
            )
        )
    );

    if p_document_id is not null then
        v_entity_type := 'application_document';
        v_entity_id := p_document_id;
    else
        v_entity_type := 'application';
        v_entity_id := p_application_id;
    end if;

    insert into public.audit_logs (
        actor_id,
        actor_type,
        action,
        entity_type,
        entity_id,
        outcome,
        metadata,
        context
    )
    values (
        v_actor_id,
        'user',
        v_action,
        v_entity_type,
        v_entity_id,
        case when v_allowed then 'success' else 'denied' end,
        pg_catalog.jsonb_strip_nulls(
            pg_catalog.jsonb_build_object(
                'application_id', p_application_id,
                'reason', v_reason
            )
        ),
        v_context
    );

    return case when v_allowed then 'recorded' else 'denied' end;
end;
$function$;

revoke all on function public.record_access_event(text, uuid, uuid, jsonb)
    from public, anon, authenticated;

grant execute on function public.record_access_event(text, uuid, uuid, jsonb)
    to authenticated;


-- ============================================================
-- 4. JOURNALISATION DES CONNEXIONS DU PERSONNEL
-- ============================================================

-- Supabase Auth traite la connexion sans passer par ce backend : le
-- client doit appeler cette fonction (route POST /api/admin/session/login-event)
-- juste après une connexion réussie. Sans appel, aucune trace n'existe.
--
-- Retour : true si un événement a été inscrit ; false sinon (compte sans
-- rôle du personnel, ou événement identique inscrit il y a moins de 60 s).

create or replace function public.record_staff_login(
    p_context jsonb default '{}'::jsonb
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_actor_id uuid;
    v_is_active boolean;
begin
    v_actor_id := (select auth.uid());

    if v_actor_id is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = v_actor_id
          and ur.role_code <> 'candidate'
    ) then
        return false;
    end if;

    if exists (
        select 1
        from public.audit_logs as l
        where l.actor_id = v_actor_id
          and l.action = 'auth.staff_login'
          and l.created_at > now() - interval '60 seconds'
    ) then
        return false;
    end if;

    v_is_active := not exists (
        select 1
        from public.staff_account_status as s
        where s.user_id = v_actor_id
          and s.is_active = false
    );

    insert into public.audit_logs (
        actor_id,
        actor_type,
        action,
        entity_type,
        entity_id,
        outcome,
        context
    )
    values (
        v_actor_id,
        'user',
        'auth.staff_login',
        'user',
        v_actor_id,
        case when v_is_active then 'success' else 'denied' end,
        pg_catalog.jsonb_strip_nulls(
            pg_catalog.jsonb_build_object(
                'ip',
                pg_catalog.left(nullif(p_context ->> 'ip', ''), 45),
                'user_agent',
                pg_catalog.left(
                    nullif(p_context ->> 'user_agent', ''), 200
                )
            )
        )
    );

    return true;
end;
$function$;

revoke all on function public.record_staff_login(jsonb)
    from public, anon, authenticated;

grant execute on function public.record_staff_login(jsonb)
    to authenticated;


-- ============================================================
-- 5. CONSULTATION FILTRÉE DU JOURNAL
-- ============================================================

-- SECURITY INVOKER : la RLS audit_logs_read_authorized s'applique en
-- plus du contrôle explicite de la permission audit_logs.read.

create or replace function public.admin_list_audit_logs(
    p_actor_id uuid default null,
    p_action text default null,
    p_entity_type text default null,
    p_entity_id uuid default null,
    p_outcome text default null,
    p_from timestamptz default null,
    p_to timestamptz default null,
    p_limit integer default 50,
    p_offset integer default 0
)
returns table (
    id bigint,
    created_at timestamptz,
    actor_id uuid,
    actor_type text,
    action text,
    entity_type text,
    entity_id uuid,
    outcome text,
    metadata jsonb,
    context jsonb,
    total_count bigint
)
language plpgsql
stable
security invoker
set search_path = ''
as $function$
#variable_conflict use_column
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (select private.has_permission('audit_logs.read')) then
        raise exception using
            errcode = '42501',
            message = 'Vous n''êtes pas autorisé à consulter le journal.';
    end if;

    if p_limit is null or p_limit < 1 or p_limit > 200 then
        raise exception 'La limite doit être comprise entre 1 et 200.';
    end if;

    if p_offset is null or p_offset < 0 then
        raise exception 'Le décalage doit être positif ou nul.';
    end if;

    if p_outcome is not null and p_outcome not in ('success', 'denied') then
        raise exception 'Résultat invalide.';
    end if;

    if p_from is not null and p_to is not null and p_from > p_to then
        raise exception 'La date de début doit précéder la date de fin.';
    end if;

    return query
    select
        l.id,
        l.created_at,
        l.actor_id,
        l.actor_type,
        l.action,
        l.entity_type,
        l.entity_id,
        l.outcome,
        l.metadata,
        l.context,
        pg_catalog.count(*) over ()
    from public.audit_logs as l
    where (p_actor_id is null or l.actor_id = p_actor_id)
      and (p_action is null or l.action = p_action)
      and (p_entity_type is null or l.entity_type = p_entity_type)
      and (p_entity_id is null or l.entity_id = p_entity_id)
      and (p_outcome is null or l.outcome = p_outcome)
      and (p_from is null or l.created_at >= p_from)
      and (p_to is null or l.created_at <= p_to)
    order by l.created_at desc, l.id desc
    limit p_limit
    offset p_offset;
end;
$function$;

revoke all on function public.admin_list_audit_logs(
    uuid, text, text, uuid, text, timestamptz, timestamptz, integer, integer
) from public, anon, authenticated;

grant execute on function public.admin_list_audit_logs(
    uuid, text, text, uuid, text, timestamptz, timestamptz, integer, integer
) to authenticated;
