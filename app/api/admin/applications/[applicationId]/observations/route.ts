import {
  addObservationRoute,
  listObservationsRoute,
} from "@/lib/evaluations/evaluation-routes";

/**
 * GET  /api/admin/applications/{applicationId}/observations?limit=&offset=
 * POST /api/admin/applications/{applicationId}/observations
 * Corps : { content, request_id? }
 * Observations internes : jamais visibles du candidat, jamais dans les
 * notifications ni les exports candidat.
 */
export const GET = listObservationsRoute;
export const POST = addObservationRoute;
