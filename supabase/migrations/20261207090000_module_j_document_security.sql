-- ============================================================
-- MODULE J : SÉCURITÉ DOCUMENTAIRE
-- Cahier des charges : §9.2, §8.1
--
-- Le Content-Type déclaré par le client à Storage ne prouve pas le type
-- réel du fichier. Cette migration ajoute un registre de vérification
-- alimenté exclusivement par le serveur après examen des octets :
-- signature binaire, structure, contenu actif et empreinte SHA-256.
--
-- Elle impose également la vérification des pièces avant soumission,
-- lie le résultat à l'objet Storage effectivement examiné, limite les
-- objets par brouillon et aligne l'accès public Storage sur le portail.
--
-- Hors périmètre : aucune analyse anti-malware par signatures n'est
-- effectuée ici (décision D23, fournisseur à choisir).
-- ============================================================


-- ============================================================
-- 1. TABLE DES CONTRÔLES DE CONTENU
-- ============================================================

create table public.application_document_checks (
    document_id uuid primary key
        references public.application_documents(id) on delete cascade,

    status text not null,
    content_sha256 text,
    storage_object_id uuid,
    storage_etag text,
    detail jsonb not null default '{}'::jsonb,
    checked_at timestamptz not null default now(),

    constraint application_document_checks_status_check
        check (status in ('verified', 'rejected')),

    constraint application_document_checks_sha256_check
        check (
            content_sha256 is null
            or content_sha256 ~ '^[0-9a-f]{64}$'
        ),

    constraint application_document_checks_verified_check
        check (
            status <> 'verified'
            or (
                content_sha256 is not null
                and storage_object_id is not null
                and storage_etag is not null
            )
        ),

    constraint application_document_checks_detail_check
        check (
            pg_catalog.jsonb_typeof(detail) = 'object'
            and pg_catalog.octet_length(detail::text) <= 2000
        )
);

alter table public.application_document_checks enable row level security;

revoke all on public.application_document_checks
    from public, anon, authenticated, service_role;

grant select on public.application_document_checks
    to authenticated, service_role;

create policy application_document_checks_read
on public.application_document_checks
for select
to authenticated
using (
    exists (
        select 1
        from public.application_documents as d
        where d.id = application_document_checks.document_id
          and (select private.can_access_application(d.application_id))
    )
);


-- Un contrôle d'un dossier soumis ne peut plus être modifié ou supprimé.
create or replace function private.freeze_document_checks()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_status text;
begin
    select a.status
      into v_status
      from public.application_documents as d
      inner join public.applications as a
        on a.id = d.application_id
     where d.id = old.document_id;

    if v_status is not null and v_status <> 'draft' then
        raise exception using
            errcode = '42501',
            message = 'Le contrôle d''un document de dossier soumis est immuable.';
    end if;

    if tg_op = 'DELETE' then
        return old;
    end if;

    return new;
end;
$function$;

revoke all on function private.freeze_document_checks()
    from public, anon, authenticated, service_role;

create trigger application_document_checks_freeze
before update or delete on public.application_document_checks
for each row
execute function private.freeze_document_checks();


-- ============================================================
-- 2. FONCTIONS RÉSERVÉES AU SERVEUR (service_role)
-- ============================================================

-- Informations nécessaires au serveur pour examiner le fichier.
-- Le chemin Storage n'est jamais exposé aux clients ordinaires.
create or replace function public.get_document_storage_info(
    p_document_id uuid
)
returns table (
    application_id uuid,
    candidate_id uuid,
    application_status text,
    storage_bucket text,
    storage_path text,
    original_filename text,
    declared_mime_type text,
    max_file_size_bytes bigint,
    object_id uuid,
    object_etag text,
    object_size bigint
)
language sql
stable
security definer
set search_path = ''
as $function$
    select
        d.application_id,
        a.candidate_id,
        a.status,
        d.storage_bucket,
        d.storage_path,
        d.original_filename,
        d.mime_type,
        least(
            10485760::bigint,
            coalesce(rd.max_file_size_bytes, 10485760)::bigint
        ),
        so.id,
        so.metadata ->> 'eTag',
        case
            when so.metadata ->> 'size' ~ '^[0-9]+$'
            then (so.metadata ->> 'size')::bigint
        end
    from public.application_documents as d
    inner join public.applications as a
        on a.id = d.application_id
    left join public.offer_required_documents as rd
        on rd.id = d.required_document_id
    left join storage.objects as so
        on so.bucket_id = d.storage_bucket
       and so.name = d.storage_path
    where d.id = p_document_id;
