
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 008 : Intégrité et cycle de vie des offres
-- ============================================================

begin;


-- ============================================================
-- 1. CONFIGURATION DU BUCKET DES OFFRES
-- ============================================================

-- Les documents de recrutement sont exclusivement des PDF.
-- Limite : 20 Mio par fichier.

update storage.buckets
set
    public = false,
    file_size_limit = 20971520,
    allowed_mime_types = array['application/pdf']::text[]
where id = 'offer-documents';


-- ============================================================
-- 2. RENFORCEMENT DES CONTRAINTES DES DOCUMENTS
-- ============================================================

alter table public.offer_documents
add constraint offer_documents_file_size_limit_check
check (
    file_size_bytes between 1 and 20971520
);

-- Structure imposée :
-- offers/<UUID_OFFRE>/<UUID_FICHIER>.pdf

alter table public.offer_documents
add constraint offer_documents_storage_path_format_check
check (
    storage_path ~
    '^offers/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]pdf$'
);

-- Les pièces exigées doivent utiliser un format accepté
-- par le bucket candidate-applications.

alter table public.offer_required_documents
add constraint offer_required_documents_allowed_mime_check
check (
    allowed_mime_types <@
    array[
        'application/pdf',
        'image/jpeg',
        'image/png'
    ]::text[]
);

-- Le bucket des pièces candidates est limité à 10 Mio.

alter table public.offer_required_documents
add constraint offer_required_documents_size_limit_check
check (
    max_file_size_bytes is null
    or max_file_size_bytes between 1 and 10485760
);


-- ============================================================
-- 3. PROTECTION DES INFORMATIONS DES OFFRES PUBLIÉES
-- ============================================================

create or replace function private.guard_offer_immutability()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin

    -- Les identifiants et les dates techniques sont gérés
    -- exclusivement par la base de données.

    if new.id is distinct from old.id
       or new.created_by is distinct from old.created_by
       or new.created_at is distinct from old.created_at
       or new.published_at is distinct from old.published_at
       or new.closed_at is distinct from old.closed_at then

        raise exception
            'Les identifiants et dates système d''une offre ne peuvent pas être modifiés directement.';

    end if;

    -- Après publication, les informations de recrutement
    -- ne peuvent plus être modifiées.

    if old.status <> 'draft'
       and (
           new.reference is distinct from old.reference
           or new.title is distinct from old.title
           or new.summary is distinct from old.summary
           or new.description is distinct from old.description
           or new.application_instructions is distinct from old.application_instructions
           or new.eligibility_criteria is distinct from old.eligibility_criteria
           or new.location is distinct from old.location
           or new.opens_at is distinct from old.opens_at
           or new.closes_at is distinct from old.closes_at
       ) then

        raise exception
            'Les informations d''une offre publiée ne peuvent plus être modifiées.';

    end if;

    return new;
end;
$function$;

revoke all on function private.guard_offer_immutability()
from public, anon, authenticated;

create trigger recruitment_offers_immutable_guard
before update on public.recruitment_offers
for each row
execute function private.guard_offer_immutability();


-- ============================================================
-- 4. VERROUILLAGE DES ÉLÉMENTS ASSOCIÉS AUX OFFRES
-- ============================================================

create or replace function private.guard_offer_child_draft()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_offer_id uuid;
    v_offer_status text;
begin

    if tg_op = 'DELETE' then
        v_offer_id := old.offer_id;
    else
        v_offer_id := new.offer_id;
    end if;

    -- Les identifiants et relations ne sont pas modifiables.
    if tg_op = 'UPDATE' then

        if new.id is distinct from old.id
           or new.offer_id is distinct from old.offer_id
           or new.created_at is distinct from old.created_at then

            raise exception
                'Les identifiants et relations des éléments d''une offre sont immuables.';

        end if;

    end if;

    -- Verrouiller le parent pour empêcher une modification
    -- concurrente pendant la publication.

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
            'Les éléments d''une offre ne peuvent être modifiés que pendant le brouillon.';
    end if;

    if tg_op = 'DELETE' then
        return old;
    end if;

    return new;
end;
$function$;

