import "server-only";

import { requireSession } from "@/lib/api/admin-session";
import { requestContext } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

import {
  parseStatusChangeBody,
  runRead,
  runStatusChange,
  type ApplicationStatus,
  type HandlerResult,
  type ReadKind,
} from "./status.ts";

type Params = { params: Promise<{ applicationId: string }> };

function toResponse(result: HandlerResult) {
  return result.kind === "db_error"
    ? databaseErrorResponse(result.error)
    : jsonResponse(result.body, result.status);
}

/**
 * Corps commun des routes de changement de statut. L'autorisation réelle
 * (rôle, permission, matrice, motif) est portée par la fonction SQL
 * change_application_status avec l'identité du jeton de session.
 */
export function statusChangeRoute(options: {
  statusField: "new_status" | "decision";
  allowedTargets?: readonly ApplicationStatus[];
}) {
  return async function POST(request: Request, { params }: Params) {
    const session = await requireSession();

    if (!session.ok) {
      return session.response;
    }

    const { applicationId } = await params;

    if (!isUuid(applicationId)) {
      return errorResponse(400, "Identifiant de candidature invalide.");
    }

    const parsed = parseStatusChangeBody(await readJsonObject(request), {
      ...options,
      headerRequestId: request.headers.get("idempotency-key"),
    });

    if (!parsed.ok) {
      return errorResponse(400, parsed.message);
    }

    return toResponse(
      await runStatusChange(
        session.supabase,
        applicationId,
        parsed.value,
        requestContext(request),
      ),
    );
  };
}

/** Corps commun des routes de lecture (historiques, décisions, matrice). */
export function readRoute(kind: ReadKind) {
  return async function GET(
    request: Request,
    context: { params: Promise<{ applicationId?: string }> },
  ) {
    const session = await requireSession();

    if (!session.ok) {
      return session.response;
    }

    let applicationId: string | null = null;

    if (kind !== "transitions") {
      applicationId = (await context.params).applicationId ?? null;

      if (!isUuid(applicationId)) {
        return errorResponse(400, "Identifiant de candidature invalide.");
      }
    }

    return toResponse(
      await runRead(
        session.supabase,
        kind,
        applicationId,
        requestContext(request),
      ),
    );
  };
}
