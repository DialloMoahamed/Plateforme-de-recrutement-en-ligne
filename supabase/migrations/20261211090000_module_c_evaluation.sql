-- ============================================================
-- MODULE C — Évaluation et notation (backend)
--
-- Migration ADDITIVE : aucune ancienne migration n'est modifiée,
-- aucune donnée n'est supprimée ni convertie.
--
-- Décision client : l'évaluation est ouverte aux statuts
-- `under_review` ET `admissible`. La liste est portée par UNE SEULE
-- fonction (private.evaluation_open_statuses) ; toutes les vérifications
-- (fonctions, déclencheurs, politiques RLS, API) en dérivent.
--
-- Le module C ne change jamais un statut et n'enregistre aucune décision.
-- Aucune condition d'évaluation n'est ajoutée à la matrice des transitions
-- ni à change_application_status (D04/D05 restent ouvertes).
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 1. SOURCE UNIQUE DE LA FENÊTRE D'ÉVALUATION
-- ------------------------------------------------------------

create or replace function private.evaluation_open_statuses()
returns text[]
language sql
immutable
set search_path = ''
as $function$
    select array['under_review', 'admissible']::text[];
$function$;

revoke all on function private.evaluation_open_statuses()
    from public, anon;
grant execute on function private.evaluation_open_statuses()
    to authenticated;

create or replace function private.is_evaluation_window_open(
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
          and a.status = any (private.evaluation_open_statuses())
    );
$function$;

revoke all on function private.is_evaluation_window_open(uuid)
    from public, anon, authenticated;

-- ------------------------------------------------------------
-- 2. PERMISSION DE LA VUE COMPARATIVE (D12 provisoire)
-- ------------------------------------------------------------
-- Moindre privilège : un évaluateur ne voit que ses propres évaluations.
-- La comparaison entre évaluateurs est réservée aux administrateurs.

insert into public.permissions (code, name, description)
values (
    'evaluations.compare',
    'Comparer les évaluations',
    'Consulter les évaluations de tous les évaluateurs (notes, appréciations, écarts) et le tableau comparatif d''une offre.'
)
on conflict (code) do nothing;

insert into public.role_permissions (role_code, permission_code)
values
    ('super_admin', 'evaluations.compare'),
    ('recruitment_admin', 'evaluations.compare')
on conflict (role_code, permission_code) do nothing;

-- ------------------------------------------------------------
-- 3. COLONNES ADDITIVES
-- ------------------------------------------------------------

alter table public.evaluation_criteria
    add column if not exists is_active boolean not null default true;

alter table public.evaluations
    add column if not exists revision_no integer not null default 1;

alter table public.evaluations
    add constraint evaluations_revision_no_check check (revision_no >= 1);

-- ------------------------------------------------------------
-- 4. HISTORIQUE DES RÉVISIONS (immuable)
-- ------------------------------------------------------------

create table public.evaluation_revisions (
    id uuid primary key default gen_random_uuid(),
    evaluation_id uuid not null
        references public.evaluations(id) on delete restrict,
    application_id uuid not null
        references public.applications(id) on delete restrict,
    evaluator_id uuid not null
        references auth.users(id) on delete restrict,
    revision_no integer not null check (revision_no >= 1),
    submitted_at timestamptz not null,
    overall_comment text,
    scores jsonb not null,
    total_score numeric(12, 2) not null,
    max_total_points numeric(12, 2) not null,
    created_at timestamptz not null default now(),
    unique (evaluation_id, revision_no),
    constraint evaluation_revisions_scores_check
        check (jsonb_typeof(scores) = 'array')
);

create index evaluation_revisions_application_idx
    on public.evaluation_revisions(application_id, evaluator_id);

alter table public.evaluation_revisions enable row level security;
-- Aucune politique, aucun droit direct : lecture par fonctions filtrées.
revoke all on public.evaluation_revisions from anon, authenticated;

create or replace function private.prevent_evaluation_revision_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    raise exception
        'L''historique des révisions d''évaluation est immuable.';
end;
$function$;

revoke all on function private.prevent_evaluation_revision_change()
    from public, anon, authenticated;

create trigger evaluation_revisions_immutable
before update or delete on public.evaluation_revisions
for each row
execute function private.prevent_evaluation_revision_change();

create trigger evaluation_revisions_no_truncate
before truncate on public.evaluation_revisions
for each statement
execute function private.prevent_evaluation_revision_change();

-- Instantané pris à CHAQUE soumission : la version soumise est conservée
-- même si l'évaluation est ensuite rouverte puis modifiée.
create or replace function private.snapshot_evaluation_revision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_snapshot jsonb;
    v_scores jsonb;
    v_total numeric(12, 2);
    v_max numeric(12, 2);
begin
    if old.status = 'draft' and new.status = 'submitted' then

        select a.evaluation_criteria_snapshot
        into v_snapshot
        from public.applications as a
        where a.id = new.application_id;

        select
            coalesce(
                jsonb_agg(
                    jsonb_build_object(
                        'criterion_id', es.criterion_id,
                        'score', es.score,
                        'comment', es.comment
                    )
                    order by es.criterion_id
                ),
                '[]'::jsonb
            ),
            coalesce(sum(es.score), 0)
        into v_scores, v_total
        from public.evaluation_scores as es
        where es.evaluation_id = new.id;

        select coalesce(sum((c ->> 'max_points')::numeric), 0)
        into v_max
        from jsonb_array_elements(coalesce(v_snapshot, '[]'::jsonb)) as c;

        insert into public.evaluation_revisions (
            evaluation_id, application_id, evaluator_id, revision_no,
            submitted_at, overall_comment, scores, total_score,
            max_total_points
        )
        values (
            new.id, new.application_id, new.evaluator_id, new.revision_no,
            new.submitted_at, new.overall_comment, v_scores, v_total, v_max
        );
    end if;

    return null;
end;
$function$;

revoke all on function private.snapshot_evaluation_revision()
    from public, anon, authenticated;

create trigger evaluations_snapshot_revision
after update of status on public.evaluations
for each row
execute function private.snapshot_evaluation_revision();

-- Rétro-remplissage : les évaluations DÉJÀ soumises reçoivent leur
-- révision 1 (aucune donnée existante n'est modifiée).
insert into public.evaluation_revisions (
    evaluation_id, application_id, evaluator_id, revision_no,
    submitted_at, overall_comment, scores, total_score, max_total_points
)
select
    e.id, e.application_id, e.evaluator_id, e.revision_no,
    e.submitted_at, e.overall_comment,
    coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'criterion_id', es.criterion_id,
                'score', es.score,
                'comment', es.comment
            )
            order by es.criterion_id
        )
        from public.evaluation_scores as es
        where es.evaluation_id = e.id
    ), '[]'::jsonb),
    coalesce((
        select sum(es.score)
        from public.evaluation_scores as es
        where es.evaluation_id = e.id
    ), 0),
    coalesce((
        select sum((c ->> 'max_points')::numeric)
        from public.applications as a
        cross join lateral jsonb_array_elements(
            coalesce(a.evaluation_criteria_snapshot, '[]'::jsonb)
        ) as c
        where a.id = e.application_id
    ), 0)
from public.evaluations as e
where e.status = 'submitted'
on conflict (evaluation_id, revision_no) do nothing;

-- ------------------------------------------------------------
-- 5. IDEMPOTENCE DES DEMANDES
-- ------------------------------------------------------------

create table public.evaluation_requests (
    request_id uuid primary key,
    user_id uuid not null references auth.users(id) on delete cascade,
    operation text not null,
    application_id uuid,
    payload_hash text not null,
    result jsonb not null,
    created_at timestamptz not null default now()
);

alter table public.evaluation_requests enable row level security;
revoke all on public.evaluation_requests from anon, authenticated;

