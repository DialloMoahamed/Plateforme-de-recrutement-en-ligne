
-- ============================================================
-- PLATEFORME DE RECRUTEMENT
-- Migration 013 : Correction de la lecture des dossiers attribués
--
-- Défaut corrigé : dans la migration 011, la sous-requête de la
-- politique applications_read_owner_or_authorized utilisait
-- « aa.application_id = id ». Dans cette sous-requête, « id »
-- désigne application_assignments.id (colonne de l'alias aa) et non
-- applications.id. La condition n'était donc jamais vraie : aucun
-- évaluateur ni observateur affecté ne pouvait lire un dossier.
--
-- La référence est désormais qualifiée (applications.id).
-- ============================================================

begin;

drop policy if exists applications_read_owner_or_authorized
on public.applications;

create policy applications_read_owner_or_authorized
on public.applications
for select
to authenticated
using (

    -- Le candidat propriétaire peut lire son dossier.
    candidate_id = (select auth.uid())

    or

    -- Les administrateurs autorisés disposent d'un accès global.
    (select private.has_permission('applications.read.all'))

    or

    -- Les évaluateurs et observateurs voient uniquement
    -- les dossiers qui leur sont activement attribués
    -- et pour lesquels ils possèdent encore le rôle correspondant.
    (
        applications.status <> 'draft'

        and (
            select private.has_permission(
                'applications.read.assigned'
            )
        )

        and exists (
            select 1
            from public.application_assignments as aa

            inner join public.user_roles as ur
                on ur.user_id = aa.user_id
               and ur.role_code = aa.assignment_type

            where aa.application_id = applications.id
              and aa.user_id = (select auth.uid())
              and aa.is_active = true
              and aa.assignment_type in (
                  'evaluator',
                  'observer'
              )
        )
    )
);

commit;
