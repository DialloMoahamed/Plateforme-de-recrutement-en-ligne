-- ============================================================
-- MODULE J : CORRECTION DES POLITIQUES STORAGE CANDIDATES
--
-- La politique initiale validait les extensions au moyen d'un groupe
-- d'alternatives échappé incorrectement. Cette migration utilise des tests
-- de suffixe explicites, sans groupe regex, tout en conservant :
--   - trois segments UUID : candidat / candidature / fichier ;
--   - les extensions PDF, JPG, JPEG et PNG uniquement ;
--   - le propriétaire du brouillon ;
--   - le plafond transactionnel de 30 objets.
-- Les suppressions SQL directes de storage.objects restent interdites par
-- Supabase : les suppressions physiques passent par l'API Storage.
-- ============================================================

-- ------------------------------------------------------------
-- INSERT : candidat propriétaire d'un brouillon, chemin et extension sûrs
-- ------------------------------------------------------------
drop policy if exists candidate_application_storage_insert
    on storage.objects;

create policy candidate_application_storage_insert
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'candidate-applications'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.][a-z]+$'
    and (
        right(pg_catalog.lower(name), 4) = '.pdf'
        or right(pg_catalog.lower(name), 4) = '.jpg'
        or right(pg_catalog.lower(name), 5) = '.jpeg'
        or right(pg_catalog.lower(name), 4) = '.png'
    )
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

-- ------------------------------------------------------------
-- DELETE : remplacer les anciennes politiques par une règle unique stricte
-- ------------------------------------------------------------
drop policy if exists candidate_application_storage_delete
    on storage.objects;

drop policy if exists candidate_application_storage_delete_own
    on storage.objects;

create policy candidate_application_storage_delete_own
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'candidate-applications'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.][a-z]+$'
    and (
        right(pg_catalog.lower(name), 4) = '.pdf'
        or right(pg_catalog.lower(name), 4) = '.jpg'
        or right(pg_catalog.lower(name), 5) = '.jpeg'
        or right(pg_catalog.lower(name), 4) = '.png'
    )
    and split_part(name, '/', 1) = (select auth.uid())::text
    and exists (
        select 1
        from public.applications as a
        where a.id::text = split_part(name, '/', 2)
          and a.candidate_id = (select auth.uid())
          and a.status = 'draft'
    )
);
