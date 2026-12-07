import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

const ASSIGNMENT_TYPES = ["evaluator", "observer"] as const;

type Params = { params: Promise<{ applicationId: string }> };

/**
 * GET /api/admin/applications/{applicationId}/assignments
 * Liste toutes les attributions (actives et inactives) d'un dossier.
 * Permission : applications.assign.
 */
export async function GET(_request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { applicationId } = await params;

  if (!isUuid(applicationId)) {
    return errorResponse(400, "Identifiant de dossier invalide.");
  }

  const { data, error } = await session.supabase.rpc(
    "admin_list_application_assignments",
    { p_application_id: applicationId },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ items: data ?? [] });
}

/**
 * POST /api/admin/applications/{applicationId}/assignments
 * Corps : { "user_id": uuid, "assignment_type": "evaluator" | "observer" }
 * Attribue (ou réactive) l'affectation d'un agent à un dossier.
 * Opération idempotente. Permission : applications.assign.
 */
export async function POST(request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { applicationId } = await params;

  if (!isUuid(applicationId)) {
    return errorResponse(400, "Identifiant de dossier invalide.");
  }

  const body = await readJsonObject(request);

  if (!body || !isUuid(body.user_id)) {
    return errorResponse(400, "Le champ « user_id » (UUID) est obligatoire.");
  }

  const assignmentType = body.assignment_type;

  if (
    typeof assignmentType !== "string" ||
    !(ASSIGNMENT_TYPES as readonly string[]).includes(assignmentType)
  ) {
    return errorResponse(
      400,
      "Le champ « assignment_type » doit valoir « evaluator » ou « observer ».",
    );
  }

  const { data, error } = await session.supabase.rpc(
    "admin_assign_application",
    {
      p_application_id: applicationId,
      p_user_id: body.user_id,
      p_assignment_type: assignmentType,
    },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ assignment_id: data }, 200);
}
