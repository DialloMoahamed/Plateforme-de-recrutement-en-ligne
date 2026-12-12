import { reopenEvaluationRoute } from "@/lib/evaluations/evaluation-routes";

/**
 * POST /api/admin/applications/{applicationId}/evaluation/reopen
 * Corps facultatif : { expected_revision?, request_id? }
 * Rouvre MA propre évaluation soumise pour la réviser (révision n+1), tant
 * que la fenêtre d'évaluation est ouverte. La version soumise reste
 * conservée dans l'historique.
 */
export const POST = reopenEvaluationRoute;
