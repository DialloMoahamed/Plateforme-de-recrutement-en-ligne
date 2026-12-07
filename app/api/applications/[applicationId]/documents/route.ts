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
 * GET /api/applications/{applicationId}/documents
 * Liste des pièces d'un dossier (numéro d'ordre identique à l'index du
 * dossier PDF). Le chemin Storage n'est jamais retourné ; le fichier se
 * télécharge via .../documents/{documentId}/download.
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
    "viewed",
    applicationId,
  );

  if (auditFailure) {
    return auditFailure;
  }

  const { data, error } = await session.supabase.rpc(
    "get_application_dossier_documents",
    { p_application_id: applicationId },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  const rows = (data ?? []) as Array<Record<string, unknown>>;

  if (rows.length === 0) {
    // Soit pas d'accès, soit offre sans pièce exigée : indistinguable.
    return jsonResponse({ items: [] });
  }

  const items = rows.map((row) => ({
    item_no: row.item_no,
    code: row.code,
    name: row.name,
    is_required: row.is_required,
    document_id: row.document_id,
    original_filename: row.original_filename,
    mime_type: row.mime_type,
    file_size_bytes: row.file_size_bytes,
  }));

  return jsonResponse({ items });
}