$function$;

revoke all on function public.get_document_storage_info(uuid)
    from public, anon, authenticated;

grant execute on function public.get_document_storage_info(uuid)
    to service_role;


-- Enregistre le résultat d'un examen réalisé côté serveur. La ligne de
-- candidature est verrouillée afin de sérialiser cette opération avec
-- une éventuelle soumission concurrente.
create or replace function public.record_document_verification(
    p_document_id uuid,
    p_status text,
    p_content_sha256 text,
    p_object_id uuid,
    p_object_etag text,
    p_detail jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_application_id uuid;
    v_app_status text;
    v_bucket text;
    v_path text;
    v_current_id uuid;
    v_current_etag text;
begin
    if p_status is null or p_status not in ('verified', 'rejected') then
        raise exception 'Résultat de vérification invalide.';
    end if;

    if p_status = 'verified'
       and (
           p_content_sha256 is null
           or p_content_sha256 !~ '^[0-9a-f]{64}$'
           or p_object_id is null
           or p_object_etag is null
       ) then
        raise exception 'Les éléments de preuve de vérification sont incomplets.';
    end if;

    if p_detail is not null
       and (
           pg_catalog.jsonb_typeof(p_detail) <> 'object'
           or pg_catalog.octet_length(p_detail::text) > 2000
       ) then
        raise exception 'Détails de vérification invalides.';
    end if;

    select d.application_id, a.status, d.storage_bucket, d.storage_path
      into v_application_id, v_app_status, v_bucket, v_path
      from public.application_documents as d
      inner join public.applications as a
        on a.id = d.application_id
     where d.id = p_document_id
     for update of a;

    if not found then
        raise exception 'Document introuvable.';
    end if;

    if v_app_status <> 'draft' then
        raise exception 'Le dossier est déjà soumis.';
    end if;

    select so.id, so.metadata ->> 'eTag'
      into v_current_id, v_current_etag
      from storage.objects as so
     where so.bucket_id = v_bucket
       and so.name = v_path;

    if v_current_id is null then
        raise exception 'Fichier introuvable dans le stockage.';
    end if;

    if p_status = 'verified'
       and (
           p_object_id is distinct from v_current_id
           or p_object_etag is distinct from v_current_etag
       ) then
        raise exception
            'Le fichier a changé pendant la vérification : recommencez.';
    end if;

    insert into public.application_document_checks (
        document_id,
        status,
        content_sha256,
        storage_object_id,
        storage_etag,
        detail,
        checked_at
    )
    values (
        p_document_id,
        p_status,
        case when p_status = 'verified' then p_content_sha256 end,
        case when p_status = 'verified' then v_current_id end,
        case when p_status = 'verified' then v_current_etag end,
        coalesce(p_detail, '{}'::jsonb),
        now()
    )
    on conflict (document_id) do update
       set status = excluded.status,
           content_sha256 = excluded.content_sha256,
           storage_object_id = excluded.storage_object_id,
           storage_etag = excluded.storage_etag,
           detail = excluded.detail,
           checked_at = excluded.checked_at;

    perform private.write_audit_log(
        case when p_status = 'verified'
             then 'document.content_verified'
             else 'document.content_rejected'
        end,
        'application_document',
        p_document_id,
        pg_catalog.jsonb_strip_nulls(
            pg_catalog.jsonb_build_object(
                'application_id', v_application_id,
                'reason', p_detail ->> 'reason'
            )
        )
    );
end;
$function$;

revoke all on function public.record_document_verification(
    uuid, text, text, uuid, text, jsonb
) from public, anon, authenticated;

grant execute on function public.record_document_verification(
    uuid, text, text, uuid, text, jsonb
) to service_role;


-- ============================================================
-- 3. SOUMISSION : TOUTES LES PIÈCES DOIVENT ÊTRE VÉRIFIÉES
-- ============================================================

create or replace function private.validate_application_submission_artifacts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
    if old.status = 'draft' and new.status = 'submitted' then
        -- Aucun document enregistré ne doit être manquant et les
        -- métadonnées Storage doivent toujours correspondre au dossier.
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
                  or pg_catalog.lower(so.metadata ->> 'mimetype')
                     is distinct from pg_catalog.lower(d.mime_type)
              )
        ) then
            raise exception
                'Un ou plusieurs fichiers justificatifs sont manquants ou leurs métadonnées ne correspondent plus au stockage.';
        end if;

        -- Chaque fichier doit avoir été examiné par le serveur et ne pas
        -- avoir été remplacé depuis cet examen.
        if exists (
            select 1
            from public.application_documents as d
            inner join storage.objects as so
              on so.bucket_id = d.storage_bucket
             and so.name = d.storage_path
            left join public.application_document_checks as c
              on c.document_id = d.id
            where d.application_id = new.id
              and (
                  c.document_id is null
                  or c.status <> 'verified'
                  or c.content_sha256 is null
                  or c.storage_object_id is distinct from so.id
                  or c.storage_etag is distinct from so.metadata ->> 'eTag'
              )
        ) then
            raise exception
                'Tous les fichiers justificatifs doivent être vérifiés avant la soumission.';
        end if;
    end if;

    return new;
