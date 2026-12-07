import { requireSession } from "@/lib/api/admin-session";
import { recordAccessEvent } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
} from "@/lib/api/http";

type Params = { params: Promise<{ applicationId: string }> };

/**
 * GET /api/applications/{applicationId}/receipt
 * Reçu de soumission (données figées). Visible par le candidat
 * propriétaire et par les profils habilités (RLS) ; 404 sinon.
 */
export async function GET(request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { applicationId } = await params;

  if (!isUuid(applicationId)) {
    return errorResponse(400, "Identifiant de candidature invalide.");
  }

  const auditFailure = await recordAccessEvent(
    session.supabase,
    request,
    "receipt_downloaded",
    applicationId,
  );

  if (auditFailure) {
    return auditFailure;
  }

  const { data, error } = await session.supabase
    .from("application_receipts")
    .select("reference, issued_at, content_hash, payload")
    .eq("application_id", applicationId)
    .maybeSingle();

  if (error) {
    return databaseErrorResponse(error);
  }

  if (!data) {
    return errorResponse(404, "Reçu introuvable.");
  }

  return jsonResponse({ receipt: data });
}
