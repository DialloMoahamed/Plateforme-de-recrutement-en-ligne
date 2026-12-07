-- ============================================================
-- Migration 016 — Module E : reçus de soumission (REC-04)
--
-- Un reçu horodaté, à référence unique, est créé automatiquement à
-- la soumission d'une candidature (brouillon -> soumise), dans la
-- même transaction. Son contenu est construit UNIQUEMENT à partir des
-- données figées de la candidature (snapshots) : il ne peut contenir
-- ni note, ni évaluation, ni observation, ni décision interne.
--
-- Le reçu est immuable. Lecture : le candidat propriétaire et les
-- profils qui peuvent déjà accéder au dossier (can_access_application).
-- Migration additive ; les candidatures déjà soumises reçoivent un
-- reçu rétroactif (émis à la date de leur soumission).
-- ============================================================

-- ------------------------------------------------------------
-- 1. Séquence de références et table
-- ------------------------------------------------------------
create sequence private.application_receipt_seq;

revoke all on sequence private.application_receipt_seq
    from public, anon, authenticated;

create table public.application_receipts (
    id uuid primary key default gen_random_uuid(),

    application_id uuid not null
        references public.applications(id) on delete restrict,

    -- Référence unique remise au candidat, ex. RC-2026-000001.
    reference text not null,

    issued_at timestamptz not null,

    -- Contenu figé du reçu (jamais de donnée interne).
    payload jsonb not null,

    -- Empreinte SHA-256 du contenu, pour détecter toute altération.
    content_hash text not null,

    created_at timestamptz not null default now(),

    constraint application_receipts_application_unique
        unique (application_id),

    constraint application_receipts_reference_unique
        unique (reference),

    constraint application_receipts_reference_format
        check (reference ~ '^RC-[0-9]{4}-[0-9]{6,}$'),

    constraint application_receipts_payload_check
        check (jsonb_typeof(payload) = 'object'),

    constraint application_receipts_hash_check
        check (content_hash ~ '^[0-9a-f]{64}$')
);

-- ------------------------------------------------------------
-- 2. Construction du contenu à partir des snapshots
-- ------------------------------------------------------------
create or replace function private.build_receipt_payload(
    p_application_id uuid
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $function$
    select pg_catalog.jsonb_build_object(
        'application_id', a.id,
        'submitted_at', a.submitted_at,
        'candidate', pg_catalog.jsonb_build_object(
            'first_name', a.candidate_snapshot -> 'first_name',
            'last_name', a.candidate_snapshot -> 'last_name',
            'email', a.candidate_snapshot -> 'email'
        ),
        'offer', pg_catalog.jsonb_build_object(
            'reference', a.offer_snapshot -> 'reference',
            'title', a.offer_snapshot -> 'title',
            'location', a.offer_snapshot -> 'location',
            'opens_at', a.offer_snapshot -> 'opens_at',
            'closes_at', a.offer_snapshot -> 'closes_at'
        ),
        'documents', coalesce((
            select pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'name', rd.name,
                    'original_filename', ad.original_filename,
                    'mime_type', ad.mime_type,
                    'file_size_bytes', ad.file_size_bytes
                )
                order by rd.display_order, rd.code
            )
            from public.application_documents as ad
            join public.offer_required_documents as rd
                on rd.id = ad.required_document_id
            where ad.application_id = a.id
        ), '[]'::jsonb)
    )
    from public.applications as a
    where a.id = p_application_id
      and a.status <> 'draft';
$function$;

revoke all on function private.build_receipt_payload(uuid)
    from public, anon, authenticated;

