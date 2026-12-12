import { revisionsRoute } from "@/lib/evaluations/evaluation-routes";

/**
 * GET /api/admin/applications/{applicationId}/evaluation-history
 * Révisions soumises : les miennes ; toutes pour evaluations.compare.
 */
export const GET = revisionsRoute;
