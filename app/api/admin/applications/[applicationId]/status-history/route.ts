import { readRoute } from "@/lib/applications/status-routes";

/**
 * GET /api/admin/applications/{applicationId}/status-history
 * Historique immuable des statuts. Les motifs internes ne sont renvoyés
 * qu'aux rôles disposant de applications.history.read_internal.
 */
export const GET = readRoute("status-history");