-- ------------------------------------------------------------
-- 6. FONCTIONS EXISTANTES PATCHÉES (définitions réelles extraites
--    par pg_get_functiondef puis modifiées, pas réécrites de mémoire)
-- ------------------------------------------------------------

-- 6.1 Fenêtre d'évaluation (source unique) et exclusion de l'auto-évaluation.
CREATE OR REPLACE FUNCTION private.can_evaluate_application(p_application_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    select exists (
        select 1
        from public.applications as a
        where a.id = p_application_id
          and a.status = any (private.evaluation_open_statuses())

          -- Un agent n'évalue jamais sa propre candidature.
          and a.candidate_id is distinct from (select auth.uid())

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

-- 6.2 Réouverture contrôlée d'une évaluation soumise (révision).
CREATE OR REPLACE FUNCTION private.validate_evaluation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_criteria_count integer;
    v_scores_count integer;
begin
    if tg_op = 'INSERT' then

        if new.evaluator_id is distinct from (select auth.uid())
           or new.status <> 'draft'
           or new.submitted_at is not null then
            raise exception
                'Une évaluation doit être créée par son évaluateur sous forme de brouillon.';
        end if;

        if not (select private.can_evaluate_application(new.application_id)) then
            raise exception
                'Vous ne pouvez pas évaluer cette candidature.';
        end if;

        return new;
    end if;

    -- Une évaluation soumise devient définitivement immuable.
    if old.status <> 'draft' then

        -- Seule exception : la réouverture (révision) par son évaluateur,
        -- tant que la fenêtre d'évaluation est ouverte. La version soumise
        -- est déjà conservée dans evaluation_revisions.
        if old.status = 'submitted'
           and new.status = 'draft'
           and new.id is not distinct from old.id
           and new.application_id is not distinct from old.application_id
           and new.evaluator_id is not distinct from old.evaluator_id
           and new.created_at is not distinct from old.created_at then

            if old.evaluator_id is distinct from (select auth.uid())
               or not (select private.can_evaluate_application(old.application_id)) then
                raise exception
                    'Vous n''êtes pas autorisé à réviser cette évaluation.';
            end if;

            new.revision_no := old.revision_no + 1;
            new.submitted_at := null;
            new.updated_at := pg_catalog.now();

            return new;
        end if;

        raise exception
            'Une évaluation soumise ne peut plus être modifiée.';
    end if;

    if new.revision_no is distinct from old.revision_no then
        raise exception
            'Le numéro de révision est géré automatiquement.';
    end if;

    if new.id is distinct from old.id
       or new.application_id is distinct from old.application_id
       or new.evaluator_id is distinct from old.evaluator_id
       or new.created_at is distinct from old.created_at then
        raise exception
            'Les informations principales de l''évaluation sont immuables.';
    end if;

    if old.evaluator_id is distinct from (select auth.uid())
       or not (select private.can_evaluate_application(old.application_id)) then
        raise exception
            'Vous n''êtes pas autorisé à modifier cette évaluation.';
    end if;

    if new.status = 'submitted' then

        select jsonb_array_length(a.evaluation_criteria_snapshot)
        into v_criteria_count
        from public.applications as a
        where a.id = old.application_id;

        select count(*)::integer
        into v_scores_count
        from public.evaluation_scores as es
        where es.evaluation_id = old.id;

        if v_scores_count <> v_criteria_count then
            raise exception
                'Tous les critères doivent être notés avant de soumettre l''évaluation.';
        end if;

        new.submitted_at := pg_catalog.clock_timestamp();

    elsif new.status = 'draft' then

        if new.submitted_at is distinct from old.submitted_at then
            raise exception
                'La date de soumission est gérée automatiquement.';
        end if;

    else
        raise exception
            'Statut d''évaluation non autorisé.';
    end if;

    new.updated_at := pg_catalog.now();

    return new;
end;
$function$;

-- 6.3 Critère et barème contrôlés sur la grille figée de la candidature.
CREATE OR REPLACE FUNCTION private.validate_evaluation_score()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_evaluator_id uuid;
    v_evaluation_status text;
    v_application_id uuid;
    v_offer_id uuid;
    v_max_points numeric(10, 2);
begin
    select
        e.evaluator_id,
        e.status,
        e.application_id,
        a.offer_id
    into
        v_evaluator_id,
        v_evaluation_status,
        v_application_id,
        v_offer_id
    from public.evaluations as e
    inner join public.applications as a
        on a.id = e.application_id
    where e.id = new.evaluation_id;

    if not found then
        raise exception 'Évaluation introuvable.';
    end if;

    if v_evaluation_status <> 'draft' then
        raise exception
            'Les notes d''une évaluation soumise ne peuvent plus être modifiées.';
    end if;

    if v_evaluator_id is distinct from (select auth.uid())
       or not (select private.can_evaluate_application(v_application_id)) then
        raise exception
            'Vous n''êtes pas autorisé à noter cette candidature.';
    end if;

    -- La grille de référence est celle figée sur la candidature : un
    -- changement ultérieur de la grille de l'offre n'a aucun effet rétroactif.
    select (c ->> 'max_points')::numeric
    into v_max_points
    from public.applications as a
    cross join lateral jsonb_array_elements(
        coalesce(a.evaluation_criteria_snapshot, '[]'::jsonb)
    ) as c
    where a.id = v_application_id
      and (c ->> 'id')::uuid = new.criterion_id;

    if not found then
        raise exception
            'Ce critère ne correspond pas à l''offre évaluée.';
    end if;

    if new.score < 0 or new.score > v_max_points then
        raise exception
            'La note doit être comprise entre zéro et % points.',
            v_max_points;
    end if;

    new.updated_at := pg_catalog.now();

    return new;
end;
$function$;

-- 6.4 La copie figée ne contient que les critères actifs.
CREATE OR REPLACE FUNCTION private.snapshot_application_evaluation_criteria()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
    if old.status = 'draft'
       and new.status = 'submitted' then

        select coalesce(
            jsonb_agg(
                jsonb_build_object(
                    'id', ec.id,
                    'criterion_key', ec.criterion_key,
                    'title', ec.title,
                    'description', ec.description,
                    'max_points', ec.max_points,
                    'display_order', ec.display_order
                )
                order by ec.display_order
            ),
            '[]'::jsonb
        )
        into new.evaluation_criteria_snapshot
        from public.evaluation_criteria as ec
        where ec.offer_id = new.offer_id
          and ec.is_active;

        if jsonb_array_length(new.evaluation_criteria_snapshot) = 0 then
            raise exception
                'Aucun critère d''évaluation n''est disponible pour cette offre.';
        end if;

    elsif old.evaluation_criteria_snapshot
          is distinct from new.evaluation_criteria_snapshot then

        raise exception
            'La grille d''évaluation d''une candidature ne peut pas être modifiée.';
    end if;

    return new;
end;
$function$;

-- 6.5 Lecture de la grille : même fenêtre d'évaluation (source unique).
CREATE OR REPLACE FUNCTION private.can_evaluate_offer(p_offer_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
                  and a.status = any (private.evaluation_open_statuses())
                  and aa.user_id = (select auth.uid())
                  and aa.assignment_type = 'evaluator'
                  and aa.is_active = true
            )
        );
$function$;
-- ------------------------------------------------------------
-- 7. CONFIDENTIALITÉ : lecture directe réservée à l'auteur et aux
--    habilités à comparer (un évaluateur ne voit jamais les autres)
-- ------------------------------------------------------------

drop policy evaluations_read_owner_or_admin on public.evaluations;

create policy evaluations_read_owner_or_comparator
on public.evaluations
for select
to authenticated
using (
    evaluator_id = (select auth.uid())
    or (select private.has_permission('evaluations.compare'))
);

drop policy evaluation_scores_read_owner_or_admin on public.evaluation_scores;

create policy evaluation_scores_read_owner_or_comparator
on public.evaluation_scores
for select
to authenticated
using (
    exists (
        select 1
        from public.evaluations as e
        where e.id = evaluation_id
          and (
              e.evaluator_id = (select auth.uid())
              or (select private.has_permission('evaluations.compare'))
          )
    )
);

-- ------------------------------------------------------------
-- 8. GRILLE : verrouillage dès la première candidature soumise (D37)
--    En plus du verrou existant (offre en brouillon uniquement).
-- ------------------------------------------------------------

create or replace function private.guard_evaluation_criteria_no_submission()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_offer_id uuid;
begin
    if tg_op = 'DELETE' then
        v_offer_id := old.offer_id;
    else
        v_offer_id := new.offer_id;
    end if;

    if exists (
        select 1
        from public.applications as a
        where a.offer_id = v_offer_id
          and a.status <> 'draft'
    ) then
        raise exception
            'La grille d''évaluation est verrouillée : une candidature a déjà été soumise pour cette offre.';
    end if;

    if tg_op = 'DELETE' then
        return old;
    end if;

    return new;
end;
$function$;

revoke all on function private.guard_evaluation_criteria_no_submission()
    from public, anon, authenticated;

create trigger evaluation_criteria_no_submission
before insert or update or delete on public.evaluation_criteria
for each row
execute function private.guard_evaluation_criteria_no_submission();

-- L'audit des modifications de grille est déjà assuré par le déclencheur
-- existant evaluation_criteria_audit (action offer.evaluation_criteria.*) :
-- aucun second système n'est créé.

-- ------------------------------------------------------------
-- 9. OUTILS INTERNES (audit, refus, idempotence)
-- ------------------------------------------------------------

create or replace function private.eval_audit(
    p_action text,
    p_entity_type text,
    p_entity_id uuid,
    p_outcome text,
    p_metadata jsonb,
    p_context jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
    -- Le journal ne reçoit JAMAIS le texte des appréciations ni des
    -- observations : uniquement des identifiants et des codes.
    insert into public.audit_logs (
        actor_id, actor_type, action, entity_type, entity_id,
        outcome, metadata, context
    )
    values (
        (select auth.uid()), 'user', p_action, p_entity_type, p_entity_id,
        p_outcome,
        pg_catalog.jsonb_strip_nulls(coalesce(p_metadata, '{}'::jsonb)),
        pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
            'ip', pg_catalog.left(nullif(p_context ->> 'ip', ''), 45),
            'user_agent',
                pg_catalog.left(nullif(p_context ->> 'user_agent', ''), 200)))
    );
