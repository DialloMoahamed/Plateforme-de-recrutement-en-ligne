import { statusChangeRoute } from "@/lib/applications/status-routes";

/**
 * POST /api/admin/applications/{applicationId}/status
 * Corps : { new_status, internal_reason?, public_message?, expected_status?, request_id? }
 *
 * Changement de statut générique (ex. mise en examen). La matrice des
 * transitions, les permissions et les motifs sont appliqués en base.
 * 200 succès (ou rejeu idempotent) · 400 requête invalide · 401 · 403 ·
 * 404 · 409 conflit (statut périmé, déjà fait) · 422 transition/motif refusés.
 */
export const POST = statusChangeRoute({ statusField: "new_status" });
