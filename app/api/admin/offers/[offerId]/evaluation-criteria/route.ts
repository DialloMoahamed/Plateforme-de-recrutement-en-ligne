import {
  createCriterionRoute,
  listCriteriaRoute,
} from "@/lib/evaluations/evaluation-routes";

/**
 * GET  /api/admin/offers/{offerId}/evaluation-criteria
 * POST /api/admin/offers/{offerId}/evaluation-criteria
 * Corps : { criterion_key, title, max_points, description?, display_order?,
 *           is_active? }. Permission : offers.manage.
 * 409 criteria_locked dès qu'une candidature a été soumise (D37) ou que
 * l'offre n'est plus en brouillon.
 */
export const GET = listCriteriaRoute;
export const POST = createCriterionRoute;