end;
$function$;

revoke all on function private.eval_audit(text, text, uuid, text, jsonb, jsonb)
    from public, anon, authenticated;

-- Refus métier : journalisé (denied) puis RETOURNÉ, jamais levé,
-- afin que la trace survive à la transaction.
create or replace function private.eval_refuse(
    p_action text,
    p_entity_type text,
    p_entity_id uuid,
    p_code text,
    p_message text,
    p_metadata jsonb,
    p_context jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
begin
    perform private.eval_audit(
        p_action, p_entity_type, p_entity_id, 'denied',
        coalesce(p_metadata, '{}'::jsonb)
            || pg_catalog.jsonb_build_object('code', p_code),
        p_context);

    return pg_catalog.jsonb_build_object(
        'ok', false, 'code', p_code, 'message', p_message);
end;
$function$;

revoke all on function private.eval_refuse(text, text, uuid, text, text, jsonb, jsonb)
    from public, anon, authenticated;

-- Rejeu d'une demande déjà traitée (null = demande nouvelle).
create or replace function private.eval_replay(
    p_request_id uuid,
    p_operation text,
    p_hash text,
    p_application_id uuid,
    p_context jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_prev public.evaluation_requests%rowtype;
begin
    if p_request_id is null then
        return null;
    end if;

    select * into v_prev
    from public.evaluation_requests
    where request_id = p_request_id;

    if not found then
        return null;
    end if;

    if v_prev.user_id = (select auth.uid())
       and v_prev.operation = p_operation
       and v_prev.payload_hash = p_hash then
        return v_prev.result || pg_catalog.jsonb_build_object('replayed', true);
    end if;

    return private.eval_refuse(
        'evaluation.request_refused', 'application', p_application_id,
        'request_id_conflict',
        'Cet identifiant de demande a déjà servi pour une autre opération.',
        pg_catalog.jsonb_build_object('operation', p_operation), p_context);
end;
$function$;

revoke all on function private.eval_replay(uuid, text, text, uuid, jsonb)
    from public, anon, authenticated;

-- Vérifications communes d'écriture : dossier visible (sinon 404
-- uniforme), pas d'auto-évaluation, fenêtre ouverte, droit d'évaluer.
-- Verrouille la candidature (FOR SHARE) : un changement de statut
-- concurrent (FOR UPDATE) attend ; la saisie voit alors le nouveau statut.
create or replace function private.eval_write_preflight(
    p_action text,
    p_application_id uuid,
    p_request_id uuid,
    p_context jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_status text;
    v_candidate uuid;
    v_meta jsonb := pg_catalog.jsonb_build_object('request_id', p_request_id);
begin
    if not (select private.can_review_application(p_application_id)) then
        return private.eval_refuse(
            p_action, 'application', p_application_id, 'not_found',
            'Candidature introuvable.', v_meta, p_context);
    end if;

    select a.status, a.candidate_id
    into v_status, v_candidate
    from public.applications as a
    where a.id = p_application_id
    for share;

    if not found then
        return private.eval_refuse(
            p_action, 'application', p_application_id, 'not_found',
            'Candidature introuvable.', v_meta, p_context);
    end if;

    if v_candidate = v_uid then
        return private.eval_refuse(
            p_action, 'application', p_application_id, 'own_application',
            'Vous ne pouvez pas évaluer votre propre candidature.',
            v_meta, p_context);
    end if;

    if not (v_status = any (private.evaluation_open_statuses())) then
        return private.eval_refuse(
            p_action, 'application', p_application_id, 'window_closed',
            'L''évaluation n''est pas ouverte pour cette candidature (statut actuel : '
                || v_status || ').',
            v_meta || pg_catalog.jsonb_build_object('status', v_status),
            p_context);
    end if;

    if not (select private.can_evaluate_application(p_application_id)) then
        return private.eval_refuse(
            p_action, 'application', p_application_id, 'forbidden',
            'Vous n''êtes pas autorisé à évaluer cette candidature.',
            v_meta, p_context);
    end if;

    return null;
end;
$function$;

revoke all on function private.eval_write_preflight(text, uuid, uuid, jsonb)
    from public, anon, authenticated;

-- ------------------------------------------------------------
-- 10. SAISIE D'UNE ÉVALUATION (brouillon + soumission)
-- ------------------------------------------------------------

create or replace function public.save_evaluation(
    p_application_id uuid,
    p_scores jsonb,
    p_overall_comment text default null,
    p_submit boolean default false,
    p_expected_revision integer default null,
    p_request_id uuid default null,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_pre jsonb;
    v_snapshot jsonb;
    v_hash text;
    v_eval public.evaluations%rowtype;
    v_item jsonb;
    v_crit uuid;
    v_score numeric;
    v_max numeric;
    v_has_comment boolean;
    v_ids uuid[] := '{}';
    v_crit_count integer;
    v_existing integer;
    v_missing integer;
    v_scores_count integer;
    v_result jsonb;
    v_meta jsonb;
    v_refuse constant text := 'evaluation.save_refused';
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    -- ----- Erreurs de saisie : levées -----
    if p_application_id is null then
        raise exception 'Identifiant de candidature obligatoire.';
    end if;

    if p_scores is null or pg_catalog.jsonb_typeof(p_scores) <> 'array' then
        raise exception 'Le champ scores doit être une liste.';
    end if;

    if pg_catalog.jsonb_array_length(p_scores) > 100 then
        raise exception 'Trop de notes dans une même demande (100 au plus).';
    end if;

    if p_overall_comment is not null
       and pg_catalog.char_length(p_overall_comment) > 4000 then
        raise exception 'L''appréciation générale ne peut dépasser 4000 caractères.';
    end if;

    for v_item in select value from pg_catalog.jsonb_array_elements(p_scores)
    loop
        if pg_catalog.jsonb_typeof(v_item) <> 'object' then
            raise exception 'Chaque note doit être un objet.';
        end if;

        if exists (
            select 1 from pg_catalog.jsonb_object_keys(v_item) as k
            where k not in ('criterion_id', 'score', 'comment')
        ) then
            raise exception 'Champ non reconnu dans une note.';
        end if;

        if coalesce(pg_catalog.jsonb_typeof(v_item -> 'criterion_id'), '') <> 'string'
           or (v_item ->> 'criterion_id') !~*
              '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
            raise exception 'Identifiant de critère invalide.';
        end if;

        if coalesce(pg_catalog.jsonb_typeof(v_item -> 'score'), '') <> 'number' then
            raise exception 'La note de chaque critère doit être un nombre.';
        end if;

        if (v_item ? 'comment')
           and pg_catalog.jsonb_typeof(v_item -> 'comment') not in ('string', 'null') then
            raise exception 'L''appréciation d''un critère doit être du texte.';
        end if;

        if pg_catalog.char_length(coalesce(v_item ->> 'comment', '')) > 2000 then
            raise exception 'L''appréciation d''un critère ne peut dépasser 2000 caractères.';
        end if;

        v_crit := (v_item ->> 'criterion_id')::uuid;

        if v_crit = any (v_ids) then
            raise exception 'Un critère ne peut être noté qu''une fois par demande.';
        end if;

        v_ids := v_ids || v_crit;
    end loop;

    v_hash := pg_catalog.md5(
        p_application_id::text || '|' || p_scores::text || '|'
        || coalesce(p_overall_comment, '') || '|' || p_submit::text || '|'
        || coalesce(p_expected_revision::text, ''));

    v_meta := pg_catalog.jsonb_build_object('request_id', p_request_id);

    -- ----- Demande déjà traitée ? -----
    v_result := private.eval_replay(
        p_request_id, 'save', v_hash, p_application_id, p_context);
    if v_result is not null then
        return v_result;
    end if;

    -- ----- Dossier, fenêtre, droits (verrou FOR SHARE sur la candidature) -----
    v_pre := private.eval_write_preflight(
        v_refuse, p_application_id, p_request_id, p_context);
    if v_pre is not null then
        return v_pre;
    end if;

    select a.evaluation_criteria_snapshot
    into v_snapshot
    from public.applications as a
    where a.id = p_application_id;

    v_snapshot := coalesce(v_snapshot, '[]'::jsonb);
    v_crit_count := pg_catalog.jsonb_array_length(v_snapshot);

    -- ----- Contrôle des notes sur la grille FIGÉE (refus journalisés) -----
    for v_item in select value from pg_catalog.jsonb_array_elements(p_scores)
    loop
        v_crit := (v_item ->> 'criterion_id')::uuid;
        v_score := (v_item ->> 'score')::numeric;

        select (c ->> 'max_points')::numeric
        into v_max
        from pg_catalog.jsonb_array_elements(v_snapshot) as c
        where (c ->> 'id')::uuid = v_crit;

        if not found then
            return private.eval_refuse(
                v_refuse, 'application', p_application_id, 'unknown_criterion',
                'Ce critère ne fait pas partie de la grille de cette candidature.',
                v_meta, p_context);
        end if;

        if v_score < 0 or v_score > v_max or v_score <> pg_catalog.round(v_score, 2) then
            return private.eval_refuse(
                v_refuse, 'application', p_application_id, 'score_out_of_range',
                'La note doit être comprise entre 0 et ' || v_max
                    || ' points (deux décimales au plus).',
                v_meta, p_context);
        end if;
    end loop;

    -- ----- Évaluation de l'évaluateur : création idempotente puis verrou -----
    insert into public.evaluations (application_id)
    values (p_application_id)
    on conflict (application_id, evaluator_id) do nothing;

    select * into v_eval
    from public.evaluations
    where application_id = p_application_id
      and evaluator_id = v_uid
    for update;

    -- Une demande identique et concurrente vient peut-être de se terminer.
    v_result := private.eval_replay(
        p_request_id, 'save', v_hash, p_application_id, p_context);
    if v_result is not null then
        return v_result;
    end if;

    if v_eval.status = 'submitted' then
        return private.eval_refuse(
            v_refuse, 'evaluation', v_eval.id, 'evaluation_submitted',
            'Cette évaluation est déjà soumise : rouvrez-la pour la réviser.',
            v_meta || pg_catalog.jsonb_build_object('application_id', p_application_id),
            p_context);
    end if;

    if p_expected_revision is not null
       and p_expected_revision <> v_eval.revision_no then
        return private.eval_refuse(
            v_refuse, 'evaluation', v_eval.id, 'stale_revision',
            'L''évaluation a changé depuis votre dernière lecture (révision actuelle : '
                || v_eval.revision_no || ').',
            v_meta || pg_catalog.jsonb_build_object('application_id', p_application_id),
            p_context);
    end if;

    -- ----- Complétude (avant toute écriture) si soumission -----
    if p_submit then
        select count(*)::integer into v_missing
        from pg_catalog.jsonb_array_elements(v_snapshot) as c
        where not ((c ->> 'id')::uuid = any (v_ids))
          and not exists (
              select 1 from public.evaluation_scores as es
              where es.evaluation_id = v_eval.id
                and es.criterion_id = (c ->> 'id')::uuid
          );

        if v_missing > 0 then
            return private.eval_refuse(
                v_refuse, 'evaluation', v_eval.id, 'incomplete',
                'Tous les critères doivent être notés avant la soumission ('
                    || v_missing || ' manquant(s)).',
                v_meta || pg_catalog.jsonb_build_object(
                    'application_id', p_application_id, 'missing', v_missing),
                p_context);
        end if;
    end if;

    -- ----- Écriture atomique -----
    if p_overall_comment is not null then
        update public.evaluations
        set overall_comment = nullif(pg_catalog.btrim(p_overall_comment), '')
        where id = v_eval.id;
    end if;

    for v_item in select value from pg_catalog.jsonb_array_elements(p_scores)
    loop
        v_has_comment := (v_item ? 'comment');

        insert into public.evaluation_scores (
            evaluation_id, criterion_id, score, comment
        )
        values (
            v_eval.id,
            (v_item ->> 'criterion_id')::uuid,
            (v_item ->> 'score')::numeric,
            nullif(pg_catalog.btrim(v_item ->> 'comment'), '')
        )
        on conflict (evaluation_id, criterion_id) do update
        set score = excluded.score,
            comment = case
                when v_has_comment then excluded.comment
                else public.evaluation_scores.comment
            end;
    end loop;

    select count(*)::integer into v_scores_count
    from public.evaluation_scores as es
    where es.evaluation_id = v_eval.id;

    if p_submit then
        update public.evaluations
        set status = 'submitted'
        where id = v_eval.id;
    end if;

    select * into v_eval from public.evaluations where id = v_eval.id;

    v_result := pg_catalog.jsonb_build_object(
        'ok', true,
        'evaluation_id', v_eval.id,
        'application_id', p_application_id,
        'status', v_eval.status,
        'revision_no', v_eval.revision_no,
        'scores_count', v_scores_count,
        'criteria_count', v_crit_count,
        'submitted_at', v_eval.submitted_at);

    if p_request_id is not null then
        insert into public.evaluation_requests (
            request_id, user_id, operation, application_id, payload_hash, result
        )
        values (p_request_id, v_uid, 'save', p_application_id, v_hash, v_result);
    end if;

    if p_submit then
        if v_eval.revision_no > 1 then
            perform private.eval_audit(
                'evaluation.revision_submitted', 'evaluation', v_eval.id,
                'success',
                pg_catalog.jsonb_build_object(
                    'application_id', p_application_id,
                    'revision_no', v_eval.revision_no,
                    'request_id', p_request_id),
                p_context);
        end if;
        -- 'evaluation.submitted' est journalisé par le déclencheur existant.
    else
        perform private.eval_audit(
            'evaluation.draft_saved', 'evaluation', v_eval.id, 'success',
            pg_catalog.jsonb_build_object(
                'application_id', p_application_id,
                'revision_no', v_eval.revision_no,
                'scores_count', v_scores_count,
                'request_id', p_request_id),
            p_context);
    end if;

    return v_result;
end;
$function$;

-- ------------------------------------------------------------
-- 11. RÉVISION : rouvrir une évaluation soumise
-- ------------------------------------------------------------

create or replace function public.reopen_evaluation(
    p_application_id uuid,
    p_expected_revision integer default null,
    p_request_id uuid default null,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_pre jsonb;
    v_hash text;
    v_eval public.evaluations%rowtype;
    v_result jsonb;
    v_meta jsonb;
    v_refuse constant text := 'evaluation.reopen_refused';
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    if p_application_id is null then
        raise exception 'Identifiant de candidature obligatoire.';
    end if;

    v_hash := pg_catalog.md5(
        p_application_id::text || '|' || coalesce(p_expected_revision::text, ''));
    v_meta := pg_catalog.jsonb_build_object('request_id', p_request_id);

    v_result := private.eval_replay(
        p_request_id, 'reopen', v_hash, p_application_id, p_context);
    if v_result is not null then
        return v_result;
    end if;

    v_pre := private.eval_write_preflight(
        v_refuse, p_application_id, p_request_id, p_context);
    if v_pre is not null then
        return v_pre;
    end if;

    select * into v_eval
    from public.evaluations
    where application_id = p_application_id
      and evaluator_id = v_uid
    for update;

    if not found then
        return private.eval_refuse(
            v_refuse, 'application', p_application_id, 'evaluation_not_found',
            'Vous n''avez pas encore d''évaluation pour cette candidature.',
            v_meta, p_context);
    end if;

    v_result := private.eval_replay(
        p_request_id, 'reopen', v_hash, p_application_id, p_context);
    if v_result is not null then
        return v_result;
    end if;

    if p_expected_revision is not null
       and p_expected_revision <> v_eval.revision_no then
        return private.eval_refuse(
            v_refuse, 'evaluation', v_eval.id, 'stale_revision',
            'L''évaluation a changé depuis votre dernière lecture (révision actuelle : '
                || v_eval.revision_no || ').',
            v_meta || pg_catalog.jsonb_build_object('application_id', p_application_id),
            p_context);
    end if;

    if v_eval.status = 'submitted' then
        update public.evaluations
        set status = 'draft'
        where id = v_eval.id;

        select * into v_eval from public.evaluations where id = v_eval.id;

        perform private.eval_audit(
            'evaluation.reopened', 'evaluation', v_eval.id, 'success',
            pg_catalog.jsonb_build_object(
                'application_id', p_application_id,
                'revision_no', v_eval.revision_no,
                'previous_revision_no', v_eval.revision_no - 1,
                'request_id', p_request_id),
            p_context);
    end if;

    v_result := pg_catalog.jsonb_build_object(
        'ok', true,
        'evaluation_id', v_eval.id,
        'application_id', p_application_id,
        'status', v_eval.status,
        'revision_no', v_eval.revision_no);

    if p_request_id is not null then
        insert into public.evaluation_requests (
            request_id, user_id, operation, application_id, payload_hash, result
        )
        values (p_request_id, v_uid, 'reopen', p_application_id, v_hash, v_result);
    end if;

    return v_result;
end;
$function$;

-- ------------------------------------------------------------
-- 12. LECTURE DE SA PROPRE ÉVALUATION
-- ------------------------------------------------------------

create or replace function public.get_my_evaluation(
    p_application_id uuid,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_status text;
    v_candidate uuid;
    v_snapshot jsonb;
    v_eval public.evaluations%rowtype;
    v_scores jsonb;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    select a.status, a.candidate_id, a.evaluation_criteria_snapshot
    into v_status, v_candidate, v_snapshot
    from public.applications as a
    where a.id = p_application_id;

    if not found
       or v_candidate = v_uid
       or not (select private.can_review_application(p_application_id)) then
        perform private.eval_audit(
            'evaluation.read_refused', 'application', p_application_id,
            'denied', pg_catalog.jsonb_build_object('code', 'not_found'),
            p_context);
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select * into v_eval
    from public.evaluations
    where application_id = p_application_id
      and evaluator_id = v_uid;

    if found then
        select coalesce(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'criterion_id', es.criterion_id,
                    'score', es.score,
                    'comment', es.comment)
                order by es.criterion_id),
            '[]'::jsonb)
        into v_scores
        from public.evaluation_scores as es
        where es.evaluation_id = v_eval.id;
    end if;

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'application_status', v_status,
        'window_open', v_status = any (private.evaluation_open_statuses()),
        'open_statuses', pg_catalog.to_jsonb(private.evaluation_open_statuses()),
        'can_evaluate', (select private.can_evaluate_application(p_application_id)),
        'criteria', coalesce(v_snapshot, '[]'::jsonb),
        'evaluation', case when v_eval.id is null then null else
            pg_catalog.jsonb_build_object(
                'id', v_eval.id,
                'status', v_eval.status,
                'revision_no', v_eval.revision_no,
                'overall_comment', v_eval.overall_comment,
                'submitted_at', v_eval.submitted_at,
                'scores', v_scores) end);
end;
$function$;

-- ------------------------------------------------------------
-- 13. VUE COMPARATIVE D'UNE CANDIDATURE (résultats bruts)
--     Dernière version SOUMISE de chaque évaluateur. Aucun classement.
-- ------------------------------------------------------------

create or replace function public.get_application_evaluations(
    p_application_id uuid,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_status text;
    v_candidate uuid;
    v_snapshot jsonb;
    v_max numeric;
    v_evals jsonb;
    v_stats jsonb;
    v_crit jsonb;
    v_drafts integer;
    v_mean numeric;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    select a.status, a.candidate_id, a.evaluation_criteria_snapshot
    into v_status, v_candidate, v_snapshot
    from public.applications as a
    where a.id = p_application_id;

    if not found
       or v_candidate = v_uid
       or not (select private.can_review_application(p_application_id)) then
        perform private.eval_audit(
            'evaluation.comparison_refused', 'application', p_application_id,
            'denied', pg_catalog.jsonb_build_object('code', 'not_found'),
            p_context);
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    if not (select private.has_permission('evaluations.compare')) then
        return private.eval_refuse(
            'evaluation.comparison_refused', 'application', p_application_id,
            'forbidden',
            'La comparaison des évaluations est réservée aux administrateurs habilités.',
            '{}'::jsonb, p_context);
    end if;

    select coalesce(sum((c ->> 'max_points')::numeric), 0)
    into v_max
    from pg_catalog.jsonb_array_elements(
        coalesce(v_snapshot, '[]'::jsonb)) as c;

    with latest as (
        select distinct on (r.evaluation_id) r.*
        from public.evaluation_revisions as r
        where r.application_id = p_application_id
        order by r.evaluation_id, r.revision_no desc
    ),
    per_criterion as (
        select (s ->> 'criterion_id')::uuid as criterion_id,
               (s ->> 'score')::numeric as score
        from latest as l
        cross join lateral pg_catalog.jsonb_array_elements(l.scores) as s
    )
    select
        coalesce((
            select pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'evaluation_id', l.evaluation_id,
                    'evaluator_id', l.evaluator_id,
                    'revision_no', l.revision_no,
                    'submitted_at', l.submitted_at,
                    'total_score', l.total_score,
                    'max_total_points', l.max_total_points,
                    'overall_comment', l.overall_comment,
                    'scores', l.scores)
                order by l.submitted_at, l.evaluator_id)
            from latest as l), '[]'::jsonb),
        (select pg_catalog.jsonb_build_object(
                    'submitted_count', count(*),
                    'min_total', min(l.total_score),
                    'max_total', max(l.total_score),
                    'spread', max(l.total_score) - min(l.total_score))
         from latest as l),
        (select pg_catalog.round(avg(l.total_score), 2) from latest as l),
        coalesce((
            select pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'criterion_id', q.criterion_id,
                    'min', q.mn,
                    'max', q.mx,
                    'spread', q.mx - q.mn,
                    'mean', pg_catalog.round(q.av, 2))
                order by q.criterion_id)
            from (
                select pc.criterion_id,
                       min(pc.score) as mn,
                       max(pc.score) as mx,
                       avg(pc.score) as av
                from per_criterion as pc
                group by pc.criterion_id
            ) as q), '[]'::jsonb)
    into v_evals, v_stats, v_mean, v_crit;

    select count(*)::integer into v_drafts
    from public.evaluations as e
    where e.application_id = p_application_id
      and e.status = 'draft';

    perform private.eval_audit(
        'evaluation.comparison_viewed', 'application', p_application_id,
        'success',
        pg_catalog.jsonb_build_object(
            'submitted_count', (v_stats ->> 'submitted_count')::integer),
        p_context);

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'application_status', v_status,
        'window_open', v_status = any (private.evaluation_open_statuses()),
        'method', pg_catalog.jsonb_build_object(
            'kind', 'raw_results',
            'description',
                'Notes brutes par critère et par évaluateur (dernière version soumise). Aucun classement, aucune note finale officielle : la décision reste humaine.',
            'provisional_aggregate',
                'La moyenne des totaux des évaluateurs est indicative et PROVISOIRE : calculée à la lecture, jamais stockée, méthode à valider (D04 ouverte).',
            'evaluator_count_rule',
                'Aucun nombre minimal ou maximal d''évaluateurs n''est imposé (D05 ouverte).'),
        'criteria', coalesce(v_snapshot, '[]'::jsonb),
        'max_total_points', v_max,
        'evaluations', v_evals,
        'drafts_in_progress', v_drafts,
        'summary', v_stats || pg_catalog.jsonb_build_object(
            'provisional_mean_total', v_mean,
            'provisional_mean_percentage',
                case when v_max > 0 and v_mean is not null
                     then pg_catalog.round(v_mean / v_max * 100, 2) end),
        'criteria_stats', v_crit);
