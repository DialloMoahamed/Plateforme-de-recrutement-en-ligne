import {
  deleteCriterionRoute,
  updateCriterionRoute,
} from "@/lib/evaluations/evaluation-routes";

/**
 * PATCH  /api/admin/offers/{offerId}/evaluation-criteria/{criterionId}
 * Corps : au moins un de { title, description, max_points, display_order,
 *         is_active } (la clé criterion_key est immuable).
 * DELETE idem. Permission : offers.manage ; 409 criteria_locked si la grille
 * est verrouillée.
 */
export const PATCH = updateCriterionRoute;
export const DELETE = deleteCriterionRoute;
