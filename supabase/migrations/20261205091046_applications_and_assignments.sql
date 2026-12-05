
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 003 : Candidatures et attribution des dossiers
-- ============================================================

begin;

-- ============================================================
-- 1. EXTENSION POUR LES CONTRAINTES DE CHEVAUCHEMENT
-- ============================================================

create extension if not exists btree_gist with schema extensions;


-- ============================================================
-- 2. PERMISSIONS SUPPLÉMENTAIRES
-- ============================================================

insert into public.permissions (code, name, description)
values (
    'applications.assign',
    'Attribuer les dossiers',
    'Attribuer les candidatures aux évaluateurs et observateurs.'
)
on conflict (code) do nothing;

insert into public.role_permissions (role_code, permission_code)
values
('super_admin', 'applications.assign'),
('recruitment_admin', 'applications.assign')
on conflict (role_code, permission_code) do nothing;


-- ============================================================
-- 3. TABLE PRINCIPALE DES CANDIDATURES
-- ============================================================

create table public.applications (
    id uuid primary key default gen_random_uuid(),

    offer_id uuid not null
        references public.recruitment_offers(id) on delete restrict,

    candidate_id uuid not null default auth.uid()
        references auth.users(id) on delete restrict,

    status text not null default 'draft',

    -- Période copiée depuis l'offre lors de la soumission.
    -- Elle ne changera plus après la soumission.
    recruitment_period tstzrange,

    submitted_at timestamptz,

    -- Copies figées au moment de la soumission.
    candidate_snapshot jsonb,
    offer_snapshot jsonb,
    required_documents_snapshot jsonb,
    form_fields_snapshot jsonb,

    -- Message destiné au candidat, jamais une note interne.
    status_message text,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint applications_status_check
        check (
            status in (
                'draft',
                'submitted',
                'under_review',
                'shortlisted',
                'waitlisted',
                'accepted',
                'rejected'
            )
        ),

    constraint applications_status_snapshot_check
        check (
            (
                status = 'draft'
                and submitted_at is null
                and recruitment_period is null
                and candidate_snapshot is null
                and offer_snapshot is null
                and required_documents_snapshot is null
                and form_fields_snapshot is null
            )
            or
            (
                status <> 'draft'
                and submitted_at is not null
                and recruitment_period is not null
                and not isempty(recruitment_period)
                and candidate_snapshot is not null
                and offer_snapshot is not null
                and required_documents_snapshot is not null
                and form_fields_snapshot is not null
            )
        ),

    constraint applications_candidate_offer_unique
        unique (candidate_id, offer_id),

    -- Une seule candidature soumise par candidat sur des
    -- périodes de recrutement qui se chevauchent.
    -- Les brouillons ne bloquent pas une autre candidature.
    constraint applications_no_overlapping_periods
        exclude using gist (
            candidate_id with =,
            recruitment_period with &&
        )
        where (status <> 'draft')
);

create index applications_candidate_id_idx
    on public.applications(candidate_id);

create index applications_offer_id_idx
    on public.applications(offer_id);

create index applications_status_idx
    on public.applications(status);

create index applications_submitted_at_idx
    on public.applications(submitted_at desc);


-- ============================================================
-- 4. ATTRIBUTION DES DOSSIERS
-- ============================================================

create table public.application_assignments (
    id uuid primary key default gen_random_uuid(),

    application_id uuid not null
        references public.applications(id) on delete cascade,

    user_id uuid not null
        references auth.users(id) on delete restrict,

    assignment_type text not null,

    is_active boolean not null default true,

    assigned_by uuid
        references auth.users(id) on delete set null
        default auth.uid(),

    assigned_at timestamptz not null default now(),

    constraint application_assignments_type_check
        check (
            assignment_type in ('evaluator', 'observer')
        ),

    unique (application_id, user_id, assignment_type)
);

create index application_assignments_user_idx
    on public.application_assignments(user_id, is_active);

create index application_assignments_application_idx
    on public.application_assignments(application_id, is_active);


-- ============================================================
-- 5. PIÈCES JUSTIFICATIVES DES CANDIDATURES
-- ============================================================

