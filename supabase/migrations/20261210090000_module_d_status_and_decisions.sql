-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Module D : décisions administratives et gestion des statuts
--
-- Migration additive (aucune ancienne migration n'est modifiée,
-- aucune donnée n'est supprimée ni convertie).
--
-- Décisions appliquées : D01 (nomenclature officielle des statuts,
-- confirmée par le client). Les transitions non précisées par le
-- client suivent un comportement SÛR (voir docs/MODULE_D_STATUTS.md,
-- section « Points à préciser ») : aucune règle n'a été supposée.
--
-- Compatibilité module F (D14, D37 à D39) : aucune colonne
-- offer_version_id n'est supposée ; une décision enregistrée n'est
-- jamais réécrite (historiques immuables) et ne dépend que de la
-- candidature, dont les copies figées ne changent pas.
-- ============================================================

begin;

-- ============================================================
-- 1. NOMENCLATURE OFFICIELLE DES STATUTS (D01)
-- ============================================================

create table public.application_status_definitions (
    code text primary key,
    label_fr text not null,
    description_fr text not null,
    sort_order integer not null unique,
    is_decision boolean not null,
    decision_category text,
    is_terminal boolean not null,

    constraint application_status_definitions_code_check
        check (code ~ '^[a-z][a-z_]{1,29}$'),

    constraint application_status_definitions_category_check
        check (
            (is_decision and decision_category in ('admissibility', 'selection', 'final'))
            or (not is_decision and decision_category is null)
        )
);

insert into public.application_status_definitions
    (code, label_fr, description_fr, sort_order, is_decision, decision_category, is_terminal)
values
    ('draft', 'Brouillon',
     'Candidature préparée mais non soumise.', 10, false, null, false),
    ('submitted', 'Soumise',
     'Candidature transmise par le candidat.', 20, false, null, false),
    ('under_review', 'En cours d''examen',
     'Dossier en cours de vérification par l''administration.', 30, false, null, false),
    ('admissible', 'Admissible',
     'Candidat remplissant les conditions de recevabilité et pouvant poursuivre le processus.',
     40, true, 'admissibility', false),
    ('non_admissible', 'Non admissible',
     'Candidat ne remplissant pas les conditions requises.',
     50, true, 'admissibility', true),
    ('shortlisted', 'Présélectionné',
     'Candidat retenu pour poursuivre la sélection.',
     60, true, 'selection', false),
    ('waitlisted', 'Liste d''attente',
     'Candidat admissible placé en attente d''une décision définitive.',
     70, true, 'selection', false),
    ('accepted', 'Accepté',
     'Candidat définitivement retenu.',
     80, true, 'final', true),
    ('rejected', 'Rejeté',
     'Candidat non retenu à l''issue du processus de sélection.',
     90, true, 'final', true);

-- Contraintes de statut : ajout d'admissible et non_admissible.
-- Les valeurs existantes restent valides (aucune conversion).
alter table public.applications
    drop constraint applications_status_check;

alter table public.applications
    add constraint applications_status_check
    check (
        status in (
            'draft', 'submitted', 'under_review', 'admissible',
            'non_admissible', 'shortlisted', 'waitlisted',
            'accepted', 'rejected'
        )
    );

alter table public.notification_jobs
    drop constraint notification_jobs_status_value_check;

alter table public.notification_jobs
    add constraint notification_jobs_status_value_check
    check (
        application_status in (
            'submitted', 'under_review', 'admissible', 'non_admissible',
            'shortlisted', 'waitlisted', 'accepted', 'rejected'
        )
    );

alter table public.candidate_notifications
    drop constraint candidate_notifications_event_check;

alter table public.candidate_notifications
    add constraint candidate_notifications_event_check
    check (
        event_type in (
            'submitted', 'under_review', 'admissible', 'non_admissible',
            'shortlisted', 'waitlisted', 'accepted', 'rejected'
        )
    );


-- ============================================================
-- 2. PERMISSIONS (moindre privilège)
-- ============================================================
-- applications.decision.manage (existante) : waitlisted, accepted, rejected.
-- applications.status.update (existante) : conservée, n'ouvre plus
-- aucune transition (les droits sont portés par la matrice).

insert into public.permissions (code, name, description)
values
    ('applications.review.manage',
     'Instruire les dossiers',
     'Mettre un dossier en examen et déclarer son admissibilité ou sa non-admissibilité.'),
    ('applications.shortlist.manage',
     'Présélectionner les candidats',
     'Présélectionner un candidat admissible.'),
    ('applications.history.read_internal',
     'Consulter les motifs internes',
     'Consulter les motifs internes et confidentiels des changements de statut et des décisions.')
on conflict (code) do nothing;

insert into public.role_permissions (role_code, permission_code)
values
    ('super_admin', 'applications.review.manage'),
    ('super_admin', 'applications.shortlist.manage'),
    ('super_admin', 'applications.history.read_internal'),
    ('recruitment_admin', 'applications.review.manage'),
    ('recruitment_admin', 'applications.shortlist.manage'),
    ('recruitment_admin', 'applications.history.read_internal')
on conflict (role_code, permission_code) do nothing;


-- ============================================================
-- 3. MATRICE DES TRANSITIONS (source de vérité unique)
-- ============================================================
-- La soumission (draft -> submitted) est faite par le candidat via
-- submit_application : elle ne figure pas dans cette matrice.

create table public.application_status_transitions (
    from_status text not null
        references public.application_status_definitions(code),
    to_status text not null
        references public.application_status_definitions(code),
    required_permission text not null
        references public.permissions(code),
    requires_internal_reason boolean not null,

    primary key (from_status, to_status),

    constraint application_status_transitions_distinct
        check (from_status <> to_status)
);

insert into public.application_status_transitions
    (from_status, to_status, required_permission, requires_internal_reason)
values
    ('submitted',    'under_review',   'applications.review.manage',    false),
    ('under_review', 'admissible',     'applications.review.manage',    true),
    ('under_review', 'non_admissible', 'applications.review.manage',    true),
    ('admissible',   'shortlisted',    'applications.shortlist.manage', true),
    ('admissible',   'waitlisted',     'applications.decision.manage',  true),
    ('admissible',   'rejected',       'applications.decision.manage',  true),
    ('shortlisted',  'waitlisted',     'applications.decision.manage',  true),
    ('shortlisted',  'accepted',       'applications.decision.manage',  true),
    ('shortlisted',  'rejected',       'applications.decision.manage',  true),
    ('waitlisted',   'accepted',       'applications.decision.manage',  true),
    ('waitlisted',   'rejected',       'applications.decision.manage',  true);

alter table public.application_status_definitions enable row level security;
alter table public.application_status_transitions enable row level security;

revoke all on public.application_status_definitions from anon, authenticated;
revoke all on public.application_status_transitions from anon, authenticated;
grant select on public.application_status_definitions to authenticated;
grant select on public.application_status_transitions to authenticated;

create policy application_status_definitions_read
on public.application_status_definitions
for select to authenticated
using (true);

-- La matrice (et ses permissions) n'est lisible que par le personnel.
create policy application_status_transitions_read_staff
on public.application_status_transitions
for select to authenticated
using (
    (select private.has_permission('applications.read.all'))
    or (select private.has_permission('applications.read.assigned'))
);


-- ============================================================
-- 4. HISTORIQUES : COLONNES, INTÉGRITÉ, IMMUTABILITÉ
-- ============================================================

alter table public.application_status_history
    add column internal_reason text,
    add column request_id uuid;

alter table public.application_status_history
    add constraint application_status_history_reason_check
    check (
        internal_reason is null
        or char_length(btrim(internal_reason)) between 3 and 2000
    );

alter table public.application_status_history
    add constraint application_status_history_message_length
    check (public_message is null or char_length(public_message) <= 2000);

-- Une demande répétée (double clic) ne produit jamais deux lignes.
create unique index application_status_history_request_idx
    on public.application_status_history(application_id, request_id)
    where request_id is not null;

alter table public.application_decisions
    add column decision_category text,
    add column internal_reason text,
    add column history_id bigint
        references public.application_status_history(id) on delete restrict,
    add column request_id uuid;

alter table public.application_decisions
    drop constraint application_decisions_type_check;

alter table public.application_decisions
    add constraint application_decisions_type_check
    check (
        decision in (
            'admissible', 'non_admissible', 'shortlisted',
            'waitlisted', 'accepted', 'rejected'
        )
    );

alter table public.application_decisions
    add constraint application_decisions_category_check
    check (decision_category in ('admissibility', 'selection', 'final'));

alter table public.application_decisions
    add constraint application_decisions_reason_check
    check (
        internal_reason is null
        or char_length(btrim(internal_reason)) between 3 and 2000
    );

-- Décisions déjà enregistrées avant ce module : catégorie déduite
-- de façon déterministe de leur type (aucune autre donnée modifiée).
update public.application_decisions
set decision_category = case decision
    when 'waitlisted' then 'selection'
    else 'final'
end
where decision_category is null;

alter table public.application_decisions
    alter column decision_category set not null;

create unique index application_decisions_request_idx
    on public.application_decisions(application_id, request_id)
    where request_id is not null;

-- Un auteur de décision ne peut plus être effacé silencieusement :
-- un compte ayant agi est désactivé, jamais supprimé (cf. D10).
alter table public.application_status_history
    drop constraint application_status_history_changed_by_fkey;
alter table public.application_status_history
    add constraint application_status_history_changed_by_fkey
    foreign key (changed_by) references auth.users(id) on delete restrict;

alter table public.application_decisions
    drop constraint application_decisions_decided_by_fkey;
alter table public.application_decisions
    add constraint application_decisions_decided_by_fkey
    foreign key (decided_by) references auth.users(id) on delete restrict;

-- Immutabilité : aucune modification, suppression ni troncature.
create or replace function private.reject_history_change()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    raise exception
        'Cet historique est immuable : aucune modification ni suppression n''est possible.';
end;
$function$;

revoke all on function private.reject_history_change()
    from public, anon, authenticated;

create trigger application_status_history_immutable
before update or delete on public.application_status_history
for each row execute function private.reject_history_change();

create trigger application_status_history_no_truncate
before truncate on public.application_status_history
for each statement execute function private.reject_history_change();

create trigger application_decisions_immutable
before update or delete on public.application_decisions
for each row execute function private.reject_history_change();

create trigger application_decisions_no_truncate
before truncate on public.application_decisions
for each statement execute function private.reject_history_change();

-- Les motifs internes ne sont JAMAIS lisibles directement : seules les
-- fonctions ci-dessous (permission applications.history.read_internal)
-- les renvoient. Droits de lecture limités aux colonnes non internes.
revoke select on public.application_status_history from authenticated;
grant select (
    id, application_id, old_status, new_status,
    changed_by, public_message, changed_at
) on public.application_status_history to authenticated;

revoke select on public.application_decisions from authenticated;
grant select (
    id, application_id, previous_status, decision, decision_category,
    decided_by, public_message, decided_at
) on public.application_decisions to authenticated;


-- ============================================================
-- 5. FERMETURE DU CHEMIN DIRECT DE MODIFICATION DES STATUTS
-- ============================================================
-- Tout changement de statut passe par change_application_status().
-- Le candidat soumet via submit_application() (SECURITY DEFINER).

revoke update (status, status_message)
on public.applications from authenticated;

drop policy if exists applications_admin_update_status on public.applications;

-- Ancienne garde et ancien journal de décision : remplacés par la
-- matrice et par le journal unique ci-dessous.
drop trigger if exists applications_decision_permission_guard on public.applications;
drop function if exists private.guard_final_application_decision();

drop trigger if exists application_decisions_after_status_update on public.applications;
drop function if exists private.log_application_decision();


-- ============================================================
-- 6. GARDE-FOU DE WORKFLOW (appliqué même hors API)
-- ============================================================

create or replace function private.guard_status_workflow()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_ctx jsonb;
    v_transition public.application_status_transitions%rowtype;
begin
    -- La soumission est contrôlée par enforce_application_state.
    if old.status = 'draft' and new.status = 'submitted' then
        return new;
    end if;

    v_ctx := nullif(pg_catalog.current_setting('recruitment.status_change', true), '')::jsonb;

    if v_ctx is null
       or v_ctx ->> 'application_id' is distinct from old.id::text
       or v_ctx ->> 'new_status' is distinct from new.status then
        raise exception
            'Le statut d''une candidature ne peut être modifié que par la fonction change_application_status.';
    end if;

    select *
    into v_transition
    from public.application_status_transitions as t
    where t.from_status = old.status
      and t.to_status = new.status;

    if not found then
        raise exception 'Cette transition de statut n''est pas autorisée.';
    end if;

    if not (select private.has_permission(v_transition.required_permission)) then
        raise exception
            'Vous n''êtes pas autorisé à effectuer cette transition de statut.';
    end if;

    if v_transition.requires_internal_reason
       and pg_catalog.char_length(
               pg_catalog.btrim(coalesce(v_ctx ->> 'internal_reason', ''))
           ) < 3 then
        raise exception 'Un motif interne est obligatoire pour cette décision.';
    end if;

    return new;
end;
$function$;

revoke all on function private.guard_status_workflow()
    from public, anon, authenticated;

create trigger applications_status_workflow_guard
before update of status on public.applications
for each row
when (old.status is distinct from new.status)
execute function private.guard_status_workflow();


-- ============================================================
-- 7. enforce_application_state : le workflow est délégué à la matrice
-- ============================================================
-- Seul le bloc de transition de statut est modifié ; le reste de la
-- fonction (soumission, immutabilité des copies figées) est inchangé.

create or replace function private.enforce_application_state()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_profile public.profiles%rowtype;
    v_offer public.recruitment_offers%rowtype;
begin
    if old.status = 'draft' and new.status = 'submitted' then

        -- Seul le candidat propriétaire peut soumettre.
        if (select auth.uid()) is null
           or old.candidate_id is distinct from (select auth.uid()) then
            raise exception
                'Vous ne pouvez soumettre que votre propre candidature.';
        end if;

        -- Vérification du rôle candidat.
        if not exists (
            select 1
            from public.user_roles as ur
            where ur.user_id = old.candidate_id
              and ur.role_code = 'candidate'
        ) then
            raise exception
                'Ce compte ne possède pas le rôle candidat.';
        end if;

        -- Vérification des deux coordonnées.
        select *
        into v_profile
        from public.profiles
        where id = old.candidate_id;

        if not found
           or v_profile.email_verified_at is null
           or v_profile.phone_verified_at is null then
            raise exception
                'Vous devez vérifier votre adresse e-mail et votre téléphone avant de postuler.';
        end if;

        -- Verrouiller l'offre pendant la vérification.
        select *
        into v_offer
        from public.recruitment_offers
        where id = old.offer_id
        for share;

        if not found
           or v_offer.status <> 'published'
           or v_offer.opens_at is null
           or v_offer.closes_at is null
           or pg_catalog.now() < v_offer.opens_at
           or pg_catalog.now() >= v_offer.closes_at then
            raise exception
                'Cette offre n''accepte plus de candidatures.';
        end if;

        -- Vérifier toutes les pièces obligatoires.
        if exists (
            select 1
            from public.offer_required_documents as rd
            where rd.offer_id = old.offer_id
              and rd.is_required = true
            and not exists (
                select 1
                from public.application_documents as ad
                inner join storage.objects as so
                    on so.bucket_id = ad.storage_bucket
                and so.name = ad.storage_path
                where ad.application_id = old.id
                and ad.required_document_id = rd.id
            )
        ) then
            raise exception
                'Certaines pièces justificatives obligatoires sont manquantes.';
        end if;

        -- Vérifier tous les champs obligatoires.
        if exists (
            select 1
            from public.offer_form_fields as f
            where f.offer_id = old.offer_id
              and f.is_active = true
              and f.is_required = true
              and not exists (
                  select 1
                  from public.application_answers as aa
                  where aa.application_id = old.id
                    and aa.field_key = f.field_key
                    and aa.answer <> 'null'::jsonb
                    and not (
                        jsonb_typeof(aa.answer) = 'string'
                        and pg_catalog.btrim(aa.answer #>> '{}') = ''
                    )
              )
        ) then
            raise exception
                'Certains champs obligatoires du formulaire ne sont pas renseignés.';
        end if;

        -- Conserver la période exacte de l'offre.
        -- Intervalle semi-ouvert : [début, fin).
        new.recruitment_period :=
            pg_catalog.tstzrange(
                v_offer.opens_at,
                v_offer.closes_at,
                '[)'
            );

        new.submitted_at := pg_catalog.clock_timestamp();

        -- Copie des informations du candidat.
        new.candidate_snapshot := pg_catalog.jsonb_build_object(
            'first_name', v_profile.first_name,
            'last_name', v_profile.last_name,
            'email', v_profile.email,
            'phone', v_profile.phone,
            'email_verified_at', v_profile.email_verified_at,
            'phone_verified_at', v_profile.phone_verified_at
        );

        -- Copie des conditions de l'offre.
        new.offer_snapshot := pg_catalog.jsonb_build_object(
            'reference', v_offer.reference,
            'title', v_offer.title,
            'summary', v_offer.summary,
            'description', v_offer.description,
            'application_instructions', v_offer.application_instructions,
            'eligibility_criteria', v_offer.eligibility_criteria,
            'location', v_offer.location,
            'opens_at', v_offer.opens_at,
            'closes_at', v_offer.closes_at,
            'documents', (
                select coalesce(
                    pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'title', od.title,
                            'document_type', od.document_type,
                            'original_filename', od.original_filename,
                            'is_public', od.is_public
                        )
                        order by od.display_order
                    ),
                    '[]'::jsonb
                )
                from public.offer_documents as od
                where od.offer_id = old.offer_id
            )
        );

        -- Copie des pièces demandées.
        new.required_documents_snapshot := (
            select coalesce(
                pg_catalog.jsonb_agg(
                    pg_catalog.jsonb_build_object(
                        'code', rd.code,
                        'name', rd.name,
                        'description', rd.description,
                        'is_required', rd.is_required,
                        'allowed_mime_types', rd.allowed_mime_types,
                        'max_file_size_bytes', rd.max_file_size_bytes
                    )
                    order by rd.display_order
                ),
                '[]'::jsonb
            )
            from public.offer_required_documents as rd
            where rd.offer_id = old.offer_id
        );

        -- Copie de la structure du formulaire.
        new.form_fields_snapshot := (
            select coalesce(
                pg_catalog.jsonb_agg(
                    pg_catalog.jsonb_build_object(
                        'field_key', f.field_key,
                        'label', f.label,
                        'help_text', f.help_text,
                        'field_type', f.field_type,
                        'is_required', f.is_required,
                        'options', f.options,
                        'validation_rules', f.validation_rules
                    )
                    order by f.display_order
                ),
                '[]'::jsonb
            )
            from public.offer_form_fields as f
            where f.offer_id = old.offer_id
              and f.is_active = true
        );

        new.status_message := null;

    elsif old.status <> 'draft' then

        -- Les données de la candidature soumise sont immuables.
        if new.id is distinct from old.id
           or new.offer_id is distinct from old.offer_id
           or new.candidate_id is distinct from old.candidate_id
           or new.recruitment_period is distinct from old.recruitment_period
           or new.submitted_at is distinct from old.submitted_at
           or new.candidate_snapshot is distinct from old.candidate_snapshot
           or new.offer_snapshot is distinct from old.offer_snapshot
           or new.required_documents_snapshot is distinct from old.required_documents_snapshot
           or new.form_fields_snapshot is distinct from old.form_fields_snapshot
           or new.created_at is distinct from old.created_at then
            raise exception
                'Les informations d''une candidature soumise ne peuvent pas être modifiées.';
        end if;

        if new.status is distinct from old.status then

            -- Workflow, permissions et motifs : private.guard_status_workflow()
            -- (matrice public.application_status_transitions, module D).
            null;

        elsif new.status_message is distinct from old.status_message
              and not (select private.has_permission('applications.status.update')) then
            raise exception
                'Vous ne pouvez pas modifier ce message.';
        end if;

    elsif new.status is distinct from old.status then
        raise exception
            'Un brouillon doit obligatoirement être soumis avant tout changement de statut.';
    end if;

    new.updated_at := pg_catalog.now();

    return new;