end;
$function$;

-- ------------------------------------------------------------
-- 14. TABLEAU COMPARATIF D'UNE OFFRE (paginé, sans appréciations)
--     Ordre : ancienneté de la candidature, JAMAIS la note.
-- ------------------------------------------------------------

create or replace function public.list_offer_evaluation_results(
    p_offer_id uuid,
    p_limit integer default 25,
    p_offset integer default 0,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_total integer;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    if p_limit is null or p_limit < 1 or p_limit > 100
       or p_offset is null or p_offset < 0 then
        raise exception 'Pagination invalide (limit de 1 à 100, offset positif).';
    end if;

    if not (select private.has_permission('evaluations.compare')) then
        return private.eval_refuse(
            'evaluation.offer_results_refused', 'offer', p_offer_id,
            'forbidden',
            'Le tableau comparatif est réservé aux administrateurs habilités.',
            '{}'::jsonb, p_context);
    end if;

    if not exists (
        select 1 from public.recruitment_offers as o where o.id = p_offer_id
    ) then
        return private.eval_refuse(
            'evaluation.offer_results_refused', 'offer', p_offer_id,
            'not_found', 'Offre introuvable.', '{}'::jsonb, p_context);
    end if;

    select count(*)::integer into v_total
    from public.applications as a
    where a.offer_id = p_offer_id
      and exists (
          select 1 from public.evaluation_revisions as r
          where r.application_id = a.id);

    with page as (
        select a.id, a.status, a.submitted_at,
               a.evaluation_criteria_snapshot as snap
        from public.applications as a
        where a.offer_id = p_offer_id
          and exists (
              select 1 from public.evaluation_revisions as r
              where r.application_id = a.id)
        order by a.submitted_at nulls last, a.id
        limit p_limit offset p_offset
    ),
    latest as (
        select distinct on (r.evaluation_id) r.*
        from public.evaluation_revisions as r
        inner join page as p on p.id = r.application_id
        order by r.evaluation_id, r.revision_no desc
    )
    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'application_id', p.id,
                'application_status', p.status,
                'max_total_points', (
                    select coalesce(sum((c ->> 'max_points')::numeric), 0)
                    from pg_catalog.jsonb_array_elements(
                        coalesce(p.snap, '[]'::jsonb)) as c),
                'submitted_count', s.n,
                'min_total', s.mn,
                'max_total', s.mx,
                'spread', s.mx - s.mn,
                'provisional_mean_total', pg_catalog.round(s.av, 2),
                'evaluators', s.ev)
            order by p.submitted_at nulls last, p.id),
        '[]'::jsonb)
    into v_items
    from page as p
    cross join lateral (
        select count(*) as n,
               min(l.total_score) as mn,
               max(l.total_score) as mx,
               avg(l.total_score) as av,
               coalesce(
                   pg_catalog.jsonb_agg(
                       pg_catalog.jsonb_build_object(
                           'evaluator_id', l.evaluator_id,
                           'revision_no', l.revision_no,
                           'total_score', l.total_score)
                       order by l.submitted_at, l.evaluator_id),
                   '[]'::jsonb) as ev
        from latest as l
        where l.application_id = p.id
    ) as s;

    perform private.eval_audit(
        'evaluation.offer_results_viewed', 'offer', p_offer_id, 'success',
        pg_catalog.jsonb_build_object(
            'returned', pg_catalog.jsonb_array_length(v_items),
            'limit', p_limit, 'offset', p_offset),
        p_context);

    return pg_catalog.jsonb_build_object(
        'offer_id', p_offer_id,
        'method', pg_catalog.jsonb_build_object(
            'kind', 'raw_results',
            'description',
                'Totaux bruts par évaluateur (dernière version soumise). Candidatures triées par ancienneté, pas par note : aucun classement officiel.',
            'provisional_aggregate',
                'La moyenne est indicative et PROVISOIRE (D04 ouverte).',
            'evaluator_count_rule',
                'Aucun nombre minimal ou maximal d''évaluateurs imposé (D05 ouverte).'),
        'total', v_total,
        'limit', p_limit,
        'offset', p_offset,
        'items', v_items);
