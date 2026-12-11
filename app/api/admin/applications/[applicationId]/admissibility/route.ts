import {
  ADMISSIBILITY_TARGETS,
  type ApplicationStatus,
} from "@/lib/applications/status";
import { statusChangeRoute } from "@/lib/applications/status-routes";

/**
 * POST /api/admin/applications/{applicationId}/admissibility
 * Corps : { decision: "admissible" | "non_admissible", internal_reason,
 *           public_message?, expected_status?, request_id? }
 *
 * Décision d'admissibilité (depuis under_review uniquement, motif interne
 * obligatoire). Mêmes codes de réponse que /status.
 */
export const POST = statusChangeRoute({
  statusField: "decision",
  allowedTargets: ADMISSIBILITY_TARGETS as readonly ApplicationStatus[],
});