revoke all on function private.guard_offer_child_draft()
from public, anon, authenticated;


-- Documents PDF des offres.

create trigger offer_documents_draft_guard
before insert or update or delete
on public.offer_documents
for each row
execute function private.guard_offer_child_draft();


-- Pièces justificatives exigées.

create trigger offer_required_documents_draft_guard
before insert or update or delete
on public.offer_required_documents
for each row
execute function private.guard_offer_child_draft();


-- Champs personnalisés des formulaires.

create trigger offer_form_fields_draft_guard
before insert or update or delete
on public.offer_form_fields
for each row
execute function private.guard_offer_child_draft();


-- Identifiants et dates des critères.
-- Le trigger de verrouillage existant de la migration 004
-- reste également actif.

create trigger evaluation_criteria_identity_guard
before insert or update or delete
on public.evaluation_criteria
for each row
execute function private.guard_offer_child_draft();


-- ============================================================
-- 5. VÉRIFICATION DES FICHIERS PDF DANS STORAGE
-- ============================================================

create or replace function private.validate_offer_document()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_size_text text;
    v_mime_type text;
    v_actual_size bigint;
begin

    if (select auth.uid()) is null then
        raise exception 'Authentification obligatoire.';
    end if;

    if tg_op = 'INSERT' then

        if new.uploaded_by is distinct from (select auth.uid()) then
            raise exception
                'L''auteur du téléversement est invalide.';
        end if;

    else

        -- Les caractéristiques du fichier original
        -- ne peuvent pas être remplacées par une simple modification SQL.

        if new.id is distinct from old.id
           or new.offer_id is distinct from old.offer_id
           or new.storage_bucket is distinct from old.storage_bucket
           or new.storage_path is distinct from old.storage_path
           or new.original_filename is distinct from old.original_filename
           or new.mime_type is distinct from old.mime_type
           or new.file_size_bytes is distinct from old.file_size_bytes
           or new.uploaded_by is distinct from old.uploaded_by
           or new.created_at is distinct from old.created_at then

            raise exception
                'Les métadonnées techniques du fichier sont immuables. Téléversez un nouveau fichier pour le remplacer.';

        end if;

    end if;

    if new.storage_bucket <> 'offer-documents' then
        raise exception 'Bucket de document invalide.';
    end if;

    if new.mime_type <> 'application/pdf' then
        raise exception 'Seuls les documents PDF sont autorisés.';
    end if;

    -- Vérifier la structure exacte du chemin.

    if pg_catalog.array_length(
        storage.foldername(new.storage_path), 1
    ) <> 2

    or (storage.foldername(new.storage_path))[1] <> 'offers'

    or (storage.foldername(new.storage_path))[2]
       <> new.offer_id::text

    then
        raise exception
            'Le chemin du document ne correspond pas à la structure attendue.';
    end if;

    -- Vérifier que l'objet existe réellement dans Storage.

    select
        so.metadata ->> 'size',
        so.metadata ->> 'mimetype'
    into
        v_size_text,
        v_mime_type
    from storage.objects as so
    where so.bucket_id = 'offer-documents'
      and so.name = new.storage_path;

    if not found then
        raise exception
            'Le fichier PDF doit être téléversé dans Storage avant son enregistrement.';
    end if;

    -- La taille réelle est lue depuis les métadonnées Storage.

    if v_size_text is null
       or v_size_text !~ '^[0-9]+$' then

        raise exception
            'La taille réelle du fichier est indisponible dans Storage.';
    end if;

    v_actual_size := v_size_text::bigint;

    if v_actual_size < 1
       or v_actual_size > 20971520 then

        raise exception
            'Le document doit avoir une taille comprise entre 1 octet et 20 Mio.';
    end if;

    -- Vérifier également le type MIME enregistré par Storage
    -- lorsqu'il est présent dans les métadonnées.

    if v_mime_type is not null
       and pg_catalog.lower(v_mime_type) <> 'application/pdf' then

        raise exception
            'Le type MIME du fichier dans Storage est invalide.';
    end if;

    -- Ne pas faire confiance à la taille fournie par le client.
    new.file_size_bytes := v_actual_size;

    return new;
