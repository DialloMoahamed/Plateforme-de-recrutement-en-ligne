
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 004 : Évaluation et décisions
-- ============================================================

begin;


-- ============================================================
-- 1. PERMISSION DE GESTION DES DÉCISIONS
-- ============================================================

insert into public.permissions (code, name, description)
values (
    'applications.decision.manage',
    'Gérer les décisions finales',
    'Prendre et enregistrer les décisions officielles de recrutement.'
)
on conflict (code) do nothing;

insert into public.role_permissions (role_code, permission_code)
values
    ('super_admin', 'applications.decision.manage'),
    ('recruitment_admin', 'applications.decision.manage')
on conflict (role_code, permission_code) do nothing;


-- ============================================================
-- 2. CRITÈRES D'ÉVALUATION PAR OFFRE
-- ============================================================

create table public.evaluation_criteria (
    id uuid primary key default gen_random_uuid(),

    offer_id uuid not null
        references public.recruitment_offers(id) on delete cascade,

    criterion_key text not null,
    title text not null,
    description text,

    max_points numeric(10, 2) not null,

    display_order integer not null default 0,

    created_at timestamptz not null default now(),

    constraint evaluation_criteria_key_check
        check (criterion_key ~ '^[a-z][a-z0-9_]*$'),

    constraint evaluation_criteria_title_check
        check (char_length(btrim(title)) between 2 and 200),

    constraint evaluation_criteria_max_points_check
        check (max_points > 0 and max_points <= 10000),

    constraint evaluation_criteria_order_check
        check (display_order >= 0),

    unique (offer_id, criterion_key)
);

create index evaluation_criteria_offer_idx
    on public.evaluation_criteria(offer_id, display_order);


-- ============================================================
-- 3. VERROUILLER LES CRITÈRES APRÈS PUBLICATION
-- ============================================================

create or replace function private.guard_evaluation_criteria_draft()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_offer_id uuid;
    v_offer_status text;
begin
    if tg_op = 'UPDATE'
       and new.offer_id is distinct from old.offer_id then
        raise exception
            'Un critère ne peut pas être déplacé vers une autre offre.';
    end if;

    if tg_op = 'DELETE' then
        v_offer_id := old.offer_id;
    else
        v_offer_id := new.offer_id;
    end if;

    select status
    into v_offer_status
    from public.recruitment_offers
    where id = v_offer_id
    for update;

    if not found then
        raise exception 'Offre de recrutement introuvable.';
    end if;

    if v_offer_status <> 'draft' then
        raise exception
            'Les critères ne peuvent être modifiés que lorsque l''offre est en brouillon.';
    end if;

    if tg_op = 'DELETE' then
        return old;
    end if;

    return new;
end;
$function$;

revoke all on function private.guard_evaluation_criteria_draft()
    from public, anon, authenticated;

create trigger evaluation_criteria_draft_only
before insert or update or delete
on public.evaluation_criteria
for each row
execute function private.guard_evaluation_criteria_draft();


-- ============================================================
-- 4. CONTRÔLER LA PUBLICATION DES OFFRES
-- ============================================================

create or replace function private.guard_offer_publication()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if tg_op = 'INSERT' then
        if new.status <> 'draft' then
            raise exception
                'Une offre doit être créée en brouillon avant sa publication.';
        end if;

        new.published_at := null;
        new.closed_at := null;

        return new;
    end if;

    if new.status is not distinct from old.status then
        if new.published_at is distinct from old.published_at
           or new.closed_at is distinct from old.closed_at then
            raise exception
                'Les dates de publication et de clôture sont gérées automatiquement.';
        end if;

        return new;
    end if;

    -- Brouillon vers publiée.
    if old.status = 'draft' and new.status = 'published' then

        if new.opens_at is null
           or new.closes_at is null
           or new.closes_at <= pg_catalog.now() then
            raise exception
                'Les dates de candidature doivent être renseignées et la clôture doit être future.';
        end if;

        if not exists (
            select 1
            from public.evaluation_criteria as ec
            where ec.offer_id = new.id
        ) then
            raise exception
                'Ajoutez au moins un critère d''évaluation avant de publier cette offre.';
        end if;

        new.published_at := pg_catalog.clock_timestamp();
        new.closed_at := null;

    -- Brouillon vers archivée.
    elsif old.status = 'draft' and new.status = 'archived' then
        null;

    -- Publiée vers clôturée.
    elsif old.status = 'published' and new.status = 'closed' then
        new.closed_at := pg_catalog.clock_timestamp();

    -- Publiée vers archivée.
    elsif old.status = 'published' and new.status = 'archived' then
        new.closed_at := coalesce(
            old.closed_at,
            pg_catalog.clock_timestamp()
        );

    -- Clôturée vers archivée.
    elsif old.status = 'closed' and new.status = 'archived' then
        new.closed_at := coalesce(
            old.closed_at,
            pg_catalog.clock_timestamp()
        );

    else
        raise exception
            'Cette transition de statut de l''offre n''est pas autorisée.';
    end if;

    return new;