end;
$function$;

revoke all on function private.enforce_application_state()
    from public, anon, authenticated;


-- ============================================================
-- 8. HISTORIQUE ET DÉCISIONS : UNE SEULE ÉCRITURE ATOMIQUE
-- ============================================================

create or replace function private.log_application_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_ctx jsonb;
    v_def public.application_status_definitions%rowtype;
    v_history_id bigint;
    v_reason text;
    v_request uuid;
begin
    if new.status is not distinct from old.status then
        return new;
    end if;

    v_ctx := nullif(pg_catalog.current_setting('recruitment.status_change', true), '')::jsonb;

    if v_ctx is not null
       and v_ctx ->> 'application_id' = new.id::text then
        v_reason := nullif(pg_catalog.btrim(v_ctx ->> 'internal_reason'), '');
        v_request := nullif(v_ctx ->> 'request_id', '')::uuid;
    end if;

    insert into public.application_status_history (
        application_id, old_status, new_status, changed_by,
        public_message, internal_reason, request_id
    )
    values (
        new.id, old.status, new.status, (select auth.uid()),
        new.status_message, v_reason, v_request
    )
    returning id into v_history_id;

    select *
    into v_def
    from public.application_status_definitions
    where code = new.status;

    if v_def.is_decision then
        insert into public.application_decisions (
            application_id, previous_status, decision, decision_category,
            decided_by, public_message, internal_reason, history_id, request_id
        )
        values (
            new.id, old.status, new.status, v_def.decision_category,
            (select auth.uid()), new.status_message, v_reason,
            v_history_id, v_request
        );
    end if;

    return new;