end;
$function$;

-- ------------------------------------------------------------
-- 15. HISTORIQUE DES RÉVISIONS
--     Un évaluateur voit les siennes ; les habilités voient toutes.
-- ------------------------------------------------------------

create or replace function public.list_evaluation_revisions(
    p_application_id uuid,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_candidate uuid;
    v_all boolean;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    select a.candidate_id into v_candidate
    from public.applications as a
    where a.id = p_application_id;

    if not found
       or v_candidate = v_uid
       or not (select private.can_review_application(p_application_id)) then
        perform private.eval_audit(
            'evaluation.history_refused', 'application', p_application_id,
            'denied', pg_catalog.jsonb_build_object('code', 'not_found'),
            p_context);
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    v_all := (select private.has_permission('evaluations.compare'));

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'evaluation_id', r.evaluation_id,
                'evaluator_id', r.evaluator_id,
                'revision_no', r.revision_no,
                'submitted_at', r.submitted_at,
                'total_score', r.total_score,
                'max_total_points', r.max_total_points,
                'overall_comment', r.overall_comment,
                'scores', r.scores)
            order by r.evaluator_id, r.revision_no),
        '[]'::jsonb)
    into v_items
    from public.evaluation_revisions as r
    where r.application_id = p_application_id
      and (v_all or r.evaluator_id = v_uid);

    if v_all then
        perform private.eval_audit(
            'evaluation.history_viewed', 'application', p_application_id,
            'success',
            pg_catalog.jsonb_build_object(
                'returned', pg_catalog.jsonb_array_length(v_items)),
            p_context);
    end if;

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'scope', case when v_all then 'all_evaluators' else 'own' end,
        'revisions', v_items);