end;
$function$;

revoke all on function private.guard_offer_publication()
    from public, anon, authenticated;

create trigger recruitment_offers_publication_guard
before insert or update of status
on public.recruitment_offers
for each row
execute function private.guard_offer_publication();


-- ============================================================
-- 5. FIGER LES CRITÈRES DANS CHAQUE CANDIDATURE
-- ============================================================

alter table public.applications
add column evaluation_criteria_snapshot jsonb;

alter table public.applications
add constraint applications_evaluation_snapshot_check
check (
    (
        status = 'draft'
        and evaluation_criteria_snapshot is null
    )
    or
    (
        status <> 'draft'
        and evaluation_criteria_snapshot is not null
        and jsonb_typeof(evaluation_criteria_snapshot) = 'array'
        and case
            when jsonb_typeof(evaluation_criteria_snapshot) = 'array'
            then jsonb_array_length(evaluation_criteria_snapshot) > 0
            else false
        end
    )
);


create or replace function private.snapshot_application_evaluation_criteria()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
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
        where ec.offer_id = new.offer_id;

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

revoke all on function private.snapshot_application_evaluation_criteria()
    from public, anon, authenticated;

-- Ce trigger doit s'exécuter avant applications_state_guard.
create trigger applications_evaluation_criteria_snapshot_guard
before update of status
on public.applications
for each row
execute function private.snapshot_application_evaluation_criteria();


-- ============================================================
-- 6. FONCTION DE VÉRIFICATION DES DROITS D'ÉVALUATION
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
              (
                  (select private.has_permission('applications.read.all'))
                  and
                  (select private.has_permission('applications.evaluate'))
              )
              or exists (
                  select 1
                  from public.application_assignments as aa
                  where aa.application_id = a.id
                    and aa.user_id = (select auth.uid())
                    and aa.assignment_type = 'evaluator'
                    and aa.is_active = true
                    and exists (
                        select 1
                        from public.user_roles as ur
                        where ur.user_id = aa.user_id
                          and ur.role_code = 'evaluator'
                    )
              )
          )
    );
$function$;

revoke all on function private.can_evaluate_application(uuid)
    from public, anon;

