
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 002 : Gestion des offres de recrutement
-- ============================================================

begin;

-- ============================================================
-- 1. TABLE PRINCIPALE DES OFFRES
-- ============================================================

create table public.recruitment_offers (
    id uuid primary key default gen_random_uuid(),

    reference text not null,
    title text not null,
    summary text,
    description text not null,
    application_instructions text,

    -- Critères d'éligibilité structurés sous forme de tableau JSON.
    eligibility_criteria jsonb not null default '[]'::jsonb,

    -- Informations générales.
    location text,

    -- Période de candidature.
    opens_at timestamptz,
    closes_at timestamptz,

    -- Brouillon, publiée, clôturée ou archivée.
    status text not null default 'draft',

    published_at timestamptz,
    closed_at timestamptz,

    created_by uuid references auth.users(id) on delete set null
        default auth.uid(),

    updated_by uuid references auth.users(id) on delete set null
        default auth.uid(),

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint recruitment_offers_reference_length
        check (
            char_length(btrim(reference)) between 3 and 50
        ),

    constraint recruitment_offers_reference_format
        check (
            reference ~ '^[A-Za-z0-9][A-Za-z0-9._/-]*$'
        ),

    constraint recruitment_offers_title_length
        check (
            char_length(btrim(title)) between 3 and 200
        ),

    constraint recruitment_offers_description_not_empty
        check (
            char_length(btrim(description)) > 0
        ),

    constraint recruitment_offers_status_check
        check (
            status in ('draft', 'published', 'closed', 'archived')
        ),

    constraint recruitment_offers_dates_check
        check (
            opens_at is null
            or closes_at is null
            or closes_at > opens_at
        ),

    constraint recruitment_offers_published_check
        check (
            status <> 'published'
            or (
                opens_at is not null
                and closes_at is not null
                and published_at is not null
            )
        ),

    constraint recruitment_offers_closed_check
        check (
            status <> 'closed'
            or closed_at is not null
        ),

    constraint recruitment_offers_eligibility_json_check
        check (
            jsonb_typeof(eligibility_criteria) = 'array'
        )
);

-- Référence unique sans distinction de majuscules/minuscules.
create unique index recruitment_offers_reference_uidx
    on public.recruitment_offers (upper(reference));

-- Index pour les recherches et les listes d'offres.
create index recruitment_offers_status_idx
    on public.recruitment_offers(status);

create index recruitment_offers_closing_date_idx
    on public.recruitment_offers(closes_at);

create index recruitment_offers_created_at_idx
    on public.recruitment_offers(created_at desc);


-- ============================================================
-- 2. DOCUMENTS ASSOCIÉS AUX OFFRES
-- ============================================================

create table public.offer_documents (
    id uuid primary key default gen_random_uuid(),

    offer_id uuid not null
        references public.recruitment_offers(id) on delete cascade,

    title text not null,

    -- Avis de recrutement ou annexe.
    document_type text not null default 'notice',

    storage_bucket text not null default 'offer-documents',
    storage_path text not null,

    original_filename text not null,
    mime_type text not null default 'application/pdf',
    file_size_bytes bigint not null,

    -- Un document public ne devient accessible
    -- que lorsque son offre est publiée ou clôturée.
    is_public boolean not null default true,

    display_order integer not null default 0,

    uploaded_by uuid
        references auth.users(id) on delete set null
        default auth.uid(),

    created_at timestamptz not null default now(),

    constraint offer_documents_type_check
        check (
            document_type in ('notice', 'annex')
        ),

    constraint offer_documents_bucket_check
        check (
            storage_bucket = 'offer-documents'
        ),

    constraint offer_documents_mime_type_check
        check (
            mime_type = 'application/pdf'
        ),

    constraint offer_documents_size_check
        check (
            file_size_bytes > 0
        ),

    constraint offer_documents_order_check
        check (
            display_order >= 0
        ),

    constraint offer_documents_storage_path_check
        check (
            char_length(btrim(storage_path)) > 0
        ),

    constraint offer_documents_filename_check
        check (
            char_length(btrim(original_filename)) > 0
        ),

    constraint offer_documents_title_check
        check (
            char_length(btrim(title)) > 0
        ),

    unique (storage_path)
);

create index offer_documents_offer_id_idx
    on public.offer_documents(offer_id);


-- ============================================================
-- 3. PIÈCES JUSTIFICATIVES EXIGÉES PAR OFFRE
-- ============================================================