end;
$function$;

revoke all on function private.log_application_status_change()
    from public, anon, authenticated;


-- ============================================================
-- 9. JOURNAL D'AUDIT (module I) : métadonnées enrichies
-- ============================================================
-- Aucun motif interne dans le journal : seulement des références.

create or replace function private.audit_application_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_ctx jsonb;
begin
    if old.status is distinct from new.status then
        v_ctx := nullif(pg_catalog.current_setting('recruitment.status_change', true), '')::jsonb;

        perform private.write_audit_log(
            'application.status_changed',
            'application',
            new.id,
            pg_catalog.jsonb_strip_nulls(
                pg_catalog.jsonb_build_object(
                    'old_status', old.status,
                    'new_status', new.status,
                    'candidate_id', new.candidate_id,
                    'offer_id', new.offer_id,
                    'request_id', v_ctx ->> 'request_id',
                    'has_internal_reason',
                        (nullif(pg_catalog.btrim(v_ctx ->> 'internal_reason'), '') is not null),
                    'has_public_message',
                        (nullif(pg_catalog.btrim(new.status_message), '') is not null)
                )
            )
        );
    end if;

    return new;
end;
$function$;

revoke all on function private.audit_application_status()
    from public, anon, authenticated;

create or replace function private.audit_application_decision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    perform private.write_audit_log(
        'application.final_decision',
        'application_decision',
        new.application_id,
        pg_catalog.jsonb_build_object(
            'decision_id', new.id,
            'decision', new.decision,
            'decision_category', new.decision_category,
            'previous_status', new.previous_status,
            'decided_by', new.decided_by,
            'history_id', new.history_id
        )
    );

    return new;
