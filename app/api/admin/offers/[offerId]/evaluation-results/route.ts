import { offerResultsRoute } from "@/lib/evaluations/evaluation-routes";

/**
 * GET /api/admin/offers/{offerId}/evaluation-results?limit=&offset=
 * Tableau comparatif de l'offre : totaux bruts par évaluateur, écart,
 * moyenne PROVISOIRE (D04). Trié par ancienneté de candidature, jamais par
 * note. Permission : evaluations.compare. Consultation journalisée.
 */
export const GET = offerResultsRoute;
