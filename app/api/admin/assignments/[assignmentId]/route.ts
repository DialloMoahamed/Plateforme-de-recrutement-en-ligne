import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

/**
 * PATCH /api/admin/assignments/{assignmentId}
 * Corps : { "active": boolean, "reason"?: string }
 *
 * Désactive (motif obligatoire) ou réactive une affectation.
 * Une affectation n'est jamais supprimée, afin de conserver l'historique.
 * Permission : applications.assign.
 */
export async function PATCH(
  request: Request,
  { params }: { params: Promise<{ assignmentId: string }> },
) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { assignmentId } = await params;

  if (!isUuid(assignmentId)) {
    return errorResponse(400, "Identifiant d'attribution invalide.");
  }

  const body = await readJsonObject(request);

  if (!body || typeof body.active !== "boolean") {
    return errorResponse(400, "Le champ « active » (booléen) est obligatoire.");
  }

  if (
    body.reason !== undefined &&
    body.reason !== null &&
    typeof body.reason !== "string"
  ) {
    return errorResponse(400, "Le champ « reason » doit être un texte.");
  }

  const { error } = await session.supabase.rpc(
    "admin_set_assignment_active",
    {
      p_assignment_id: assignmentId,
      p_active: body.active,
      p_reason: typeof body.reason === "string" ? body.reason : null,
    },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ success: true, active: body.active });
}