end;
$function$;

-- ------------------------------------------------------------
-- 16. GRILLES D'ÉVALUATION (par offre)
-- ------------------------------------------------------------

create or replace function private.evaluation_criteria_locked(p_offer_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
    select
        coalesce((select o.status <> 'draft'
                  from public.recruitment_offers as o
                  where o.id = p_offer_id), true)
        or exists (
            select 1 from public.applications as a
            where a.offer_id = p_offer_id and a.status <> 'draft');
$function$;

revoke all on function private.evaluation_criteria_locked(uuid)
    from public, anon, authenticated;

create or replace function public.list_evaluation_criteria(
    p_offer_id uuid,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_manage boolean;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    if not exists (select 1 from public.recruitment_offers where id = p_offer_id)
       or not (select private.can_evaluate_offer(p_offer_id)) then
        perform private.eval_audit(
            'evaluation.criteria_read_refused', 'offer', p_offer_id, 'denied',
            pg_catalog.jsonb_build_object('code', 'not_found'), p_context);
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    v_manage := (select private.has_permission('offers.manage'));

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'id', ec.id,
                'criterion_key', ec.criterion_key,
                'title', ec.title,
                'description', ec.description,
                'max_points', ec.max_points,
                'display_order', ec.display_order,
                'is_active', ec.is_active)
            order by ec.display_order, ec.criterion_key),
        '[]'::jsonb)
    into v_items
    from public.evaluation_criteria as ec
    where ec.offer_id = p_offer_id
      and (v_manage or ec.is_active);

    return pg_catalog.jsonb_build_object(
        'offer_id', p_offer_id,
        'locked', private.evaluation_criteria_locked(p_offer_id),
        'criteria', v_items);
