
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 009 : Intégrité des candidatures et formulaires
-- ============================================================

begin;


-- ============================================================
-- 1. RENFORCER LA STRUCTURE DES CHEMINS DE FICHIERS
-- ============================================================

-- Structure :
-- UUID_CANDIDAT/UUID_CANDIDATURE/UUID_FICHIER.extension

alter table public.application_documents
add constraint application_documents_storage_path_format_check
check (
    storage_path ~*
    '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpe?g|png)$'
);


-- ============================================================
-- 2. VALIDER LES RÈGLES DES CHAMPS PERSONNALISÉS
-- ============================================================

-- Règles prises en charge :
-- min_length : longueur minimale pour text/textarea
-- max_length : longueur maximale pour text/textarea
-- min        : valeur numérique minimale pour number
-- max        : valeur numérique maximale pour number
-- pattern    : expression régulière pour text/textarea
-- min_date   : date minimale pour date
-- max_date   : date maximale pour date

create or replace function private.validate_offer_form_validation_rules()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
    v_key text;
    v_value jsonb;

    v_integer integer;
    v_number numeric;

    v_min_date date;
    v_max_date date;

    v_max_allowed integer;
begin

    if jsonb_typeof(new.validation_rules) <> 'object' then
        raise exception
            'Les règles de validation doivent être un objet JSON.';
    end if;

    if new.field_type = 'text' then
        v_max_allowed := 5000;
    elsif new.field_type = 'textarea' then
        v_max_allowed := 20000;
    else
        v_max_allowed := 0;
    end if;

    for v_key, v_value in
        select key, value
        from jsonb_each(new.validation_rules)
    loop

        case v_key

            -- Longueur minimale.
            when 'min_length' then

                if new.field_type not in ('text', 'textarea') then
                    raise exception
                        'min_length est uniquement disponible pour text et textarea.';
                end if;

                if jsonb_typeof(v_value) <> 'number'
                   or (v_value #>> '{}') !~ '^[0-9]+$' then
                    raise exception
                        'min_length doit être un entier positif ou nul.';
                end if;

                v_integer := (v_value #>> '{}')::integer;

                if v_integer > v_max_allowed then
                    raise exception
                        'min_length dépasse la limite autorisée pour ce champ.';
                end if;


            -- Longueur maximale.
            when 'max_length' then

                if new.field_type not in ('text', 'textarea') then
                    raise exception
                        'max_length est uniquement disponible pour text et textarea.';
                end if;

                if jsonb_typeof(v_value) <> 'number'
                   or (v_value #>> '{}') !~ '^[1-9][0-9]*$' then
                    raise exception
                        'max_length doit être un entier strictement positif.';
                end if;

                v_integer := (v_value #>> '{}')::integer;

                if v_integer > v_max_allowed then
                    raise exception
                        'max_length dépasse la limite autorisée pour ce champ.';
                end if;


            -- Minimum numérique.
            when 'min' then

                if new.field_type <> 'number' then
                    raise exception
                        'min est uniquement disponible pour les champs number.';
                end if;

                if jsonb_typeof(v_value) <> 'number' then
                    raise exception
                        'min doit être une valeur numérique.';
                end if;

                v_number := (v_value #>> '{}')::numeric;


            -- Maximum numérique.
            when 'max' then

                if new.field_type <> 'number' then
                    raise exception
                        'max est uniquement disponible pour les champs number.';
                end if;

                if jsonb_typeof(v_value) <> 'number' then
                    raise exception
                        'max doit être une valeur numérique.';
                end if;

                v_number := (v_value #>> '{}')::numeric;


            -- Expression régulière.
            when 'pattern' then

                if new.field_type not in ('text', 'textarea') then
                    raise exception
                        'pattern est uniquement disponible pour text et textarea.';
                end if;

                if jsonb_typeof(v_value) <> 'string'
                   or char_length(v_value #>> '{}') not between 1 and 500 then
                    raise exception
                        'pattern doit être une expression régulière non vide de 500 caractères maximum.';
                end if;

                begin
                    perform ''::text ~ (v_value #>> '{}');
                exception
                    when invalid_regular_expression then
                        raise exception
                            'L''expression régulière du champ est invalide.';
                end;


            -- Date minimale.
            when 'min_date' then

                if new.field_type <> 'date' then
                    raise exception
                        'min_date est uniquement disponible pour les champs date.';
                end if;

                if jsonb_typeof(v_value) <> 'string'
                   or (v_value #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
                    raise exception
                        'min_date doit respecter le format AAAA-MM-JJ.';
                end if;

                begin
                    v_min_date := (v_value #>> '{}')::date;
                exception
                    when invalid_datetime_format
                      or datetime_field_overflow then
                        raise exception
                            'min_date ne représente pas une date valide.';
                end;

                if pg_catalog.to_char(v_min_date, 'YYYY-MM-DD')
                   <> (v_value #>> '{}') then
                    raise exception
                        'min_date ne représente pas une date valide.';
                end if;


            -- Date maximale.
            when 'max_date' then

                if new.field_type <> 'date' then
                    raise exception
                        'max_date est uniquement disponible pour les champs date.';
                end if;

                if jsonb_typeof(v_value) <> 'string'
                   or (v_value #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
                    raise exception
                        'max_date doit respecter le format AAAA-MM-JJ.';
                end if;

                begin
                    v_max_date := (v_value #>> '{}')::date;
                exception
                    when invalid_datetime_format
                      or datetime_field_overflow then
                        raise exception
                            'max_date ne représente pas une date valide.';
                end;

                if pg_catalog.to_char(v_max_date, 'YYYY-MM-DD')
                   <> (v_value #>> '{}') then
                    raise exception
                        'max_date ne représente pas une date valide.';
                end if;


            else

                raise exception
                    'Règle de validation inconnue : %.', v_key;

        end case;

    end loop;


    -- Vérifier la cohérence des longueurs.
    if new.validation_rules ? 'min_length'
       and new.validation_rules ? 'max_length'
       and (new.validation_rules ->> 'min_length')::integer
           > (new.validation_rules ->> 'max_length')::integer then

        raise exception
            'min_length ne peut pas être supérieur à max_length.';

    end if;


    -- Vérifier la cohérence des valeurs numériques.
    if new.validation_rules ? 'min'
       and new.validation_rules ? 'max'
       and (new.validation_rules ->> 'min')::numeric
           > (new.validation_rules ->> 'max')::numeric then

        raise exception
            'min ne peut pas être supérieur à max.';

    end if;


    -- Vérifier la cohérence des dates.
    if new.validation_rules ? 'min_date'
       and new.validation_rules ? 'max_date'
       and (new.validation_rules ->> 'min_date')::date
           > (new.validation_rules ->> 'max_date')::date then

        raise exception
            'min_date ne peut pas être postérieure à max_date.';

    end if;

    return new;

end;
$function$;

revoke all on function private.validate_offer_form_validation_rules()
from public, anon, authenticated;


create trigger offer_form_fields_validation_rules_guard
before insert or update
on public.offer_form_fields
for each row
execute function private.validate_offer_form_validation_rules();


-- ============================================================
-- 3. RENFORCER LA VALIDATION DES RÉPONSES
-- ============================================================

create or replace function private.validate_application_answer()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_candidate_id uuid;
    v_status text;

    v_field_type text;
    v_options jsonb;
    v_rules jsonb;

    v_answer_text text;
    v_answer_number numeric;
    v_answer_date date;

    v_max_length integer;
begin

    -- Empêcher le déplacement d'une réponse vers un autre dossier
    -- ou vers un autre champ lors d'une modification.
    if tg_op = 'UPDATE' then

        if new.id is distinct from old.id
           or new.application_id is distinct from old.application_id
           or new.field_key is distinct from old.field_key
           or new.created_at is distinct from old.created_at then

            raise exception
                'L''identité d''une réponse ne peut pas être modifiée.';

        end if;

    end if;


    select
        a.candidate_id,
        a.status,
        f.field_type,
        f.options,
        f.validation_rules

    into
        v_candidate_id,
        v_status,
        v_field_type,
        v_options,
        v_rules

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


    if v_candidate_id is distinct from (select auth.uid())
       or v_status <> 'draft' then

        raise exception
            'Cette candidature n''est plus modifiable.';

    end if;


    case v_field_type

        -- ----------------------------------------------------
        -- Nombre
        -- ----------------------------------------------------

        when 'number' then

            if jsonb_typeof(new.answer) <> 'number' then
                raise exception
                    'La réponse doit être un nombre.';
            end if;

            v_answer_number := (new.answer #>> '{}')::numeric;

            if v_rules ? 'min'
               and v_answer_number < (v_rules ->> 'min')::numeric then

                raise exception
                    'La valeur est inférieure au minimum autorisé (%).',
                    v_rules ->> 'min';

            end if;

            if v_rules ? 'max'
               and v_answer_number > (v_rules ->> 'max')::numeric then

                raise exception
                    'La valeur dépasse le maximum autorisé (%).',
                    v_rules ->> 'max';

            end if;


        -- ----------------------------------------------------
        -- Liste ou choix unique
        -- ----------------------------------------------------

        when 'select', 'radio' then

            if jsonb_typeof(new.answer) <> 'string'
               or not (
                   v_options @> jsonb_build_array(new.answer)
               ) then

                raise exception
                    'La réponse sélectionnée ne fait pas partie des choix autorisés.';

            end if;


        -- ----------------------------------------------------
        -- Date
        -- ----------------------------------------------------

        when 'date' then

            if jsonb_typeof(new.answer) <> 'string' then
                raise exception
                    'La réponse doit être une date.';
            end if;

            v_answer_text := new.answer #>> '{}';

            if v_answer_text <> '' then

                if v_answer_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
                    raise exception
                        'La date doit respecter le format AAAA-MM-JJ.';
                end if;

                begin
                    v_answer_date := v_answer_text::date;
                exception
                    when invalid_datetime_format
                      or datetime_field_overflow then
                        raise exception
                            'La date renseignée est invalide.';
                end;

                if pg_catalog.to_char(v_answer_date, 'YYYY-MM-DD')
                   <> v_answer_text then

                    raise exception
                        'La date renseignée est invalide.';

                end if;

                if v_rules ? 'min_date'
                   and v_answer_date < (v_rules ->> 'min_date')::date then

                    raise exception
                        'La date est antérieure à la date minimale autorisée (%).',
                        v_rules ->> 'min_date';

                end if;

                if v_rules ? 'max_date'
                   and v_answer_date > (v_rules ->> 'max_date')::date then

                    raise exception
                        'La date est postérieure à la date maximale autorisée (%).',
                        v_rules ->> 'max_date';

                end if;

            end if;


        -- ----------------------------------------------------
        -- Texte et texte long
        -- ----------------------------------------------------

        when 'text', 'textarea' then

            if jsonb_typeof(new.answer) <> 'string' then
                raise exception
                    'La réponse doit être un texte.';
            end if;

            v_answer_text := new.answer #>> '{}';

            if v_field_type = 'text' then
                v_max_length := 5000;
            else
                v_max_length := 20000;
            end if;

            if char_length(v_answer_text) > v_max_length then
                raise exception
                    'La réponse dépasse la limite absolue de % caractères.',
                    v_max_length;
            end if;

            if v_answer_text <> '' then

                if v_rules ? 'min_length'
                   and char_length(v_answer_text)
                       < (v_rules ->> 'min_length')::integer then

                    raise exception
                        'La réponse doit contenir au moins % caractères.',
                        v_rules ->> 'min_length';

                end if;

                if v_rules ? 'max_length'
                   and char_length(v_answer_text)
                       > (v_rules ->> 'max_length')::integer then

                    raise exception
                        'La réponse ne doit pas dépasser % caractères.',
                        v_rules ->> 'max_length';

                end if;

                if v_rules ? 'pattern'
                   and v_answer_text !~ (v_rules ->> 'pattern') then

                    raise exception
                        'La réponse ne respecte pas le format demandé.';

                end if;

            end if;


        else

            raise exception
                'Type de champ non pris en charge.';

    end case;

    return new;

end;
$function$;


-- ============================================================
-- 4. RENFORCER LA VALIDATION DES DOCUMENTS CANDIDATS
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

    v_storage_metadata jsonb;
    v_actual_size bigint;
    v_actual_mime text;
    v_filename text;
begin

    if (select auth.uid()) is null then
        raise exception 'Authentification obligatoire.';
    end if;


    -- Les métadonnées du fichier ne peuvent pas être remplacées
    -- par une simple modification de la ligne SQL.
    if tg_op = 'UPDATE' then

        if new.id is distinct from old.id
           or new.application_id is distinct from old.application_id
           or new.required_document_id is distinct from old.required_document_id
           or new.storage_bucket is distinct from old.storage_bucket
           or new.storage_path is distinct from old.storage_path
           or new.original_filename is distinct from old.original_filename
           or new.mime_type is distinct from old.mime_type
           or new.file_size_bytes is distinct from old.file_size_bytes
           or new.uploaded_by is distinct from old.uploaded_by
           or new.created_at is distinct from old.created_at then

            raise exception
                'Les métadonnées techniques d''un document sont immuables.';

        end if;

    end if;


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


    if v_candidate_id is distinct from (select auth.uid())
       or v_status <> 'draft' then

        raise exception
            'Les documents ne peuvent être ajoutés qu''à un brouillon personnel.';

    end if;


    if new.storage_bucket <> 'candidate-applications' then
        raise exception 'Bucket de stockage invalide.';
    end if;


    -- Chemin obligatoire :
    -- candidat/application/uuid_fichier.extension

    if new.storage_path !~*
       '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpe?g|png)$'

       or split_part(new.storage_path, '/', 1)
          <> v_candidate_id::text

       or split_part(new.storage_path, '/', 2)
          <> new.application_id::text then

        raise exception
            'Le chemin du document ne respecte pas la structure autorisée.';

    end if;


    -- Vérifier l'existence réelle du fichier.
    select so.metadata
    into v_storage_metadata
    from storage.objects as so
    where so.bucket_id = 'candidate-applications'
      and so.name = new.storage_path;


    if not found then
        raise exception
            'Le fichier justificatif doit être téléversé avant son enregistrement.';
    end if;


    -- Récupérer la taille réelle depuis Storage.
    if v_storage_metadata ->> 'size' is null
       or (v_storage_metadata ->> 'size') !~ '^[0-9]+$' then

        raise exception
            'Impossible de vérifier la taille réelle du document.';

    end if;

    v_actual_size := (v_storage_metadata ->> 'size')::bigint;


    -- Récupérer le type MIME réel.
    v_actual_mime := pg_catalog.lower(
        pg_catalog.btrim(v_storage_metadata ->> 'mimetype')
    );

    if v_actual_mime is null or v_actual_mime = '' then
        raise exception
            'Impossible de vérifier le type réel du document.';
    end if;


    -- Le type réel doit être autorisé par l'offre.
    if not (v_actual_mime = any(v_allowed_mime_types)) then
        raise exception
            'Le format réel de ce document n''est pas autorisé.';
    end if;


    -- Vérifier la cohérence entre le MIME et l'extension.
    v_filename := split_part(new.storage_path, '/', 3);

    if (
        v_actual_mime = 'application/pdf'
        and v_filename !~* '[.]pdf$'
    ) or (
        v_actual_mime = 'image/jpeg'
        and v_filename !~* '[.]jpe?g$'
    ) or (
        v_actual_mime = 'image/png'
        and v_filename !~* '[.]png$'
    ) then

        raise exception
            'L''extension du fichier ne correspond pas à son type MIME.';

    end if;


    -- Taille maximale autorisée par la pièce et le bucket.
    if v_actual_size < 1
       or v_actual_size > 10485760
       or v_actual_size > coalesce(v_max_size, 10485760) then

        raise exception
            'La taille maximale autorisée pour cette pièce justificative est dépassée.';

    end if;


    -- Les valeurs provenant du client ne sont pas considérées fiables.
    new.storage_bucket := 'candidate-applications';
    new.mime_type := v_actual_mime;
    new.file_size_bytes := v_actual_size;
    new.uploaded_by := (select auth.uid());

    return new;

end;
$function$;


drop trigger if exists application_document_validation
on public.application_documents;

create trigger application_document_validation
before insert or update
on public.application_documents
for each row
execute function private.validate_application_document();


-- ============================================================
-- 5. RESSERRER LA POLITIQUE DE TÉLÉVERSEMENT STORAGE
-- ============================================================

drop policy if exists candidate_application_storage_insert
on storage.objects;

create policy candidate_application_storage_insert
on storage.objects
for insert
to authenticated
with check (

    bucket_id = 'candidate-applications'

    and name ~*
    '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpe?g|png)$'

    and split_part(name, '/', 1) = (select auth.uid())::text

    and exists (
        select 1
        from public.applications as a
        where a.id::text = split_part(name, '/', 2)
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);


drop policy if exists candidate_application_storage_delete
on storage.objects;

create policy candidate_application_storage_delete
on storage.objects
for delete
to authenticated
using (

    bucket_id = 'candidate-applications'

    and name ~*
    '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpe?g|png)$'

    and split_part(name, '/', 1) = (select auth.uid())::text

    and exists (
        select 1
        from public.applications as a
        where a.id::text = split_part(name, '/', 2)
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);


-- ============================================================
-- 6. CONTRÔLER TOUS LES FICHIERS AVANT SOUMISSION
-- ============================================================

create or replace function private.validate_application_submission_artifacts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin

    if old.status = 'draft'
       and new.status = 'submitted' then

        -- Aucun document enregistré ne doit être manquant.
        if exists (
            select 1
            from public.application_documents as d

            left join storage.objects as so
                on so.bucket_id = d.storage_bucket
               and so.name = d.storage_path

            where d.application_id = new.id
              and (
                  so.id is null

                  or so.metadata ->> 'size'
                     is distinct from d.file_size_bytes::text

                  or pg_catalog.lower(
                         so.metadata ->> 'mimetype'
                     ) is distinct from d.mime_type
              )
        ) then

            raise exception
                'Un ou plusieurs fichiers justificatifs sont manquants ou leurs métadonnées ne correspondent plus au stockage.';

        end if;

    end if;

    return new;

end;
$function$;

revoke all on function private.validate_application_submission_artifacts()
from public, anon, authenticated;


create trigger applications_submission_artifacts_guard
before update of status
on public.applications
for each row
execute function private.validate_application_submission_artifacts();


-- ============================================================
-- FIN DE LA MIGRATION 009
-- ============================================================

commit;