grant execute on function private.can_evaluate_application(uuid)
    to authenticated;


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
        (select private.has_permission('offers.manage'))
        or (
            (select private.has_permission('applications.evaluate'))
            and exists (
                select 1
                from public.applications as a
                inner join public.application_assignments as aa
                    on aa.application_id = a.id
                inner join public.user_roles as ur
                    on ur.user_id = aa.user_id
                   and ur.role_code = 'evaluator'
                where a.offer_id = p_offer_id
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
-- 7. TABLE DES ÉVALUATIONS INDIVIDUELLES
-- ============================================================

create table public.evaluations (
    id uuid primary key default gen_random_uuid(),

    application_id uuid not null
        references public.applications(id) on delete restrict,

    evaluator_id uuid not null default auth.uid()
        references auth.users(id) on delete restrict,

    status text not null default 'draft',

    overall_comment text,

    submitted_at timestamptz,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint evaluations_status_check
        check (status in ('draft', 'submitted')),

    constraint evaluations_submission_check
        check (
            (status = 'draft' and submitted_at is null)
            or
            (status = 'submitted' and submitted_at is not null)
        ),

    constraint evaluations_comment_length_check
        check (
            overall_comment is null
            or char_length(overall_comment) <= 4000
        ),

    unique (application_id, evaluator_id)
);

create index evaluations_application_idx
    on public.evaluations(application_id);

create index evaluations_evaluator_idx
    on public.evaluations(evaluator_id, status);


-- ============================================================
-- 8. TABLE DES NOTES PAR CRITÈRE
-- ============================================================

create table public.evaluation_scores (
    id uuid primary key default gen_random_uuid(),

    evaluation_id uuid not null
        references public.evaluations(id) on delete cascade,

    criterion_id uuid not null
        references public.evaluation_criteria(id) on delete restrict,

    score numeric(10, 2) not null,

    comment text,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint evaluation_scores_score_check
        check (score >= 0),

    constraint evaluation_scores_comment_check
        check (
            comment is null
            or char_length(comment) <= 2000
        ),

    unique (evaluation_id, criterion_id)
);

create index evaluation_scores_evaluation_idx
    on public.evaluation_scores(evaluation_id);

create index evaluation_scores_criterion_idx
    on public.evaluation_scores(criterion_id);


-- ============================================================
-- 9. VALIDATION DES ÉVALUATIONS
-- ============================================================

create or replace function private.validate_evaluation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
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
        raise exception
            'Une évaluation soumise ne peut plus être modifiée.';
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

revoke all on function private.validate_evaluation()
    from public, anon, authenticated;

create trigger evaluations_validate
before insert or update
on public.evaluations
for each row
execute function private.validate_evaluation();

create trigger evaluations_updated_at
before update on public.evaluations
for each row
execute function private.set_updated_at();


-- ============================================================
-- 10. VALIDATION DES NOTES
-- ============================================================

create or replace function private.validate_evaluation_score()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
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

    select ec.max_points
    into v_max_points
    from public.evaluation_criteria as ec
    where ec.id = new.criterion_id
      and ec.offer_id = v_offer_id;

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

revoke all on function private.validate_evaluation_score()
    from public, anon, authenticated;

create trigger evaluation_scores_validation
before insert or update
on public.evaluation_scores
for each row
execute function private.validate_evaluation_score();

create trigger evaluation_scores_updated_at
before update on public.evaluation_scores
for each row
execute function private.set_updated_at();


-- ============================================================
-- 11. FONCTION DE SOUMISSION D'UNE ÉVALUATION
-- ============================================================

create or replace function public.submit_evaluation(
    p_evaluation_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_evaluation public.evaluations%rowtype;
begin
    if (select auth.uid()) is null then
        raise exception 'Authentification obligatoire.';
    end if;

    select *
    into v_evaluation
    from public.evaluations
    where id = p_evaluation_id
      and evaluator_id = (select auth.uid())
    for update;

    if not found then
        raise exception
            'Évaluation introuvable ou accès refusé.';
    end if;

    if v_evaluation.status <> 'draft' then
        raise exception
            'Cette évaluation a déjà été soumise.';
    end if;

    if not (select private.can_evaluate_application(v_evaluation.application_id)) then
        raise exception
            'Vous n''êtes plus autorisé à évaluer cette candidature.';
    end if;

    update public.evaluations
    set status = 'submitted'
    where id = p_evaluation_id;

    return p_evaluation_id;
end;
$function$;

revoke all on function public.submit_evaluation(uuid)
    from public, anon;

grant execute on function public.submit_evaluation(uuid)
    to authenticated;


-- ============================================================
-- 12. TABLE DES DÉCISIONS OFFICIELLES
-- ============================================================

create table public.application_decisions (
    id bigint generated always as identity primary key,

    application_id uuid not null
        references public.applications(id) on delete restrict,

    previous_status text not null,

    decision text not null,

    decided_by uuid
        references auth.users(id) on delete set null,

    -- Message pouvant être communiqué au candidat.
    public_message text,

    decided_at timestamptz not null default now(),

    constraint application_decisions_type_check
        check (
            decision in ('waitlisted', 'accepted', 'rejected')
        ),

    constraint application_decisions_message_length
        check (
            public_message is null
            or char_length(public_message) <= 2000
        )
);

create index application_decisions_application_idx
    on public.application_decisions(application_id, decided_at desc);


-- ============================================================
-- 13. PROTECTION DES DÉCISIONS FINALES
-- ============================================================

create or replace function private.guard_final_application_decision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if new.status is distinct from old.status
       and new.status in ('waitlisted', 'accepted', 'rejected') then

        if not (
            select private.has_permission('applications.decision.manage')
        ) then
            raise exception
                'Seuls les administrateurs habilités peuvent prendre une décision finale.';
        end if;

    end if;

    return new;
end;
$function$;

revoke all on function private.guard_final_application_decision()
    from public, anon, authenticated;

-- Exécuté avant le trigger général de gestion des statuts.
create trigger applications_decision_permission_guard
before update of status
on public.applications
for each row
execute function private.guard_final_application_decision();


-- ============================================================
-- 14. HISTORIQUE AUTOMATIQUE DES DÉCISIONS
-- ============================================================

create or replace function private.log_application_decision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if new.status is distinct from old.status
       and new.status in ('waitlisted', 'accepted', 'rejected') then

        insert into public.application_decisions (
            application_id,
            previous_status,
            decision,
            decided_by,
            public_message
        )
        values (
            new.id,
            old.status,
            new.status,
            (select auth.uid()),
            new.status_message
        );

    end if;

    return new;
end;
$function$;

revoke all on function private.log_application_decision()
    from public, anon, authenticated;

create trigger application_decisions_after_status_update
after update of status
on public.applications
for each row
execute function private.log_application_decision();


-- ============================================================
-- 15. ACTIVATION DE RLS
-- ============================================================

alter table public.evaluation_criteria
    enable row level security;

alter table public.evaluations
    enable row level security;

alter table public.evaluation_scores
    enable row level security;

alter table public.application_decisions
    enable row level security;


-- ============================================================
-- 16. PRIVILÈGES SQL DES CRITÈRES
-- ============================================================

revoke all on public.evaluation_criteria
from anon, authenticated;

grant select, insert, update, delete
on public.evaluation_criteria
to authenticated;


-- ============================================================
-- 17. RLS DES CRITÈRES
-- ============================================================

create policy evaluation_criteria_read_authorized
on public.evaluation_criteria
for select
to authenticated
using (
    (select private.can_evaluate_offer(offer_id))
);

create policy evaluation_criteria_admin_insert
on public.evaluation_criteria
for insert
to authenticated
with check (
    (select private.has_permission('offers.manage'))
);

create policy evaluation_criteria_admin_update
on public.evaluation_criteria
for update
to authenticated
using (
    (select private.has_permission('offers.manage'))
)
with check (
    (select private.has_permission('offers.manage'))
);

create policy evaluation_criteria_admin_delete
on public.evaluation_criteria
for delete
to authenticated
using (
    (select private.has_permission('offers.manage'))
);


-- ============================================================
-- 18. PRIVILÈGES SQL DES ÉVALUATIONS
-- ============================================================

revoke all on public.evaluations
from anon, authenticated;

grant select on public.evaluations
to authenticated;

grant insert (application_id, overall_comment)
on public.evaluations
to authenticated;

grant update (overall_comment)
on public.evaluations
to authenticated;

grant delete on public.evaluations
to authenticated;


-- ============================================================
-- 19. RLS DES ÉVALUATIONS
-- ============================================================

create policy evaluations_read_owner_or_admin
on public.evaluations
for select
to authenticated
using (
    evaluator_id = (select auth.uid())
    or (
        (select private.has_permission('applications.read.all'))
        and
        (select private.has_permission('applications.evaluate'))
    )
);

create policy evaluations_insert_authorized
on public.evaluations
for insert
to authenticated
with check (
    evaluator_id = (select auth.uid())
    and status = 'draft'
    and submitted_at is null
    and (select private.can_evaluate_application(application_id))
);

create policy evaluations_update_own_draft
on public.evaluations
for update
to authenticated
using (
    evaluator_id = (select auth.uid())
    and status = 'draft'
    and (select private.can_evaluate_application(application_id))
)
with check (
    evaluator_id = (select auth.uid())
    and status = 'draft'
    and (select private.can_evaluate_application(application_id))
);

create policy evaluations_delete_own_draft
on public.evaluations
for delete
to authenticated
using (
    evaluator_id = (select auth.uid())
    and status = 'draft'
    and (select private.can_evaluate_application(application_id))
);


-- ============================================================
-- 20. PRIVILÈGES SQL DES NOTES
-- ============================================================

revoke all on public.evaluation_scores
from anon, authenticated;

grant select on public.evaluation_scores
to authenticated;

grant insert (
    evaluation_id,
    criterion_id,
    score,
    comment
)
on public.evaluation_scores
to authenticated;

grant update (score, comment)
on public.evaluation_scores
to authenticated;

grant delete on public.evaluation_scores
to authenticated;


-- ============================================================
-- 21. RLS DES NOTES
-- ============================================================

create policy evaluation_scores_read_owner_or_admin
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
              or (
                  (select private.has_permission('applications.read.all'))
                  and
                  (select private.has_permission('applications.evaluate'))
              )
          )
    )
);