end;
$function$;

create or replace function public.save_evaluation_criterion(
    p_offer_id uuid,
    p_criterion_id uuid,
    p_data jsonb,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_status text;
    v_row public.evaluation_criteria%rowtype;
    v_action constant text := 'evaluation.criterion_refused';
    v_max numeric;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    if p_data is null or pg_catalog.jsonb_typeof(p_data) <> 'object' then
        raise exception 'Le corps doit être un objet.';
    end if;

    if exists (
        select 1 from pg_catalog.jsonb_object_keys(p_data) as k
        where k not in ('criterion_key', 'title', 'description',
                        'max_points', 'display_order', 'is_active')
    ) then
        raise exception 'Champ non reconnu dans le critère.';
    end if;

    if not (select private.has_permission('offers.manage')) then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'forbidden',
            'Vous n''êtes pas autorisé à gérer les grilles d''évaluation.',
            '{}'::jsonb, p_context);
    end if;

    select o.status into v_status
    from public.recruitment_offers as o
    where o.id = p_offer_id
    for update;

    if not found then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'not_found',
            'Offre introuvable.', '{}'::jsonb, p_context);
    end if;

    if private.evaluation_criteria_locked(p_offer_id) then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'criteria_locked',
            'La grille est verrouillée (offre non modifiable ou candidature déjà soumise).',
            '{}'::jsonb, p_context);
    end if;

    if p_data ? 'max_points' then
        if pg_catalog.jsonb_typeof(p_data -> 'max_points') <> 'number' then
            raise exception 'La note maximale doit être un nombre.';
        end if;
        v_max := (p_data ->> 'max_points')::numeric;
        if v_max <= 0 or v_max > 10000 or v_max <> pg_catalog.round(v_max, 2) then
            raise exception 'La note maximale doit être comprise entre 0 (exclu) et 10000, avec deux décimales au plus.';
        end if;
    end if;

    if (p_data ? 'display_order')
       and (pg_catalog.jsonb_typeof(p_data -> 'display_order') <> 'number'
            or (p_data ->> 'display_order')::numeric < 0
            or (p_data ->> 'display_order')::numeric <> trunc((p_data ->> 'display_order')::numeric)) then
        raise exception 'L''ordre d''affichage doit être un entier positif ou nul.';
    end if;

    if (p_data ? 'is_active')
       and pg_catalog.jsonb_typeof(p_data -> 'is_active') <> 'boolean' then
        raise exception 'Le champ is_active doit être un booléen.';
    end if;

    begin
        if p_criterion_id is null then
            if not (p_data ? 'criterion_key' and p_data ? 'title'
                    and p_data ? 'max_points') then
                raise exception 'criterion_key, title et max_points sont obligatoires.';
            end if;

            insert into public.evaluation_criteria (
                offer_id, criterion_key, title, description, max_points,
                display_order, is_active
            )
            values (
                p_offer_id,
                p_data ->> 'criterion_key',
                p_data ->> 'title',
                nullif(pg_catalog.btrim(p_data ->> 'description'), ''),
                v_max,
                coalesce((p_data ->> 'display_order')::integer, 0),
                coalesce((p_data ->> 'is_active')::boolean, true)
            )
            returning * into v_row;
        else
            select * into v_row
            from public.evaluation_criteria as ec
            where ec.id = p_criterion_id and ec.offer_id = p_offer_id
            for update;

            if not found then
                return private.eval_refuse(
                    v_action, 'offer', p_offer_id, 'not_found',
                    'Critère introuvable.', '{}'::jsonb, p_context);
            end if;

            if (p_data ? 'criterion_key')
               and (p_data ->> 'criterion_key') is distinct from v_row.criterion_key then
                raise exception 'La clé d''un critère ne peut pas être modifiée.';
            end if;

            update public.evaluation_criteria as ec
            set title = coalesce(p_data ->> 'title', ec.title),
                description = case when p_data ? 'description'
                    then nullif(pg_catalog.btrim(p_data ->> 'description'), '')
                    else ec.description end,
                max_points = coalesce(v_max, ec.max_points),
                display_order = coalesce(
                    (p_data ->> 'display_order')::integer, ec.display_order),
                is_active = coalesce(
                    (p_data ->> 'is_active')::boolean, ec.is_active)
            where ec.id = v_row.id
            returning * into v_row;
        end if;
    exception when unique_violation then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'duplicate_key',
            'Un critère porte déjà cette clé pour cette offre.',
            '{}'::jsonb, p_context);
    end;

    -- Le succès est journalisé par le déclencheur existant de la table
    -- (offer.evaluation_criteria.insert / update).
    return pg_catalog.jsonb_build_object(
        'ok', true,
        'criterion', pg_catalog.jsonb_build_object(
            'id', v_row.id,
            'offer_id', v_row.offer_id,
            'criterion_key', v_row.criterion_key,
            'title', v_row.title,
            'description', v_row.description,
            'max_points', v_row.max_points,
            'display_order', v_row.display_order,
            'is_active', v_row.is_active));