create table public.offer_required_documents (
    id uuid primary key default gen_random_uuid(),

    offer_id uuid not null
        references public.recruitment_offers(id) on delete cascade,

    code text not null,
    name text not null,
    description text,

    is_required boolean not null default true,

    -- Formats autorisés pour cette pièce.
    allowed_mime_types text[] not null default array[
        'application/pdf',
        'image/jpeg',
        'image/png'
    ]::text[],

    -- Taille maximale facultative, exprimée en octets.
    max_file_size_bytes bigint,

    display_order integer not null default 0,

    created_at timestamptz not null default now(),

    constraint offer_required_documents_code_check
        check (
            code ~ '^[a-z][a-z0-9_]*$'
        ),

    constraint offer_required_documents_name_check
        check (
            char_length(btrim(name)) between 2 and 150
        ),

    constraint offer_required_documents_mime_check
        check (
            cardinality(allowed_mime_types) > 0
        ),

    constraint offer_required_documents_size_check
        check (
            max_file_size_bytes is null
            or max_file_size_bytes > 0
        ),

    constraint offer_required_documents_order_check
        check (
            display_order >= 0
        ),

    unique (offer_id, code)
);

create index offer_required_documents_offer_id_idx
    on public.offer_required_documents(offer_id);


-- ============================================================
-- 4. CHAMPS PERSONNALISÉS DES FORMULAIRES
-- ============================================================

create table public.offer_form_fields (
    id uuid primary key default gen_random_uuid(),

    offer_id uuid not null
        references public.recruitment_offers(id) on delete cascade,

    field_key text not null,
    label text not null,
    help_text text,

    -- Types de champs disponibles.
    field_type text not null,

    is_required boolean not null default false,
    is_active boolean not null default true,

    -- Options pour les listes de sélection.
    options jsonb not null default '[]'::jsonb,

    -- Règles complémentaires de validation.
    validation_rules jsonb not null default '{}'::jsonb,

    display_order integer not null default 0,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint offer_form_fields_key_check
        check (
            field_key ~ '^[a-z][a-z0-9_]*$'
        ),

    constraint offer_form_fields_label_check
        check (
            char_length(btrim(label)) between 1 and 150
        ),

    constraint offer_form_fields_type_check
        check (
            field_type in (
                'text',
                'textarea',
                'number',
                'date',
                'select',
                'radio'
            )
        ),

    constraint offer_form_fields_options_check
        check (
            jsonb_typeof(options) = 'array'
        ),

    constraint offer_form_fields_select_options_check
        check (
            field_type not in ('select', 'radio')
            or jsonb_array_length(options) > 0
        ),

    constraint offer_form_fields_validation_check
        check (
            jsonb_typeof(validation_rules) = 'object'
        ),

    constraint offer_form_fields_order_check
        check (
            display_order >= 0
        ),

    unique (offer_id, field_key)
);

create index offer_form_fields_offer_id_idx
    on public.offer_form_fields(offer_id);

create index offer_form_fields_active_idx
    on public.offer_form_fields(offer_id, is_active);


-- ============================================================
-- 5. MISE À JOUR AUTOMATIQUE DES OFFRES
-- ============================================================

create or replace function private.set_offer_updated_fields()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    new.updated_at := pg_catalog.now();
    new.updated_by := (select auth.uid());

    return new;
end;
$function$;

revoke all on function private.set_offer_updated_fields()
    from public, anon, authenticated;

create trigger recruitment_offers_set_updated_fields
before update on public.recruitment_offers
for each row
execute function private.set_offer_updated_fields();

create trigger offer_form_fields_set_updated_at
before update on public.offer_form_fields
for each row
execute function private.set_updated_at();


-- ============================================================
-- 6. BUCKET PRIVÉ POUR LES DOCUMENTS DES OFFRES
-- ============================================================

insert into storage.buckets (
    id,
    name,
    public,
    allowed_mime_types
)
values (
    'offer-documents',
    'offer-documents',
    false,
    array['application/pdf']::text[]
)
on conflict (id) do update
set
    public = false,
    allowed_mime_types = excluded.allowed_mime_types;


-- ============================================================
-- 7. ACTIVATION DE RLS
-- ============================================================

alter table public.recruitment_offers
    enable row level security;

alter table public.offer_documents
    enable row level security;

alter table public.offer_required_documents
    enable row level security;

alter table public.offer_form_fields
    enable row level security;


-- ============================================================
-- 8. PRIVILÈGES SQL
-- ============================================================

revoke all on table
    public.recruitment_offers,
    public.offer_documents,
    public.offer_required_documents,
    public.offer_form_fields
from anon, authenticated;

-- Consultation publique et consultation par les candidats.
grant select on table
    public.recruitment_offers,
    public.offer_documents,
    public.offer_required_documents,
    public.offer_form_fields
to anon, authenticated;

-- Gestion réservée aux utilisateurs autorisés.
grant insert, update on table
    public.recruitment_offers,
    public.offer_documents,
    public.offer_required_documents,
    public.offer_form_fields
to authenticated;


-- ============================================================
-- 9. RLS DES OFFRES DE RECRUTEMENT
-- ============================================================

-- Le public voit uniquement les offres publiées ou clôturées.
create policy recruitment_offers_public_read
on public.recruitment_offers
for select
to anon, authenticated
using (
    status in ('published', 'closed')
);