create policy evaluation_scores_insert_own_draft
on public.evaluation_scores
for insert
to authenticated
with check (
    exists (
        select 1
        from public.evaluations as e
        where e.id = evaluation_id
          and e.evaluator_id = (select auth.uid())
          and e.status = 'draft'
          and (select private.can_evaluate_application(e.application_id))
    )
);

create policy evaluation_scores_update_own_draft
on public.evaluation_scores
for update
to authenticated
using (
    exists (
        select 1
        from public.evaluations as e
        where e.id = evaluation_id
          and e.evaluator_id = (select auth.uid())
          and e.status = 'draft'
          and (select private.can_evaluate_application(e.application_id))
    )
)
with check (
    exists (
        select 1
        from public.evaluations as e
        where e.id = evaluation_id
          and e.evaluator_id = (select auth.uid())
          and e.status = 'draft'
          and (select private.can_evaluate_application(e.application_id))
    )
);

create policy evaluation_scores_delete_own_draft
on public.evaluation_scores
for delete
to authenticated
using (
    exists (
        select 1
        from public.evaluations as e
        where e.id = evaluation_id
          and e.evaluator_id = (select auth.uid())
          and e.status = 'draft'
          and (select private.can_evaluate_application(e.application_id))
    )
);


-- ============================================================
-- 22. PRIVILÈGES ET RLS DES DÉCISIONS
-- ============================================================

