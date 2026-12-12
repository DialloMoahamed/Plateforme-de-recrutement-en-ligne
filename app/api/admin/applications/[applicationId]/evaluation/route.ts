import {
  getMyEvaluationRoute,
  saveEvaluationRoute,
} from "@/lib/evaluations/evaluation-routes";

/**
 * GET /api/admin/applications/{applicationId}/evaluation
 * Ma propre évaluation, la grille figée de la candidature et l'état de la
 * fenêtre d'évaluation (under_review et admissible). 404 uniforme si le
 * dossier n'est pas accessible.
 *
 * PUT /api/admin/applications/{applicationId}/evaluation
 * Corps : { scores: [{criterion_id, score, comment?}], overall_comment?,
 *           submit?: boolean, expected_revision?, request_id? }
 * Enregistre un brouillon ou, avec submit: true, soumet l'évaluation.
 * Idempotent par request_id (ou en-tête Idempotency-Key).
 * Codes : 200, 400, 401, 403 (forbidden, own_application), 404,
 *         409 (window_closed, evaluation_submitted, stale_revision,
 *         request_id_conflict), 422 (score_out_of_range, unknown_criterion,
 *         incomplete).
 */
export const GET = getMyEvaluationRoute;
export const PUT = saveEvaluationRoute;