-- ------------------------------------------------------------
-- 3. Émission du reçu (appelée par le déclencheur et la reprise)
-- ------------------------------------------------------------
create or replace function private.issue_application_receipt(
    p_application_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_submitted_at timestamptz;
    v_payload jsonb;
    v_receipt_id uuid;
begin
    select a.submitted_at
    into v_submitted_at
    from public.applications as a
    where a.id = p_application_id
      and a.status <> 'draft';

    if v_submitted_at is null then
        raise exception 'Reçu impossible : candidature non soumise.';
    end if;

    v_payload := private.build_receipt_payload(p_application_id);

    insert into public.application_receipts (
        application_id,
        reference,
        issued_at,
        payload,
        content_hash
    )
    values (
        p_application_id,
        'RC-'
            || pg_catalog.to_char(v_submitted_at at time zone 'UTC', 'YYYY')
            || '-'
            || pg_catalog.lpad(
                pg_catalog.nextval('private.application_receipt_seq')::text,
                6,
                '0'
            ),
        v_submitted_at,
        v_payload,
        pg_catalog.encode(
            pg_catalog.sha256(
                pg_catalog.convert_to(v_payload::text, 'UTF8')
            ),
            'hex'
        )
    )
    on conflict (application_id) do nothing
    returning id into v_receipt_id;

    return v_receipt_id;
end;
$function$;

revoke all on function private.issue_application_receipt(uuid)
    from public, anon, authenticated;

-- ------------------------------------------------------------
-- 4. Déclencheur : reçu à la soumission
-- ------------------------------------------------------------
create or replace function private.application_receipt_on_submit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_receipt_id uuid;
begin
    v_receipt_id := private.issue_application_receipt(new.id);

    if v_receipt_id is not null then
        perform private.write_audit_log(
            'application.receipt_issued',
            'application_receipt',
            v_receipt_id,
            pg_catalog.jsonb_build_object('application_id', new.id)
        );
    end if;

    return null;
end;
$function$;

revoke all on function private.application_receipt_on_submit()
    from public, anon, authenticated;

create trigger applications_issue_receipt
after update of status on public.applications
for each row
when (old.status = 'draft' and new.status = 'submitted')
execute function private.application_receipt_on_submit();

-- ------------------------------------------------------------
-- 5. Immuabilité du reçu
-- ------------------------------------------------------------
create or replace function private.application_receipts_immutable()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
    raise exception 'Un reçu de soumission ne peut pas être modifié.';
end;
$function$;

revoke all on function private.application_receipts_immutable()
    from public, anon, authenticated;

create trigger application_receipts_no_update
before update on public.application_receipts
for each row
execute function private.application_receipts_immutable();

-- ------------------------------------------------------------
-- 6. RLS et privilèges
-- ------------------------------------------------------------
alter table public.application_receipts enable row level security;

revoke all on table public.application_receipts from anon, authenticated;
grant select on table public.application_receipts to authenticated;

create policy application_receipts_read
on public.application_receipts
for select
to authenticated
using (
    (select private.can_access_application(application_id))
);

-- ------------------------------------------------------------
-- 7. Reprise : reçus rétroactifs des candidatures déjà soumises
-- ------------------------------------------------------------
do $backfill$
declare
    v_id uuid;
begin
    for v_id in
        select a.id
        from public.applications as a
        where a.status <> 'draft'
          and not exists (
              select 1
              from public.application_receipts as r
              where r.application_id = a.id
          )
        order by a.submitted_at, a.id
    loop
        perform private.issue_application_receipt(v_id);
    end loop;
end;
$backfill$;

-- ------------------------------------------------------------
-- 8. Pièces d'un dossier (pour le PDF consolidé et le téléchargement)
--
-- SECURITY DEFINER car un candidat ne lit pas les pièces exigées d'une
-- offre archivée ; l'accès est vérifié explicitement avec
-- can_access_application (propriétaire ou profil habilité). Aucune
-- donnée interne n'est retournée.
-- ------------------------------------------------------------
create function public.get_application_dossier_documents(
    p_application_id uuid
)
returns table (
    item_no integer,
    code text,
    name text,
    is_required boolean,
    document_id uuid,
    storage_bucket text,
    storage_path text,
    original_filename text,
    mime_type text,
    file_size_bytes bigint
)
language sql
stable
security definer
set search_path = ''
as $function$
    select
        (pg_catalog.row_number() over (
            order by rd.display_order, rd.code
        ))::integer as item_no,
        rd.code,
        rd.name,
        rd.is_required,
        ad.id as document_id,
        ad.storage_bucket,
        ad.storage_path,
        ad.original_filename,
        ad.mime_type,
        ad.file_size_bytes
    from public.applications as a
    join public.offer_required_documents as rd
        on rd.offer_id = a.offer_id
    left join public.application_documents as ad
        on ad.application_id = a.id
       and ad.required_document_id = rd.id
    where a.id = p_application_id
      and (select auth.uid()) is not null
      and (select private.can_access_application(p_application_id))
    order by rd.display_order, rd.code;
$function$;

revoke all on function public.get_application_dossier_documents(uuid)
    from public, anon;

grant execute on function public.get_application_dossier_documents(uuid)
    to authenticated;