end;
$function$;

revoke all on function private.audit_application_decision()
    from public, anon, authenticated;


-- ============================================================
-- 10. NOTIFICATIONS (module H) : nouveaux statuts
-- ============================================================

create or replace function private.enqueue_application_notifications()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_profile public.profiles%rowtype;

    v_offer_reference text;
    v_offer_title text;

    v_event_type text;
    v_template_key text;

    v_title text;
    v_message text;

    v_email_enabled boolean;
    v_sms_enabled boolean;
begin
    -- Ne traiter que les vrais changements de statut.
    if old.status is not distinct from new.status then
        return new;
    end if;

    select *
    into v_profile
    from public.profiles
    where id = new.candidate_id;

    v_offer_reference := coalesce(
        new.offer_snapshot ->> 'reference',
        'offre'
    );

    v_offer_title := coalesce(
        new.offer_snapshot ->> 'title',
        'votre offre'
    );

    v_event_type := case
        when new.status = 'submitted'
            then 'application_submitted'
        else 'application_status_changed'
    end;

    v_template_key := 'application.' || new.status;

    -- Messages réservés au candidat.
    v_title := case new.status
        when 'submitted' then 'Candidature reçue'
        when 'under_review' then 'Dossier en cours d''examen'
        when 'admissible' then 'Dossier admissible'
        when 'non_admissible' then 'Dossier non admissible'
        when 'shortlisted' then 'Candidature présélectionnée'
        when 'waitlisted' then 'Candidature sur liste d''attente'
        when 'accepted' then 'Candidature retenue'
        when 'rejected' then 'Résultat de votre candidature'
        else 'Mise à jour de votre candidature'
    end;

    v_message := coalesce(
        nullif(pg_catalog.btrim(new.status_message), ''),
        case new.status
            when 'submitted' then
                'Votre candidature pour '
                || v_offer_title
                || ' ('
                || v_offer_reference
                || ') a été enregistrée. Votre dossier est désormais verrouillé.'

            when 'under_review' then
                'Votre dossier pour '
                || v_offer_title
                || ' est actuellement en cours d''examen.'

            when 'admissible' then
                'Votre dossier pour '
                || v_offer_title
                || ' a été déclaré admissible. Cette décision ne constitue pas une décision de recrutement.'

            when 'non_admissible' then
                'Votre dossier pour '
                || v_offer_title
                || ' ne remplit pas les conditions de recevabilité requises.'

            when 'shortlisted' then
                'Votre candidature pour '
                || v_offer_title
                || ' a été présélectionnée.'

            when 'waitlisted' then
                'Votre candidature pour '
                || v_offer_title
                || ' a été placée sur liste d''attente.'

            when 'accepted' then
                'Votre candidature pour '
                || v_offer_title
                || ' a été retenue.'

            when 'rejected' then
                'La décision concernant votre candidature pour '
                || v_offer_title
                || ' est désormais disponible.'

            else
                'Le statut de votre candidature a été mis à jour.'
        end
    );

    -- Toujours créer une notification dans l'espace candidat.
    insert into public.candidate_notifications (
        candidate_id,
        application_id,
        event_type,
        title,
        message
    )
    values (
        new.candidate_id,
        new.id,
        new.status,
        v_title,
        v_message
    )
    on conflict (application_id, event_type) do nothing;


    if v_profile.id is null then
        return new;
    end if;

    v_email_enabled :=
        v_profile.notification_channel_preference
        in ('email', 'both');

    v_sms_enabled :=
        v_profile.notification_channel_preference
        in ('sms', 'both');


    -- Enregistrer une tâche e-mail si l'adresse est vérifiée.
    if v_email_enabled
       and v_profile.email_verified_at is not null
       and nullif(pg_catalog.btrim(v_profile.email), '') is not null then

        insert into public.notification_jobs (
            candidate_id,
            application_id,
            event_type,
            application_status,
            channel,
            recipient_address,
            template_key,
            payload,
            idempotency_key
        )
        values (
            new.candidate_id,
            new.id,
            v_event_type,
            new.status,
            'email',
            v_profile.email,
            v_template_key,
            pg_catalog.jsonb_build_object(
                'application_id', new.id,
                'offer_reference', v_offer_reference,
                'offer_title', v_offer_title,
                'status', new.status,
                'public_message', v_message
            ),
            new.id::text || ':' || new.status || ':email'
        )
        on conflict (idempotency_key) do nothing;

    end if;


    -- Enregistrer une tâche SMS si le numéro est vérifié.
    if v_sms_enabled
       and v_profile.phone_verified_at is not null
       and nullif(pg_catalog.btrim(v_profile.phone), '') is not null then

        insert into public.notification_jobs (
            candidate_id,
            application_id,
            event_type,
            application_status,
            channel,
            recipient_address,
            template_key,
            payload,
            idempotency_key
        )
        values (
            new.candidate_id,
            new.id,
            v_event_type,
            new.status,
            'sms',
            v_profile.phone,
            v_template_key,
            pg_catalog.jsonb_build_object(
                'application_id', new.id,
                'offer_reference', v_offer_reference,
                'offer_title', v_offer_title,
                'status', new.status,
                'public_message', v_message
            ),
            new.id::text || ':' || new.status || ':sms'
        )
        on conflict (idempotency_key) do nothing;

    end if;

    return new;