create table public.application_documents (
    id uuid primary key default gen_random_uuid(),

    application_id uuid not null
        references public.applications(id) on delete cascade,

    required_document_id uuid not null
        references public.offer_required_documents(id) on delete restrict,

    storage_bucket text not null default 'candidate-applications',
    storage_path text not null,

    original_filename text not null,
    mime_type text not null,
    file_size_bytes bigint not null,

    uploaded_by uuid not null default auth.uid()
        references auth.users(id) on delete restrict,

    created_at timestamptz not null default now(),

    constraint application_documents_bucket_check
        check (storage_bucket = 'candidate-applications'),

    constraint application_documents_mime_check
        check (
            mime_type in (
                'application/pdf',
                'image/jpeg',
                'image/png'
            )
        ),

    constraint application_documents_size_check
        check (
            file_size_bytes between 1 and 10485760
        ),

    constraint application_documents_path_check
        check (
            storage_path !~ '(^/|(^|/)\.\.(/|$))'
        ),

    constraint application_documents_filename_check
        check (char_length(btrim(original_filename)) > 0),

    unique (storage_path),
    unique (application_id, required_document_id)
);

create index application_documents_application_idx
    on public.application_documents(application_id);


-- ============================================================
-- 6. RÉPONSES AUX FORMULAIRES
-- ============================================================

create table public.application_answers (
    id uuid primary key default gen_random_uuid(),

    application_id uuid not null
        references public.applications(id) on delete cascade,

    field_key text not null,
    answer jsonb not null,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint application_answers_key_check
        check (field_key ~ '^[a-z][a-z0-9_]*$'),

    unique (application_id, field_key)
);

create index application_answers_application_idx
    on public.application_answers(application_id);


-- ============================================================
-- 7. OBSERVATIONS INTERNES
-- ============================================================

create table public.internal_comments (
    id uuid primary key default gen_random_uuid(),

    application_id uuid not null
        references public.applications(id) on delete cascade,

    created_by uuid not null default auth.uid()
        references auth.users(id) on delete restrict,

    content text not null,

    created_at timestamptz not null default now(),

    constraint internal_comments_content_check
        check (
            char_length(btrim(content)) between 1 and 4000
        )
);

create index internal_comments_application_idx
    on public.internal_comments(application_id, created_at desc);


-- ============================================================
-- 8. HISTORIQUE DES CHANGEMENTS DE STATUT
-- ============================================================

create table public.application_status_history (
    id bigint generated always as identity primary key,

    application_id uuid not null
        references public.applications(id) on delete cascade,

    old_status text,
    new_status text not null,

    changed_by uuid
        references auth.users(id) on delete set null,

    -- Message visible par le candidat.
    public_message text,

    changed_at timestamptz not null default now()
);

create index application_status_history_application_idx
    on public.application_status_history(application_id, changed_at desc);


-- ============================================================
-- 9. FONCTION D'ACCÈS AUX DOSSIERS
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
              (select private.has_permission('applications.read.all'))
              or exists (
                  select 1
                  from public.application_assignments as aa
                  where aa.application_id = a.id
                    and aa.user_id = (select auth.uid())
                    and aa.is_active = true
              )
          )
    );
$function$;

revoke all on function private.can_review_application(uuid)
    from public, anon;

grant execute on function private.can_review_application(uuid)
    to authenticated;


create or replace function private.can_access_application(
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
              a.candidate_id = (select auth.uid())
              or (select private.can_review_application(a.id))
          )
    );
$function$;

revoke all on function private.can_access_application(uuid)
    from public, anon;

grant execute on function private.can_access_application(uuid)
    to authenticated;


-- ============================================================
-- 10. VALIDATION DES ATTRIBUTIONS
-- ============================================================

create or replace function private.validate_application_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if not exists (
        select 1
        from public.applications as a
        where a.id = new.application_id
          and a.status <> 'draft'
    ) then
        raise exception 'Un dossier doit être soumis avant attribution.';
    end if;

    if not exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = new.user_id
          and ur.role_code = new.assignment_type
    ) then
        raise exception
            'Le compte sélectionné ne possède pas le rôle requis.';
    end if;

    if new.assigned_by is distinct from auth.uid() then
        raise exception 'Auteur de l''attribution invalide.';
    end if;

    return new;
end;
$function$;

revoke all on function private.validate_application_assignment()
    from public, anon, authenticated;

create trigger application_assignment_validation
before insert or update of user_id, assignment_type, application_id
on public.application_assignments
for each row
execute function private.validate_application_assignment();


-- ============================================================
-- 11. VALIDATION DES DOCUMENTS TÉLÉVERSÉS
-- ============================================================

create or replace function private.validate_application_document()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_candidate_id uuid;
    v_offer_id uuid;
    v_status text;
    v_allowed_mime_types text[];
    v_max_size bigint;