end;
$function$;

revoke all on function private.validate_offer_document()
from public, anon, authenticated;

create trigger offer_documents_storage_validation
before insert or update
on public.offer_documents
for each row
execute function private.validate_offer_document();


-- ============================================================
-- 6. RENFORCEMENT DES CONDITIONS DE PUBLICATION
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

    -- Si le statut ne change pas, les dates système ne peuvent
    -- pas être modifiées directement.
    if new.status is not distinct from old.status then

        if new.published_at is distinct from old.published_at
           or new.closed_at is distinct from old.closed_at then

            raise exception
                'Les dates de publication et de clôture sont gérées automatiquement.';

        end if;

        return new;

    end if;


    -- --------------------------------------------------------
    -- Brouillon vers publiée
    -- --------------------------------------------------------

    if old.status = 'draft'
       and new.status = 'published' then

        if new.opens_at is null
           or new.closes_at is null
           or new.closes_at <= pg_catalog.now() then

            raise exception
                'Les dates de candidature doivent être renseignées et la clôture doit être future.';

        end if;

        -- Une grille d'évaluation doit exister.

        if not exists (
            select 1
            from public.evaluation_criteria as ec
            where ec.offer_id = new.id
        ) then

            raise exception
                'Ajoutez au moins un critère d''évaluation avant de publier cette offre.';

        end if;

        -- Un avis officiel PDF public doit être présent
        -- et son fichier doit réellement exister dans Storage.

        if not exists (
            select 1
            from public.offer_documents as od

            inner join storage.objects as so
                on so.bucket_id = od.storage_bucket
               and so.name = od.storage_path

            where od.offer_id = new.id
              and od.document_type = 'notice'
              and od.is_public = true
        ) then

            raise exception
                'Ajoutez un avis de recrutement PDF public avant de publier cette offre.';

        end if;

        new.published_at := pg_catalog.clock_timestamp();
        new.closed_at := null;


    -- --------------------------------------------------------
    -- Brouillon vers archivée
    -- --------------------------------------------------------

    elsif old.status = 'draft'
       and new.status = 'archived' then

        null;


    -- --------------------------------------------------------
    -- Publiée vers clôturée
    -- --------------------------------------------------------

    elsif old.status = 'published'
       and new.status = 'closed' then

        new.closed_at := pg_catalog.clock_timestamp();


    -- --------------------------------------------------------
    -- Publiée vers archivée
    -- --------------------------------------------------------

    elsif old.status = 'published'
       and new.status = 'archived' then

        new.closed_at := coalesce(
            old.closed_at,
            pg_catalog.clock_timestamp()
        );


    -- --------------------------------------------------------
    -- Clôturée vers archivée
    -- --------------------------------------------------------

    elsif old.status = 'closed'
       and new.status = 'archived' then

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


-- ============================================================
-- 7. AUTORISER LA SUPPRESSION DES ÉLÉMENTS DE BROUILLON
-- ============================================================

grant delete on
    public.offer_documents,
    public.offer_required_documents,
    public.offer_form_fields
to authenticated;


drop policy if exists offer_documents_admin_delete
on public.offer_documents;

create policy offer_documents_admin_delete
on public.offer_documents
for delete
to authenticated
using (
    (select private.has_permission('offers.manage'))

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_documents.offer_id
          and offer.status = 'draft'
    )
);


drop policy if exists offer_required_documents_admin_delete
on public.offer_required_documents;

create policy offer_required_documents_admin_delete
on public.offer_required_documents
for delete
to authenticated
using (
    (select private.has_permission('offers.manage'))

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_required_documents.offer_id
          and offer.status = 'draft'
    )
);


drop policy if exists offer_form_fields_admin_delete
on public.offer_form_fields;

create policy offer_form_fields_admin_delete
on public.offer_form_fields
for delete
to authenticated
using (
    (select private.has_permission('offers.manage'))

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id = offer_form_fields.offer_id
          and offer.status = 'draft'
    )
);


-- ============================================================
-- 8. RENFORCER LE TÉLÉVERSEMENT DES DOCUMENTS
-- ============================================================

