import { readRoute } from "@/lib/applications/status-routes";

/**
 * GET /api/admin/applications/{applicationId}/decisions
 * Décisions administratives enregistrées (même règle de confidentialité
 * des motifs internes que l'historique).
 */
export const GET = readRoute("decisions");