-- Les administrateurs autorisés voient toutes les offres.
create policy recruitment_offers_admin_read
on public.recruitment_offers
for select
to authenticated
using (
    (select private.has_permission('offers.manage'))
);

create policy recruitment_offers_admin_insert
on public.recruitment_offers
for insert
to authenticated
with check (
    (select private.has_permission('offers.manage'))
    and created_by = (select auth.uid())
);

create policy recruitment_offers_admin_update
on public.recruitment_offers
for update
to authenticated
using (
    (select private.has_permission('offers.manage'))
)
with check (
    (select private.has_permission('offers.manage'))
);


-- ============================================================
-- 10. RLS DES DOCUMENTS DES OFFRES
-- ============================================================

-- Consultation des documents publics des offres visibles.
create policy offer_documents_public_read
on public.offer_documents
for select
to anon, authenticated
using (
    is_public = true
    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_documents.offer_id
          and offer.status in ('published', 'closed')
    )
);

-- Consultation de tous les documents par les administrateurs.
create policy offer_documents_admin_read
on public.offer_documents
for select
to authenticated
using (
    (select private.has_permission('offers.manage'))
);

create policy offer_documents_admin_insert
on public.offer_documents
for insert
to authenticated
with check (
    (select private.has_permission('offers.manage'))
    and uploaded_by = (select auth.uid())
);

create policy offer_documents_admin_update
on public.offer_documents
for update
to authenticated
using (
    (select private.has_permission('offers.manage'))
)
with check (
    (select private.has_permission('offers.manage'))
);


-- ============================================================
-- 11. RLS DES PIÈCES JUSTIFICATIVES EXIGÉES
-- ============================================================

-- Les candidats peuvent consulter les pièces demandées
-- uniquement pour les offres publiées ou clôturées.
create policy offer_required_documents_public_read
on public.offer_required_documents
for select
to anon, authenticated
using (
    exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_required_documents.offer_id
          and offer.status in ('published', 'closed')
    )
);

create policy offer_required_documents_admin_read
on public.offer_required_documents
for select
to authenticated
using (
    (select private.has_permission('offers.manage'))
);

create policy offer_required_documents_admin_insert
on public.offer_required_documents
for insert
to authenticated
with check (
    (select private.has_permission('offers.manage'))
);

create policy offer_required_documents_admin_update
on public.offer_required_documents
for update
to authenticated
using (
    (select private.has_permission('offers.manage'))
)
with check (
    (select private.has_permission('offers.manage'))
);


-- ============================================================
-- 12. RLS DES CHAMPS PERSONNALISÉS
-- ============================================================

-- Seuls les champs actifs des offres visibles sont exposés.
create policy offer_form_fields_public_read
on public.offer_form_fields
for select
to anon, authenticated
using (
    is_active = true
    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_form_fields.offer_id
          and offer.status in ('published', 'closed')
    )
);

create policy offer_form_fields_admin_read
on public.offer_form_fields
for select
to authenticated
using (
    (select private.has_permission('offers.manage'))
);

create policy offer_form_fields_admin_insert
on public.offer_form_fields
for insert
to authenticated
with check (
    (select private.has_permission('offers.manage'))
);

create policy offer_form_fields_admin_update
on public.offer_form_fields
for update
to authenticated
using (
    (select private.has_permission('offers.manage'))
)
with check (
    (select private.has_permission('offers.manage'))
);


-- ============================================================
-- 13. SÉCURITÉ DU STOCKAGE DES DOCUMENTS
-- ============================================================

-- Lecture des documents uniquement lorsqu'ils sont publics
-- et associés à une offre publiée ou clôturée.
create policy offer_storage_public_read
on storage.objects
for select
to anon, authenticated
using (
    bucket_id = 'offer-documents'
    and exists (
        select 1
        from public.offer_documents as document
        inner join public.recruitment_offers as offer
            on offer.id = document.offer_id
        where document.storage_bucket = storage.objects.bucket_id
          and document.storage_path = storage.objects.name
          and document.is_public = true
          and offer.status in ('published', 'closed')
    )
);

-- Les administrateurs autorisés peuvent consulter tous
-- les fichiers du bucket.
create policy offer_storage_admin_read
on storage.objects
for select
to authenticated
using (
    bucket_id = 'offer-documents'
    and (select private.has_permission('offers.manage'))
);

create policy offer_storage_admin_insert
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'offer-documents'
    and (select private.has_permission('offers.manage'))
);

create policy offer_storage_admin_update
on storage.objects
for update
to authenticated
using (
    bucket_id = 'offer-documents'
    and (select private.has_permission('offers.manage'))
)
with check (
    bucket_id = 'offer-documents'
    and (select private.has_permission('offers.manage'))
);

create policy offer_storage_admin_delete
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'offer-documents'
    and (select private.has_permission('offers.manage'))
);


-- ============================================================
-- FIN DE LA MIGRATION
-- ============================================================

commit;
