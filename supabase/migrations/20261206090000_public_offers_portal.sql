-- ============================================================
-- Migration 015 — Module M : portail public des offres (backend)
--
-- Objectif : exposer aux visiteurs anonymes, de façon contrôlée,
-- uniquement les offres PUBLIÉES et ACTUELLEMENT OUVERTES
-- (opens_at <= now() < closes_at, même règle que la création d'un
-- brouillon et la soumission), sans jamais désactiver la RLS.
--
-- - list_public_offers / get_public_offer : SECURITY INVOKER, donc
--   soumises aux politiques RLS de l'appelant ; colonnes explicites
--   (jamais created_by / updated_by ni chemin Storage).
-- - resolve_public_offer_document : SECURITY DEFINER, réservée à
--   service_role (route serveur). Elle renvoie le chemin Storage
--   uniquement pour un document public d'une offre ouverte.
--
-- Migration additive : aucune table ni politique existante modifiée.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Liste publique paginée
-- ------------------------------------------------------------
create function public.list_public_offers(
    p_search text default null,
    p_location text default null,
    p_limit integer default 20,
    p_offset integer default 0
)
returns table (
    id uuid,
    reference text,
    title text,
    summary text,
    location text,
    opens_at timestamptz,
    closes_at timestamptz,
    published_at timestamptz,
    has_public_notice boolean,
    total_count bigint
)
language sql
stable
security invoker
set search_path = ''
as $$
    select
        o.id,
        o.reference,
        o.title,
        o.summary,
        o.location,
        o.opens_at,
        o.closes_at,
        o.published_at,
        exists (
            select 1
            from public.offer_documents as d
            where d.offer_id = o.id
              and d.document_type = 'notice'
              and d.is_public = true
        ) as has_public_notice,
        count(*) over () as total_count
    from public.recruitment_offers as o
    where o.status = 'published'
      and o.opens_at is not null
      and o.closes_at is not null
      and o.opens_at <= pg_catalog.now()
      and o.closes_at > pg_catalog.now()
      and (
          nullif(btrim(p_search), '') is null
          or o.title ilike '%' || replace(replace(replace(btrim(p_search),
                 '\', '\\'), '%', '\%'), '_', '\_') || '%'
          or o.reference ilike '%' || replace(replace(replace(btrim(p_search),
                 '\', '\\'), '%', '\%'), '_', '\_') || '%'
          or o.summary ilike '%' || replace(replace(replace(btrim(p_search),
                 '\', '\\'), '%', '\%'), '_', '\_') || '%'
      )
      and (
          nullif(btrim(p_location), '') is null
          or o.location ilike '%' || replace(replace(replace(btrim(p_location),
                 '\', '\\'), '%', '\%'), '_', '\_') || '%'
      )
    order by o.closes_at asc, o.id asc
    limit least(greatest(coalesce(p_limit, 20), 1), 50)
    offset greatest(coalesce(p_offset, 0), 0);
$$;

-- ------------------------------------------------------------
-- 2. Détail public d'une offre (NULL si non publique)
-- ------------------------------------------------------------
create function public.get_public_offer(p_offer_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
    select jsonb_build_object(
        'id', o.id,
        'reference', o.reference,
        'title', o.title,
        'summary', o.summary,
        'description', o.description,
        'application_instructions', o.application_instructions,
        'eligibility_criteria', o.eligibility_criteria,
        'location', o.location,
        'opens_at', o.opens_at,
        'closes_at', o.closes_at,
        'published_at', o.published_at,
        'required_documents', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'code', r.code,
                    'name', r.name,
                    'description', r.description,
                    'is_required', r.is_required,
                    'allowed_mime_types', r.allowed_mime_types,
                    'max_file_size_bytes', r.max_file_size_bytes
                )
                order by r.display_order, r.code
            )
            from public.offer_required_documents as r
            where r.offer_id = o.id
        ), '[]'::jsonb),
        'documents', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', d.id,
                    'title', d.title,
                    'document_type', d.document_type,
                    'original_filename', d.original_filename,
                    'file_size_bytes', d.file_size_bytes
                )
                order by d.display_order, d.created_at, d.id
            )
            from public.offer_documents as d
            where d.offer_id = o.id
              and d.is_public = true
        ), '[]'::jsonb)
    )
    from public.recruitment_offers as o
    where o.id = p_offer_id
      and o.status = 'published'
      and o.opens_at is not null
      and o.closes_at is not null
      and o.opens_at <= pg_catalog.now()
      and o.closes_at > pg_catalog.now();
$$;

-- ------------------------------------------------------------
-- 3. Résolution d'un document public (serveur uniquement)
-- ------------------------------------------------------------
create function public.resolve_public_offer_document(
    p_offer_id uuid,
    p_document_id uuid
)
returns table (
    storage_bucket text,
    storage_path text,
    original_filename text,
    mime_type text
)
language sql
stable
security definer
set search_path = ''
as $$
    select
        d.storage_bucket,
        d.storage_path,
        d.original_filename,
        d.mime_type
    from public.offer_documents as d
    join public.recruitment_offers as o on o.id = d.offer_id
    where d.id = p_document_id
      and d.offer_id = p_offer_id
      and d.is_public = true
      and d.storage_bucket = 'offer-documents'
      and o.status = 'published'
      and o.opens_at is not null
      and o.closes_at is not null
      and o.opens_at <= pg_catalog.now()
      and o.closes_at > pg_catalog.now();
$$;

-- ------------------------------------------------------------
-- 4. Privilèges
-- ------------------------------------------------------------
revoke all on function public.list_public_offers(text, text, integer, integer)
    from public, anon, authenticated;
revoke all on function public.get_public_offer(uuid)
    from public, anon, authenticated;
revoke all on function public.resolve_public_offer_document(uuid, uuid)
    from public, anon, authenticated;

grant execute on function public.list_public_offers(text, text, integer, integer)
    to anon, authenticated, service_role;
grant execute on function public.get_public_offer(uuid)
    to anon, authenticated, service_role;
grant execute on function public.resolve_public_offer_document(uuid, uuid)
    to service_role;