end;
$function$;

revoke all on function private.enqueue_application_notifications()
    from public, anon, authenticated;

insert into public.notification_templates
    (template_key, channel, version, subject, body_text, body_html, is_active)
select
    'application.' || s.status,
    'email',
    1,
    s.label || ' — {{offer_reference}}',
    E'Bonjour,\n\n{{message}}\n\nOffre : {{offer_title}}\nRéférence : {{offer_reference}}\n\n'
        || 'Ce message est envoyé automatiquement par la plateforme de recrutement.',
    '<!doctype html><html lang="fr"><head><meta charset="utf-8">'
        || '<meta name="viewport" content="width=device-width, initial-scale=1">'
        || '<title>' || s.label || '</title></head>'
        || '<body style="font-family: Arial, sans-serif; color: #222; line-height: 1.6;">'
        || '<main style="max-width: 600px; margin: 24px auto; padding: 24px;">'
        || '<h2>' || s.label || '</h2><p>Bonjour,</p><p>{{message}}</p>'
        || '<p><strong>Offre :</strong> {{offer_title}}</p>'
        || '<p><strong>Référence :</strong> {{offer_reference}}</p><hr>'
        || '<p style="font-size: 12px; color: #666;">Ce message est envoyé automatiquement '
        || 'par la plateforme de recrutement. Merci de ne pas répondre à cet e-mail.</p>'
        || '</main></body></html>',
    true
from (values
    ('admissible', 'Dossier admissible'),
    ('non_admissible', 'Dossier non admissible')
) as s(status, label)
on conflict do nothing;

-- SMS générique : aucun détail de décision par SMS (D28, provisoire).
insert into public.notification_templates
    (template_key, channel, version, subject, body_text, is_active)
select
    'application.' || s.status,
    'sms',
    1,
    null,
    'Recrutement : votre candidature {{offer_reference}} a été mise à jour. '
        || 'Connectez-vous pour consulter le détail.',
    true
from (values ('admissible'), ('non_admissible')) as s(status)
on conflict do nothing;


-- ============================================================
-- 11. MODULE B : filtrage par les nouveaux statuts
-- ============================================================

