import {
  SELECTION_TARGETS,
  type ApplicationStatus,
} from "@/lib/applications/status";
import { statusChangeRoute } from "@/lib/applications/status-routes";

/**
 * POST /api/admin/applications/{applicationId}/decision
 * Corps : { decision: "shortlisted" | "waitlisted" | "accepted" | "rejected",
 *           internal_reason, public_message?, expected_status?, request_id? }
 *
 * Décisions de sélection et décisions finales. Mêmes codes que /status.
 */
export const POST = statusChangeRoute({
  statusField: "decision",
  allowedTargets: SELECTION_TARGETS as readonly ApplicationStatus[],
});