revoke all on public.application_decisions
from anon, authenticated;

grant select on public.application_decisions
to authenticated;

create policy application_decisions_read_authorized
on public.application_decisions
for select
to authenticated
using (
    (select private.can_access_application(application_id))
);


-- ============================================================
-- 23. VUE DES RÉSULTATS D'ÉVALUATION
-- ============================================================

create view public.evaluation_results
with (security_invoker = true)
as
select
    e.id as evaluation_id,
    e.application_id,
    e.evaluator_id,
    e.status,
    e.submitted_at,

    coalesce(scores.total_score, 0)::numeric(12, 2)
        as total_score,

    coalesce(criteria.max_total_points, 0)::numeric(12, 2)
        as max_total_points,

    case
        when coalesce(criteria.max_total_points, 0) > 0
        then round(
            (
                scores.total_score
                / criteria.max_total_points
            ) * 100,
            2
        )
        else null
    end as score_percentage,

    coalesce(criteria.criteria_count, 0)
        as criteria_count,

    coalesce(scores.scored_count, 0)
        as scored_count,

    e.created_at

from public.evaluations as e

inner join public.applications as a
    on a.id = e.application_id

left join lateral (
    select
        sum(es.score) as total_score,
        count(*) as scored_count
    from public.evaluation_scores as es
    where es.evaluation_id = e.id
) as scores on true

left join lateral (
    select
        sum(ec.max_points) as max_total_points,
        count(*) as criteria_count
    from public.evaluation_criteria as ec
    where ec.offer_id = a.offer_id
) as criteria on true;

revoke all on public.evaluation_results
from anon, authenticated;

grant select on public.evaluation_results
to authenticated;


-- ============================================================
-- FIN DE LA MIGRATION 004
-- ============================================================

commit;