create or replace function public.search_applications(p_offer_id uuid, p_filter_id uuid DEFAULT NULL::uuid, p_criteria jsonb DEFAULT NULL::jsonb, p_match_mode text DEFAULT 'all'::text, p_scope text DEFAULT 'matching'::text, p_statuses text[] DEFAULT NULL::text[], p_search text DEFAULT NULL::text, p_sort_field text DEFAULT 'submitted_at'::text, p_sort_direction text DEFAULT 'desc'::text, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS TABLE(application_id uuid, status text, submitted_at timestamp with time zone, candidate_first_name text, candidate_last_name text, matches_filter boolean, criteria_results jsonb, total_count bigint)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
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
                    'submitted', 'under_review', 'admissible', 'non_admissible',
                    'shortlisted', 'waitlisted', 'accepted', 'rejected'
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


-- ============================================================
-- 11 bis. MODULE G : fiche de dossier, colonnes d'historique explicites
-- ============================================================
-- La fiche s'exécute avec les droits de l'appelant : « select * » ne
-- peut plus lire les colonnes internes (motifs) de l'historique.

create or replace function public.get_application_detail(p_application_id uuid, p_context jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
    v_application public.applications%rowtype;
    v_receipt text;
    v_answers jsonb;
    v_documents jsonb;
    v_history jsonb;
    v_audit_result text;
begin
    if (select auth.uid()) is null then
        raise exception using
            errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if p_application_id is null then
        raise exception 'La candidature est obligatoire.';
    end if;

    -- Toute consultation passe par le journal, même lors d'un appel RPC direct.
    v_audit_result := public.record_access_event(
        'viewed',
        p_application_id,
        null,
        case
            when pg_catalog.jsonb_typeof(p_context) = 'object'
             and pg_catalog.octet_length(p_context::text) <= 1000
            then p_context
            else '{}'::jsonb
        end
    );

    -- Un résultat refusé est retourné normalement afin que l'entrée
    -- d'audit ne soit pas annulée par une exception.
    if v_audit_result <> 'recorded'
       or not (select private.can_review_application(p_application_id)) then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select a.*
    into v_application
    from public.applications as a
    where a.id = p_application_id;

    if not found then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    if v_application.status = 'draft' or v_application.submitted_at is null then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select r.reference
    into v_receipt
    from public.application_receipts as r
    where r.application_id = p_application_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'field_key', x.field_key,
                'answer', x.answer
            )
            order by x.field_key
        ),
        '[]'::jsonb
    )
    into v_answers
    from public.application_answers as x
    where x.application_id = p_application_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'item_no', d.item_no,
                'code', d.code,
                'name', d.name,
                'is_required', d.is_required,
                'document_id', d.document_id,
                'original_filename', d.original_filename,
                'mime_type', d.mime_type,
                'file_size_bytes', d.file_size_bytes,
                'content_check', c.status,
                'previewable',
                    c.status = 'verified'
                    and d.mime_type in (
                        'application/pdf', 'image/jpeg', 'image/png'
                    )
            )
            order by d.item_no
        ),
        '[]'::jsonb
    )
    into v_documents
    from public.get_application_dossier_documents(p_application_id) as d
    left join public.application_document_checks as c
        on c.document_id = d.document_id;

    select coalesce(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'old_status', h.old_status,
                'new_status', h.new_status,
                'changed_at', h.changed_at,
                'public_message', h.public_message,
                'changed_by', h.changed_by
            )
            order by h.changed_at desc, h.id desc
        ),
        '[]'::jsonb
    )
    into v_history
    from (
        select id, application_id, old_status, new_status,
               changed_by, public_message, changed_at
        from public.application_status_history
        where application_id = p_application_id
        order by changed_at desc, id desc
        limit 200
    ) as h;

    return pg_catalog.jsonb_build_object(
        'application', pg_catalog.jsonb_build_object(
            'id', v_application.id,
            'offer_id', v_application.offer_id,
            'status', v_application.status,
            'submitted_at', v_application.submitted_at,
            'status_message', v_application.status_message,
            'receipt_reference', v_receipt
        ),
        'candidate', v_application.candidate_snapshot,
        'offer', v_application.offer_snapshot,
        'form_fields', v_application.form_fields_snapshot,
        'answers', v_answers,
        'documents', v_documents,
        'status_history', v_history
    );
end;
$function$;


