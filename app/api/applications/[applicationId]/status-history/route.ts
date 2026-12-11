import { readRoute } from "@/lib/applications/status-routes";

/**
 * GET /api/applications/{applicationId}/status-history
 * Chronologie des statuts de SA candidature : statut, date, message public.
 * Aucun auteur, ancien statut ni motif interne.
 */
export const GET = readRoute("my-status-history");
