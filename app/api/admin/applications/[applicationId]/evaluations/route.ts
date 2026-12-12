import { compareEvaluationsRoute } from "@/lib/evaluations/evaluation-routes";

/**
 * GET /api/admin/applications/{applicationId}/evaluations
 * Comparatif brut de tous les évaluateurs (dernière version soumise de
 * chacun), écarts par critère, nombre d'évaluateurs. Aucun classement, aucune
 * note finale ; la moyenne est PROVISOIRE (D04 ouverte).
 * Permission : evaluations.compare (D12 provisoire). Consultation journalisée.
 */
export const GET = compareEvaluationsRoute;