-- ============================================================
-- 12. FONCTION DE CHANGEMENT DE STATUT (point d'entrée unique)
-- ============================================================
-- Retour : jsonb { ok, code, message, ... }.
-- Les refus métier sont RETOURNÉS (et journalisés avec outcome='denied')
-- et non levés, sinon l'annulation de la transaction effacerait la trace
-- du refus. Les erreurs de saisie et l'absence d'authentification sont,
-- elles, levées.

create or replace function public.change_application_status(
    p_application_id uuid,
    p_new_status text,
    p_internal_reason text default null,
    p_public_message text default null,
    p_expected_status text default null,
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
    v_app public.applications%rowtype;
    v_transition public.application_status_transitions%rowtype;
    v_def public.application_status_definitions%rowtype;
    v_prev public.application_status_history%rowtype;
    v_hist public.application_status_history%rowtype;
    v_decision_id bigint;
    v_reason text;
    v_message text;
    v_audit_context jsonb;
    v_code text;
    v_text text;
    v_has_transition boolean;
begin
    if v_uid is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    -- ----- Validation des entrées (levée : rien à journaliser) -----
    if p_application_id is null then
        raise exception 'Identifiant de candidature obligatoire.';
    end if;

    select * into v_def
    from public.application_status_definitions
    where code = p_new_status;

    if not found then
        raise exception 'Statut demandé inconnu.';
    end if;

    if p_expected_status is not null and not exists (
        select 1 from public.application_status_definitions
        where code = p_expected_status
    ) then
        raise exception 'Statut attendu inconnu.';
    end if;

    v_reason := nullif(pg_catalog.btrim(p_internal_reason), '');
    v_message := nullif(pg_catalog.btrim(p_public_message), '');

    if v_reason is not null
       and pg_catalog.char_length(v_reason) not between 3 and 2000 then
        raise exception
            'Le motif interne doit comporter de 3 à 2000 caractères.';
    end if;

    if v_message is not null
       and pg_catalog.char_length(v_message) > 2000 then
        raise exception
            'Le message au candidat ne peut pas dépasser 2000 caractères.';
    end if;

    v_audit_context := pg_catalog.jsonb_strip_nulls(
        pg_catalog.jsonb_build_object(
            'ip', pg_catalog.left(nullif(p_context ->> 'ip', ''), 45),
            'user_agent', pg_catalog.left(nullif(p_context ->> 'user_agent', ''), 200)
        )
    );

    -- ----- Accès : aucune fuite d'existence -----
    perform 1 from public.applications where id = p_application_id;

    if not found
       or not (select private.can_access_application(p_application_id)) then
        return pg_catalog.jsonb_build_object(
            'ok', false, 'code', 'not_found',
            'message', 'Candidature introuvable.');
    end if;

    -- ----- Verrou : sérialise les décisions concurrentes -----
    select * into v_app
    from public.applications
    where id = p_application_id
    for update;

    -- ----- Demande déjà traitée (double clic, rejeu) -----
    if p_request_id is not null then
        select * into v_prev
        from public.application_status_history
        where application_id = p_application_id
          and request_id = p_request_id;

        if found then
            if v_prev.new_status = p_new_status
               and v_prev.changed_by is not distinct from v_uid then
                select d.id into v_decision_id
                from public.application_decisions as d
                where d.history_id = v_prev.id;

                return pg_catalog.jsonb_build_object(
                    'ok', true,
                    'replayed', true,
                    'application_id', p_application_id,
                    'previous_status', v_prev.old_status,
                    'new_status', v_prev.new_status,
                    'status_label', v_def.label_fr,
                    'history_id', v_prev.id,
                    'decision_id', v_decision_id,
                    'changed_at', v_prev.changed_at);
            end if;

            v_code := 'request_id_conflict';
            v_text := 'Cet identifiant de demande a déjà été utilisé pour une autre opération.';
        end if;
    end if;

    -- ----- Règles de refus (journalisées) -----
    if v_code is null then
        select * into v_transition
        from public.application_status_transitions
        where from_status = v_app.status
          and to_status = p_new_status;

        v_has_transition := found;

        if v_app.candidate_id = v_uid then
            v_code := 'own_application';
            v_text := 'Vous ne pouvez pas modifier le statut de votre propre candidature.';

        -- Aucun droit sur le workflow : refus sans révéler l'état du dossier.
        elsif not exists (
            select 1
            from public.application_status_transitions as t
            where (select private.has_permission(t.required_permission))
        ) then
            v_code := 'forbidden';
            v_text := 'Vous n''êtes pas autorisé à modifier le statut de cette candidature.';

        elsif p_expected_status is not null
              and p_expected_status <> v_app.status then
            v_code := 'stale_status';
            v_text := 'Le statut de la candidature a changé depuis votre dernière consultation.';

        elsif v_app.status = p_new_status then
            v_code := 'already_in_status';
            v_text := 'La candidature est déjà dans ce statut.';

        elsif not v_has_transition then
            v_code := 'transition_not_allowed';
            v_text := 'Cette transition de statut n''est pas autorisée.';

        elsif not (select private.has_permission(v_transition.required_permission)) then
            v_code := 'forbidden';
            v_text := 'Vous n''êtes pas autorisé à effectuer cette transition de statut.';

        elsif v_transition.requires_internal_reason and v_reason is null then
            v_code := 'reason_required';
            v_text := 'Un motif interne (3 caractères au moins) est obligatoire pour cette décision.';
        end if;
    end if;

    if v_code is not null then
        insert into public.audit_logs (
            actor_id, actor_type, action, entity_type, entity_id,
            outcome, metadata, context
        )
        values (
            v_uid, 'user', 'application.status_change_refused', 'application',
            p_application_id, 'denied',
            pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
                'code', v_code,
                'old_status', v_app.status,
                'requested_status', p_new_status,
                'request_id', p_request_id)),
            v_audit_context);

        return pg_catalog.jsonb_build_object(
            'ok', false, 'code', v_code, 'message', v_text);
    end if;

    -- ----- Application atomique : statut, historique, décision, audit, notifications -----
    perform pg_catalog.set_config(
        'recruitment.status_change',
        pg_catalog.jsonb_build_object(
            'application_id', p_application_id,
            'new_status', p_new_status,
            'internal_reason', v_reason,
            'request_id', p_request_id
        )::text,
        true);

    update public.applications
    set status = p_new_status,
        status_message = v_message
    where id = p_application_id;

    perform pg_catalog.set_config('recruitment.status_change', '', true);

    select * into v_hist
    from public.application_status_history
    where application_id = p_application_id
    order by id desc
    limit 1;

    select d.id into v_decision_id
    from public.application_decisions as d
    where d.history_id = v_hist.id;

    return pg_catalog.jsonb_build_object(
        'ok', true,
        'replayed', false,
        'application_id', p_application_id,
        'previous_status', v_hist.old_status,
        'new_status', v_hist.new_status,
        'status_label', v_def.label_fr,
        'history_id', v_hist.id,
        'decision_id', v_decision_id,
        'changed_at', v_hist.changed_at);
end;
$function$;

revoke all on function public.change_application_status(
    uuid, text, text, text, text, uuid, jsonb
) from public, anon;

grant execute on function public.change_application_status(
    uuid, text, text, text, text, uuid, jsonb
) to authenticated;


-- ============================================================
-- 13. CONSULTATION : HISTORIQUE, DÉCISIONS, MATRICE
-- ============================================================

-- Écrit une consultation sensible au journal (refus compris).
create or replace function private.audit_history_view(
    p_action text,
    p_application_id uuid,
    p_outcome text,
    p_internal boolean,
    p_context jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
    insert into public.audit_logs (
        actor_id, actor_type, action, entity_type, entity_id,
        outcome, metadata, context
    )
    values (
        (select auth.uid()), 'user', p_action, 'application',
        p_application_id, p_outcome,
        pg_catalog.jsonb_build_object('internal_included', p_internal),
        pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
            'ip', pg_catalog.left(nullif(p_context ->> 'ip', ''), 45),
            'user_agent', pg_catalog.left(nullif(p_context ->> 'user_agent', ''), 200)))
    );
end;
$function$;

revoke all on function private.audit_history_view(text, uuid, text, boolean, jsonb)
    from public, anon, authenticated;