begin
    select
        a.candidate_id,
        a.offer_id,
        a.status,
        rd.allowed_mime_types,
        rd.max_file_size_bytes
    into
        v_candidate_id,
        v_offer_id,
        v_status,
        v_allowed_mime_types,
        v_max_size
    from public.applications as a
    inner join public.offer_required_documents as rd
        on rd.offer_id = a.offer_id
       and rd.id = new.required_document_id
    where a.id = new.application_id;

    if not found then
        raise exception
            'Cette pièce justificative ne correspond pas à cette offre.';
    end if;

    -- Vérifier que le fichier existe réellement dans Storage.
    if not exists (
        select 1
        from storage.objects as so
        where so.bucket_id = 'candidate-applications'
        and so.name = new.storage_path
    ) then
        raise exception
            'Le fichier justificatif doit être téléversé avant son enregistrement.';
    end if;

    if v_candidate_id is distinct from auth.uid()
       or v_status <> 'draft' then
        raise exception
            'Les documents ne peuvent être ajoutés qu''à un brouillon personnel.';
    end if;

    if not (new.mime_type = any(v_allowed_mime_types)) then
        raise exception
            'Le format de ce document n''est pas autorisé.';
    end if;

    if new.file_size_bytes > coalesce(v_max_size, 10485760) then
        raise exception
            'La taille maximale autorisée pour ce document est dépassée.';
    end if;

    if new.storage_path !~ '^[^/]+/[^/]+/[^/]+$'
       or split_part(new.storage_path, '/', 1) <> v_candidate_id::text
       or split_part(new.storage_path, '/', 2) <> new.application_id::text then
        raise exception
            'Le chemin du document ne respecte pas la structure autorisée.';
    end if;

    new.storage_bucket := 'candidate-applications';
    new.uploaded_by := auth.uid();

    return new;
end;
$function$;

revoke all on function private.validate_application_document()
    from public, anon, authenticated;

create trigger application_document_validation
before insert on public.application_documents
for each row
execute function private.validate_application_document();


-- ============================================================
-- 12. VALIDATION DES RÉPONSES AUX FORMULAIRES
-- ============================================================

create or replace function private.validate_application_answer()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_candidate_id uuid;
    v_offer_id uuid;
    v_status text;
    v_field_type text;
    v_options jsonb;