end;
$function$;

create or replace function public.delete_evaluation_criterion(
    p_offer_id uuid,
    p_criterion_id uuid,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_action constant text := 'evaluation.criterion_refused';
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    if not (select private.has_permission('offers.manage')) then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'forbidden',
            'Vous n''êtes pas autorisé à gérer les grilles d''évaluation.',
            '{}'::jsonb, p_context);
    end if;

    perform 1
    from public.recruitment_offers as o
    where o.id = p_offer_id
    for update;

    if not found then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'not_found',
            'Offre introuvable.', '{}'::jsonb, p_context);
    end if;

    if private.evaluation_criteria_locked(p_offer_id) then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'criteria_locked',
            'La grille est verrouillée (offre non modifiable ou candidature déjà soumise).',
            '{}'::jsonb, p_context);
    end if;

    begin
        delete from public.evaluation_criteria as ec
        where ec.id = p_criterion_id and ec.offer_id = p_offer_id;
    exception when foreign_key_violation then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'criterion_in_use',
            'Ce critère est déjà utilisé : désactivez-le plutôt que de le supprimer.',
            '{}'::jsonb, p_context);
    end;

    if not found then
        return private.eval_refuse(
            v_action, 'offer', p_offer_id, 'not_found',
            'Critère introuvable.', '{}'::jsonb, p_context);
    end if;

    return pg_catalog.jsonb_build_object('ok', true);
end;
$function$;

-- ------------------------------------------------------------
-- 17. OBSERVATIONS INTERNES (table existante : internal_comments)
--     Jamais visibles du candidat, jamais dans les notifications ni
--     les exports candidat.
-- ------------------------------------------------------------

create or replace function public.add_application_observation(
    p_application_id uuid,
    p_content text,
    p_request_id uuid default null,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_candidate uuid;
    v_content text;
    v_hash text;
    v_result jsonb;
    v_id uuid;
    v_created timestamptz;
    v_action constant text := 'observation.create_refused';
    v_meta jsonb := pg_catalog.jsonb_build_object('request_id', p_request_id);
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    v_content := pg_catalog.btrim(coalesce(p_content, ''));

    if pg_catalog.char_length(v_content) not between 1 and 4000 then
        raise exception 'L''observation doit comporter de 1 à 4000 caractères.';
    end if;

    v_hash := pg_catalog.md5(p_application_id::text || '|' || v_content);

    v_result := private.eval_replay(
        p_request_id, 'observation', v_hash, p_application_id, p_context);
    if v_result is not null then
        return v_result;
    end if;

    select a.candidate_id into v_candidate
    from public.applications as a
    where a.id = p_application_id;

    if not found
       or not (select private.can_review_application(p_application_id)) then
        return private.eval_refuse(
            v_action, 'application', p_application_id, 'not_found',
            'Candidature introuvable.', v_meta, p_context);
    end if;

    if v_candidate = v_uid then
        return private.eval_refuse(
            v_action, 'application', p_application_id, 'own_application',
            'Vous ne pouvez pas commenter votre propre candidature.',
            v_meta, p_context);
    end if;

    if not (select private.has_permission('applications.comment')) then
        return private.eval_refuse(
            v_action, 'application', p_application_id, 'forbidden',
            'Vous n''êtes pas autorisé à ajouter une observation.',
            v_meta, p_context);
    end if;

    insert into public.internal_comments (application_id, content)
    values (p_application_id, v_content)
    returning id, created_at into v_id, v_created;

    v_result := pg_catalog.jsonb_build_object(
        'ok', true, 'observation_id', v_id, 'created_at', v_created);

    if p_request_id is not null then
        insert into public.evaluation_requests (
            request_id, user_id, operation, application_id, payload_hash, result
        )
        values (p_request_id, v_uid, 'observation', p_application_id,
                v_hash, v_result);
    end if;

    -- Le déclencheur existant journalise la création (références seules).
    return v_result;
end;
$function$;

create or replace function public.list_application_observations(
    p_application_id uuid,
    p_limit integer default 50,
    p_offset integer default 0,
    p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_candidate uuid;
    v_total integer;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception 'Authentification obligatoire.' using errcode = '28000';
    end if;

    if p_limit is null or p_limit < 1 or p_limit > 100
       or p_offset is null or p_offset < 0 then
        raise exception 'Pagination invalide (limit de 1 à 100, offset positif).';
    end if;

    select a.candidate_id into v_candidate
    from public.applications as a
    where a.id = p_application_id;

    if not found
       or v_candidate = v_uid
       or not (select private.can_review_application(p_application_id)) then
        perform private.eval_audit(
            'observation.read_refused', 'application', p_application_id,
            'denied', pg_catalog.jsonb_build_object('code', 'not_found'),
            p_context);
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select count(*)::integer into v_total
    from public.internal_comments as c
    where c.application_id = p_application_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'id', q.id,
                'created_by', q.created_by,
                'created_at', q.created_at,
                'content', q.content)
            order by q.created_at desc, q.id),
        '[]'::jsonb)
    into v_items
    from (
        select c.*
        from public.internal_comments as c
        where c.application_id = p_application_id
        order by c.created_at desc, c.id
        limit p_limit offset p_offset
    ) as q;

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'total', v_total,
        'limit', p_limit,
        'offset', p_offset,
        'items', v_items);
end;
$function$;

-- ------------------------------------------------------------
-- 18. DROITS D'EXÉCUTION
-- ------------------------------------------------------------

revoke all on function public.save_evaluation(uuid, jsonb, text, boolean, integer, uuid, jsonb) from public, anon;
revoke all on function public.reopen_evaluation(uuid, integer, uuid, jsonb) from public, anon;
revoke all on function public.get_my_evaluation(uuid, jsonb) from public, anon;
revoke all on function public.get_application_evaluations(uuid, jsonb) from public, anon;
revoke all on function public.list_offer_evaluation_results(uuid, integer, integer, jsonb) from public, anon;
revoke all on function public.list_evaluation_revisions(uuid, jsonb) from public, anon;
revoke all on function public.list_evaluation_criteria(uuid, jsonb) from public, anon;
revoke all on function public.save_evaluation_criterion(uuid, uuid, jsonb, jsonb) from public, anon;
revoke all on function public.delete_evaluation_criterion(uuid, uuid, jsonb) from public, anon;
revoke all on function public.add_application_observation(uuid, text, uuid, jsonb) from public, anon;
revoke all on function public.list_application_observations(uuid, integer, integer, jsonb) from public, anon;

grant execute on function public.save_evaluation(uuid, jsonb, text, boolean, integer, uuid, jsonb) to authenticated;
grant execute on function public.reopen_evaluation(uuid, integer, uuid, jsonb) to authenticated;
grant execute on function public.get_my_evaluation(uuid, jsonb) to authenticated;
grant execute on function public.get_application_evaluations(uuid, jsonb) to authenticated;
grant execute on function public.list_offer_evaluation_results(uuid, integer, integer, jsonb) to authenticated;
grant execute on function public.list_evaluation_revisions(uuid, jsonb) to authenticated;
grant execute on function public.list_evaluation_criteria(uuid, jsonb) to authenticated;
grant execute on function public.save_evaluation_criterion(uuid, uuid, jsonb, jsonb) to authenticated;
grant execute on function public.delete_evaluation_criterion(uuid, uuid, jsonb) to authenticated;
grant execute on function public.add_application_observation(uuid, text, uuid, jsonb) to authenticated;
grant execute on function public.list_application_observations(uuid, integer, integer, jsonb) to authenticated;

commit;