create or replace function public.get_application_status_history(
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
    v_internal boolean;
    v_current text;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    select status into v_current
    from public.applications
    where id = p_application_id;

    if not found
       or not (select private.can_review_application(p_application_id)) then
        -- Le refus d'un agent sur un dossier existant est tracé.
        if found and exists (
            select 1 from public.user_roles
            where user_id = v_uid and role_code <> 'candidate'
        ) then
            perform private.audit_history_view(
                'application.status_history_viewed', p_application_id,
                'denied', false, p_context);
        end if;

        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    v_internal := (select private.has_permission('applications.history.read_internal'));

    select coalesce(pg_catalog.jsonb_agg(
        pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
            'id', h.id,
            'old_status', h.old_status,
            'new_status', h.new_status,
            'new_status_label', d.label_fr,
            'changed_by', h.changed_by,
            'changed_at', h.changed_at,
            'public_message', h.public_message,
            'internal_reason', case when v_internal then h.internal_reason end
        )) order by h.id), '[]'::jsonb)
    into v_items
    from public.application_status_history as h
    inner join public.application_status_definitions as d
        on d.code = h.new_status
    where h.application_id = p_application_id;

    if v_internal then
        perform private.audit_history_view(
            'application.status_history_viewed', p_application_id,
            'success', true, p_context);
    end if;

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'current_status', v_current,
        'internal_included', v_internal,
        'items', v_items);
end;
$function$;

revoke all on function public.get_application_status_history(uuid, jsonb)
    from public, anon;
grant execute on function public.get_application_status_history(uuid, jsonb)
    to authenticated;

create or replace function public.get_application_decisions(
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
    v_internal boolean;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not exists (select 1 from public.applications where id = p_application_id)
       or not (select private.can_review_application(p_application_id)) then
        if exists (select 1 from public.applications where id = p_application_id)
           and exists (
               select 1 from public.user_roles
               where user_id = v_uid and role_code <> 'candidate'
           ) then
            perform private.audit_history_view(
                'application.decisions_viewed', p_application_id,
                'denied', false, p_context);
        end if;

        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    v_internal := (select private.has_permission('applications.history.read_internal'));

    select coalesce(pg_catalog.jsonb_agg(
        pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
            'id', dc.id,
            'decision', dc.decision,
            'decision_label', d.label_fr,
            'decision_category', dc.decision_category,
            'previous_status', dc.previous_status,
            'decided_by', dc.decided_by,
            'decided_at', dc.decided_at,
            'public_message', dc.public_message,
            'internal_reason', case when v_internal then dc.internal_reason end
        )) order by dc.id), '[]'::jsonb)
    into v_items
    from public.application_decisions as dc
    inner join public.application_status_definitions as d
        on d.code = dc.decision
    where dc.application_id = p_application_id;

    if v_internal then
        perform private.audit_history_view(
            'application.decisions_viewed', p_application_id,
            'success', true, p_context);
    end if;

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'internal_included', v_internal,
        'items', v_items);
end;
$function$;

revoke all on function public.get_application_decisions(uuid, jsonb)
    from public, anon;
grant execute on function public.get_application_decisions(uuid, jsonb)
    to authenticated;

-- Historique visible par le candidat propriétaire : statut, date,
-- message public. Ni auteur, ni motif interne, ni ancien statut.
create or replace function public.get_my_application_status_history(
    p_application_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_uid uuid := (select auth.uid());
    v_current text;
    v_items jsonb;
begin
    if v_uid is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    select status into v_current
    from public.applications
    where id = p_application_id
      and candidate_id = v_uid;

    if not found then
        return pg_catalog.jsonb_build_object('_access', 'denied');
    end if;

    select coalesce(pg_catalog.jsonb_agg(
        pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
            'status', h.new_status,
            'status_label', d.label_fr,
            'changed_at', h.changed_at,
            'public_message', h.public_message
        )) order by h.id), '[]'::jsonb)
    into v_items
    from public.application_status_history as h
    inner join public.application_status_definitions as d
        on d.code = h.new_status
    where h.application_id = p_application_id;

    return pg_catalog.jsonb_build_object(
        'application_id', p_application_id,
        'current_status', v_current,
        'items', v_items);
end;
$function$;

revoke all on function public.get_my_application_status_history(uuid)
    from public, anon;
grant execute on function public.get_my_application_status_history(uuid)
    to authenticated;

-- Matrice complète, avec le droit de l'appelant pour chaque transition.
create or replace function public.list_application_status_transitions()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
    if (select auth.uid()) is null then
        raise exception using errcode = '28000',
            message = 'Authentification obligatoire.';
    end if;

    if not (
        (select private.has_permission('applications.read.all'))
        or (select private.has_permission('applications.read.assigned'))
    ) then
        raise exception using errcode = '42501',
            message = 'Accès refusé.';
    end if;

    return pg_catalog.jsonb_build_object(
        'statuses', (
            select pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'code', s.code,
                    'label', s.label_fr,
                    'description', s.description_fr,
                    'is_decision', s.is_decision,
                    'decision_category', s.decision_category,
                    'is_terminal', s.is_terminal
                ) order by s.sort_order)
            from public.application_status_definitions as s),
        'transitions', (
            select coalesce(pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'from', t.from_status,
                    'to', t.to_status,
                    'required_permission', t.required_permission,
                    'requires_internal_reason', t.requires_internal_reason,
                    'allowed_for_caller',
                        (select private.has_permission(t.required_permission))
                ) order by t.from_status, t.to_status), '[]'::jsonb)
            from public.application_status_transitions as t)
    );
end;
$function$;

revoke all on function public.list_application_status_transitions()
    from public, anon;
grant execute on function public.list_application_status_transitions()
    to authenticated;


-- ============================================================
-- 14. DOCUMENTATION EN BASE
-- ============================================================

comment on table public.application_status_transitions is
'Matrice des transitions de statut (source de vérité unique). La soumission (draft -> submitted) est faite par le candidat via submit_application.';
comment on column public.application_status_history.internal_reason is
'Motif administratif interne et confidentiel. Jamais exposé au candidat ni aux notifications.';
comment on column public.application_decisions.internal_reason is
'Motif administratif interne et confidentiel. Jamais exposé au candidat ni aux notifications.';
comment on function public.change_application_status(uuid, text, text, text, text, uuid, jsonb) is
'Point d''entrée unique de changement de statut : verrou, matrice, permissions, motif, historique, décision, audit, notifications (atomique).';

commit;