end;
$function$;

revoke all on function private.validate_application_submission_artifacts()
    from public, anon, authenticated, service_role;

-- La fonction doit être réellement exécutée lors du passage draft -> submitted.
drop trigger if exists applications_validate_submission_artifacts
    on public.applications;

create trigger applications_validate_submission_artifacts
before update of status on public.applications
for each row
when (old.status = 'draft' and new.status = 'submitted')
execute function private.validate_application_submission_artifacts();


-- ============================================================
-- 4. STORAGE : PLAFOND PAR BROUILLON, LECTURE ET NETTOYAGE
-- ============================================================

-- Plafond provisoire (décision D07) : 30 objets par brouillon, pièces
-- orphelines comprises. Le verrou consultatif évite que deux téléversements
-- simultanés dépassent le plafond.
create or replace function private.draft_upload_allowed(
    p_application_id text
)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
    v_candidate_id uuid := auth.uid();
    v_count bigint;
    v_prefix text;
begin
    if v_candidate_id is null
       or p_application_id is null
       or p_application_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        return false;
    end if;

    v_prefix := v_candidate_id::text || '/' || p_application_id || '/';

    perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_prefix, 0)
    );

    select pg_catalog.count(*)
      into v_count
      from storage.objects as so
     where so.bucket_id = 'candidate-applications'
       and pg_catalog.left(so.name, pg_catalog.length(v_prefix)) = v_prefix;

    return v_count < 30;
end;
$function$;

revoke all on function private.draft_upload_allowed(text)
    from public, anon, authenticated, service_role;

grant execute on function private.draft_upload_allowed(text)
    to authenticated;


drop policy if exists candidate_application_storage_insert
    on storage.objects;

create policy candidate_application_storage_insert
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'candidate-applications'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpe?g|png)$'
    and split_part(name, '/', 1) = (select auth.uid())::text
    and exists (
        select 1
        from public.applications as a
        where a.id::text = split_part(name, '/', 2)
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
    and (select private.draft_upload_allowed(split_part(name, '/', 2)))
);

-- Le candidat peut lire ses propres fichiers, y compris les objets non
-- encore référencés par application_documents, pour pouvoir les identifier.
drop policy if exists candidate_application_storage_read_own
    on storage.objects;

create policy candidate_application_storage_read_own
on storage.objects
for select
to authenticated
using (
    bucket_id = 'candidate-applications'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/'
    and split_part(name, '/', 1) = (select auth.uid())::text
);

-- La suppression est limitée aux objets du propre brouillon du candidat.
-- Cela permet de nettoyer les objets orphelins sans toucher un dossier soumis.
drop policy if exists candidate_application_storage_delete_own
    on storage.objects;

create policy candidate_application_storage_delete_own
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'candidate-applications'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/'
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
-- 5. STORAGE PUBLIC DES OFFRES : MÊME RÈGLE QUE LE PORTAIL (G10)
-- ============================================================

-- La migration 002 autorisait la lecture directe des pièces publiques
-- d'offres publiées ou clôturées. Le portail (migration 015) n'expose que
-- les offres publiées et ouvertes. Les archives publiques relèvent de D20.
drop policy if exists offer_storage_public_read
    on storage.objects;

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
          and offer.status = 'published'
          and offer.opens_at <= now()
          and now() < offer.closes_at
    )
);


-- ============================================================
-- 6. NOM DE FICHIER D'ORIGINE
-- ============================================================

-- NOT VALID : les lignes existantes ne sont pas réécrites ; la règle
-- s'applique immédiatement aux nouvelles insertions et modifications.
alter table public.application_documents
    add constraint application_documents_filename_safe_check
    check (
        pg_catalog.char_length(original_filename) <= 255
        and original_filename !~ '[[:cntrl:]/\\]'
    )
    not valid;