drop policy if exists offer_storage_admin_insert
on storage.objects;

create policy offer_storage_admin_insert
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'offer-documents'

    and (select private.has_permission('offers.manage'))

    and pg_catalog.array_length(
        storage.foldername(name), 1
    ) = 2

    and (storage.foldername(name))[1] = 'offers'

    and pg_catalog.split_part(name, '/', 3) ~
        '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]pdf$'

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id::text = (storage.foldername(name))[2]
          and offer.status = 'draft'
    )
);


-- Les mises à jour Storage sont limitées aux offres en brouillon.

drop policy if exists offer_storage_admin_update
on storage.objects;

create policy offer_storage_admin_update
on storage.objects
for update
to authenticated
using (
    bucket_id = 'offer-documents'

    and (select private.has_permission('offers.manage'))

    and pg_catalog.array_length(
        storage.foldername(name), 1
    ) = 2

    and (storage.foldername(name))[1] = 'offers'

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id::text = (storage.foldername(name))[2]
          and offer.status = 'draft'
    )
)
with check (
    bucket_id = 'offer-documents'

    and (select private.has_permission('offers.manage'))

    and pg_catalog.array_length(
        storage.foldername(name), 1
    ) = 2

    and (storage.foldername(name))[1] = 'offers'

    and pg_catalog.split_part(name, '/', 3) ~
        '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]pdf$'

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id::text = (storage.foldername(name))[2]
          and offer.status = 'draft'
    )
);


-- La suppression Storage est également limitée aux brouillons.

drop policy if exists offer_storage_admin_delete
on storage.objects;

create policy offer_storage_admin_delete
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'offer-documents'

    and (select private.has_permission('offers.manage'))

    and pg_catalog.array_length(
        storage.foldername(name), 1
    ) = 2

    and (storage.foldername(name))[1] = 'offers'

    and exists (
        select 1
        from public.recruitment_offers as offer
        where offer.id::text = (storage.foldername(name))[2]
          and offer.status = 'draft'
    )
);


-- ============================================================
-- 9. AUDIT DES ÉLÉMENTS ASSOCIÉS AUX OFFRES
-- ============================================================

create or replace function private.audit_offer_child_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_row jsonb;
    v_entity_id uuid;
    v_metadata jsonb;
begin

    if tg_op = 'DELETE' then
        v_row := pg_catalog.to_jsonb(old);
    else
        v_row := pg_catalog.to_jsonb(new);
    end if;

    v_entity_id := (v_row ->> 'id')::uuid;

    v_metadata := pg_catalog.jsonb_strip_nulls(
        pg_catalog.jsonb_build_object(
            'offer_id', v_row ->> 'offer_id',
            'title', v_row ->> 'title',
            'document_type', v_row ->> 'document_type',
            'code', v_row ->> 'code',
            'field_key', v_row ->> 'field_key',
            'criterion_key', v_row ->> 'criterion_key'
        )
    );

    perform private.write_audit_log(
        'offer.' ||
        pg_catalog.lower(tg_table_name) ||
        '.' ||
        pg_catalog.lower(tg_op),

        tg_table_name,
        v_entity_id,
        v_metadata
    );

    if tg_op = 'DELETE' then
        return old;
    end if;

    return new;
end;
$function$;

revoke all on function private.audit_offer_child_change()
from public, anon, authenticated;


-- Documents PDF.

create trigger offer_documents_audit
after insert or update or delete
on public.offer_documents
for each row
execute function private.audit_offer_child_change();


-- Pièces justificatives demandées.

create trigger offer_required_documents_audit
after insert or update or delete
on public.offer_required_documents
for each row
execute function private.audit_offer_child_change();


-- Champs personnalisés.

create trigger offer_form_fields_audit
after insert or update or delete
on public.offer_form_fields
for each row
execute function private.audit_offer_child_change();


-- Critères d'évaluation.

create trigger evaluation_criteria_audit
after insert or update or delete
on public.evaluation_criteria
for each row
execute function private.audit_offer_child_change();


-- ============================================================
-- FIN DE LA MIGRATION 008
-- ============================================================

commit;
