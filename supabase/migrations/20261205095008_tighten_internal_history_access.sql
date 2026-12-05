
-- ============================================================
-- MIGRATION 005 : Protection des historiques internes
-- ============================================================

begin;

-- Historique des changements de statut.
drop policy if exists application_status_history_read_authorized
on public.application_status_history;

create policy application_status_history_read_authorized
on public.application_status_history
for select
to authenticated
using (
    (select private.can_review_application(application_id))
);

-- Historique des décisions officielles.
drop policy if exists application_decisions_read_authorized
on public.application_decisions;

create policy application_decisions_read_authorized
on public.application_decisions
for select
to authenticated
using (
    (select private.can_review_application(application_id))
);

commit;