begin
    select
        a.candidate_id,
        a.offer_id,
        a.status,
        f.field_type,
        f.options
    into
        v_candidate_id,
        v_offer_id,
        v_status,
        v_field_type,
        v_options
    from public.applications as a
    inner join public.offer_form_fields as f
        on f.offer_id = a.offer_id
       and f.field_key = new.field_key
       and f.is_active = true
    where a.id = new.application_id;

    if not found then
        raise exception
            'Ce champ n''existe pas ou n''est plus actif pour cette offre.';
    end if;

    if v_candidate_id is distinct from auth.uid()
       or v_status <> 'draft' then
        raise exception
            'Cette candidature n''est plus modifiable.';
    end if;

    case v_field_type
        when 'number' then
            if jsonb_typeof(new.answer) <> 'number' then
                raise exception
                    'La réponse doit être un nombre.';
            end if;

        when 'select', 'radio' then
            if jsonb_typeof(new.answer) <> 'string'
               or not (v_options @> jsonb_build_array(new.answer)) then
                raise exception
                    'La réponse sélectionnée ne fait pas partie des choix autorisés.';
            end if;

        when 'date' then
            if jsonb_typeof(new.answer) <> 'string'
               or (new.answer #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
                raise exception
                    'La date doit être au format AAAA-MM-JJ.';
            end if;

        when 'text', 'textarea' then
            if jsonb_typeof(new.answer) <> 'string' then
                raise exception
                    'La réponse doit être un texte.';
            end if;
    end case;

    return new;
end;
$function$;

revoke all on function private.validate_application_answer()
    from public, anon, authenticated;

create trigger application_answer_validation
before insert or update on public.application_answers
for each row
execute function private.validate_application_answer();

create trigger application_answers_updated_at
before update on public.application_answers
for each row
execute function private.set_updated_at();


-- ============================================================
-- 13. VERROUILLAGE ET VALIDATION DE LA SOUMISSION
-- ============================================================

create or replace function private.enforce_application_state()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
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

            if not (select private.has_permission('applications.status.update')) then
                raise exception
                    'Vous n''êtes pas autorisé à modifier le statut de cette candidature.';
            end if;

            -- Workflow des décisions administratives.
            if not (
                (old.status = 'submitted'
                    and new.status in ('under_review', 'rejected'))

                or (old.status = 'under_review'
                    and new.status in ('shortlisted', 'waitlisted', 'accepted', 'rejected'))

                or (old.status = 'shortlisted'
                    and new.status in ('waitlisted', 'accepted', 'rejected'))

                or (old.status = 'waitlisted'
                    and new.status in ('accepted', 'rejected'))
            ) then
                raise exception
                    'Cette transition de statut n''est pas autorisée.';
            end if;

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

create trigger applications_state_guard
before update on public.applications
for each row
execute function private.enforce_application_state();


-- ============================================================
-- 14. HISTORISATION AUTOMATIQUE DES STATUTS
-- ============================================================

create or replace function private.log_application_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if new.status is distinct from old.status then
        insert into public.application_status_history (
            application_id,
            old_status,
            new_status,
            changed_by,
            public_message
        )
        values (
            new.id,
            old.status,
            new.status,
            auth.uid(),
            new.status_message
        );
    end if;

    return new;
end;
$function$;

revoke all on function private.log_application_status_change()
    from public, anon, authenticated;

create trigger application_status_history_after_update
after update of status on public.applications
for each row
execute function private.log_application_status_change();


-- ============================================================
-- 15. FONCTION SÉCURISÉE DE SOUMISSION
-- ============================================================

create or replace function public.submit_application(
    p_application_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_status text;
    v_candidate_id uuid;
begin
    if (select auth.uid()) is null then
        raise exception 'Authentification obligatoire.';
    end if;

    select candidate_id, status
    into v_candidate_id, v_status
    from public.applications
    where id = p_application_id
    for update;

    if not found or v_candidate_id is distinct from auth.uid() then
        raise exception 'Candidature introuvable ou accès refusé.';
    end if;

    if v_status <> 'draft' then
        raise exception 'Cette candidature a déjà été soumise.';
    end if;

    update public.applications
    set status = 'submitted'
    where id = p_application_id;

    return p_application_id;

exception
    when exclusion_violation then
        raise exception using
            errcode = 'P0001',
            message = 'Vous avez déjà une candidature soumise sur une période de recrutement qui chevauche celle de cette offre.';
end;
$function$;

revoke all on function public.submit_application(uuid)
    from public, anon;

grant execute on function public.submit_application(uuid)
    to authenticated;


-- ============================================================
-- 16. CRÉATION DU BUCKET PRIVÉ DES CANDIDATS
-- ============================================================

insert into storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
values (
    'candidate-applications',
    'candidate-applications',
    false,
    10485760,
    array[
        'application/pdf',
        'image/jpeg',
        'image/png'
    ]::text[]
)
on conflict (id) do update
set
    public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;


-- ============================================================
-- 17. ACTIVATION DE RLS
-- ============================================================

alter table public.applications enable row level security;
alter table public.application_assignments enable row level security;
alter table public.application_documents enable row level security;
alter table public.application_answers enable row level security;
alter table public.internal_comments enable row level security;
alter table public.application_status_history enable row level security;


-- ============================================================
-- 18. PRIVILÈGES SQL
-- ============================================================

revoke all on table
    public.applications,
    public.application_assignments,
    public.application_documents,
    public.application_answers,
    public.internal_comments,
    public.application_status_history
from anon, authenticated;

-- Candidatures.
grant select on public.applications to authenticated;

grant insert (offer_id)
on public.applications to authenticated;

grant update (status, status_message)
on public.applications to authenticated;

-- Attribution.
grant select, delete
on public.application_assignments to authenticated;

grant insert (application_id, user_id, assignment_type)
on public.application_assignments to authenticated;

-- Documents.
grant select, delete
on public.application_documents to authenticated;

grant insert (
    application_id,
    required_document_id,
    storage_path,
    original_filename,
    mime_type,
    file_size_bytes
)
on public.application_documents to authenticated;

-- Réponses.
grant select, delete
on public.application_answers to authenticated;

grant insert (application_id, field_key, answer)
on public.application_answers to authenticated;

grant update (answer)
on public.application_answers to authenticated;

-- Observations.
grant select on public.internal_comments to authenticated;

grant insert (application_id, content)
on public.internal_comments to authenticated;

-- Historique.
grant select
on public.application_status_history to authenticated;


-- ============================================================
-- 19. RLS DES CANDIDATURES
-- ============================================================

create policy applications_read_owner_or_authorized
on public.applications
for select
to authenticated
using (
    (select private.can_access_application(id))
);

-- Création d'un brouillon uniquement pour un candidat vérifié
-- et une offre actuellement ouverte.
create policy applications_candidate_create_draft
on public.applications
for insert
to authenticated
with check (
    candidate_id = (select auth.uid())
    and status = 'draft'

    and exists (
        select 1
        from public.user_roles as ur
        where ur.user_id = (select auth.uid())
          and ur.role_code = 'candidate'
    )

    and exists (
        select 1
        from public.profiles as p
        where p.id = (select auth.uid())
          and p.email_verified_at is not null
          and p.phone_verified_at is not null
    )

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_id
          and offer.status = 'published'
          and offer.opens_at <= now()
          and offer.closes_at > now()
    )
);

-- Seuls les administrateurs autorisés peuvent changer un statut.
create policy applications_admin_update_status
on public.applications
for update
to authenticated
using (
    (select private.has_permission('applications.status.update'))
)
with check (
    (select private.has_permission('applications.status.update'))
);


-- ============================================================
-- 20. RLS DES ATTRIBUTIONS
-- ============================================================

create policy application_assignments_read
on public.application_assignments
for select
to authenticated
using (
    user_id = (select auth.uid())
    or (select private.has_permission('applications.assign'))
);

create policy application_assignments_admin_insert
on public.application_assignments
for insert
to authenticated
with check (
    (select private.has_permission('applications.assign'))
    and assigned_by = (select auth.uid())
);

create policy application_assignments_admin_delete
on public.application_assignments
for delete
to authenticated
using (
    (select private.has_permission('applications.assign'))
);


-- ============================================================
-- 21. RLS DES DOCUMENTS
-- ============================================================

create policy application_documents_read
on public.application_documents
for select
to authenticated
using (
    (select private.can_access_application(application_id))
);

create policy application_documents_candidate_insert
on public.application_documents
for insert
to authenticated
with check (
    uploaded_by = (select auth.uid())
    and exists (
        select 1
        from public.applications as a
        where a.id = application_id
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);

create policy application_documents_candidate_delete
on public.application_documents
for delete
to authenticated
using (
    exists (
        select 1
        from public.applications as a
        where a.id = application_id
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);


-- ============================================================
-- 22. RLS DES RÉPONSES
-- ============================================================

create policy application_answers_read
on public.application_answers
for select
to authenticated
using (
    (select private.can_access_application(application_id))
);

create policy application_answers_candidate_insert
on public.application_answers
for insert
to authenticated
with check (
    exists (
        select 1
        from public.applications as a
        where a.id = application_id
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);

create policy application_answers_candidate_update
on public.application_answers
for update
to authenticated
using (
    exists (
        select 1
        from public.applications as a
        where a.id = application_id
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
)
with check (
    exists (
        select 1
        from public.applications as a
        where a.id = application_id
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);

create policy application_answers_candidate_delete
on public.application_answers
for delete
to authenticated
using (
    exists (
        select 1
        from public.applications as a
        where a.id = application_id
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);


-- ============================================================
-- 23. RLS DES OBSERVATIONS INTERNES
-- ============================================================

-- Les candidats ne peuvent jamais consulter ces observations.
create policy internal_comments_read_authorized
on public.internal_comments
for select
to authenticated
using (
    (select private.can_review_application(application_id))
);

create policy internal_comments_authorized_insert
on public.internal_comments
for insert
to authenticated
with check (
    created_by = (select auth.uid())
    and (select private.has_permission('applications.comment'))
    and (select private.can_review_application(application_id))
);


-- ============================================================
-- 24. RLS DE L'HISTORIQUE DES STATUTS
-- ============================================================

create policy application_status_history_read_authorized
on public.application_status_history
for select
to authenticated
using (
    (select private.can_access_application(application_id))
);


-- ============================================================
-- 25. SÉCURITÉ DES FICHIERS STORAGE
-- ============================================================

-- Un candidat peut téléverser dans son propre dossier brouillon.
create policy candidate_application_storage_insert
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'candidate-applications'

    and array_length(storage.foldername(name), 1) = 2

    and (storage.foldername(name))[1] = (select auth.uid())::text

    and exists (
        select 1
        from public.applications as a
        where a.id::text = (storage.foldername(name))[2]
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);

-- Lecture réservée au candidat propriétaire et aux agents autorisés.
create policy candidate_application_storage_read
on storage.objects
for select
to authenticated
using (
    bucket_id = 'candidate-applications'

    and exists (
        select 1
        from public.application_documents as d
        where d.storage_bucket = storage.objects.bucket_id
          and d.storage_path = storage.objects.name
          and (select private.can_access_application(d.application_id))
    )
);

-- Suppression possible uniquement pendant le brouillon.
create policy candidate_application_storage_delete
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'candidate-applications'

    and array_length(storage.foldername(name), 1) = 2

    and (storage.foldername(name))[1] = (select auth.uid())::text

    and exists (
        select 1
        from public.applications as a
        where a.id::text = (storage.foldername(name))[2]
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);


-- ============================================================
-- FIN DE LA MIGRATION 003
-- ============================================================

commit;
