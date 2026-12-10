import { NextResponse } from "next/server";

import { requireSession } from "@/lib/api/admin-session";
import { recordAccessEvent } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
} from "@/lib/api/http";

type Params = {
  params: Promise<{ applicationId: string; documentId: string }>;
};

/** Durée de validité du lien temporaire, en secondes. */
const SIGNED_URL_TTL_SECONDS = 60;

/** Seuls ces types s'affichent dans le navigateur. */
const PREVIEWABLE_MIME_TYPES = new Set([
  "application/pdf",
  "image/jpeg",
  "image/png",
]);

/**
 * GET /api/applications/{applicationId}/documents/{documentId}/preview
 *
 * Prévisualisation d'une pièce : lien temporaire de 60 secondes sans
 * forcer le téléchargement. Refusée (409) tant que le contenu du fichier
 * n'a pas été vérifié par le serveur (module J) ou si son type ne
 * s'affiche pas en ligne : la pièce reste alors téléchargeable
 * uniquement (…/download, en pièce jointe). Même contrôle d'accès et
 * même journalisation que le téléchargement.
 */
export async function GET(request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { applicationId, documentId } = await params;

  if (!isUuid(applicationId) || !isUuid(documentId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  const auditFailure = await recordAccessEvent(
    session.supabase,
    request,
    "document_previewed",
    applicationId,
    documentId,
  );

  if (auditFailure) {
    return auditFailure;
  }

  const { data: document, error } = await session.supabase
    .from("application_documents")
    .select("storage_bucket, storage_path, mime_type")
    .eq("id", documentId)
    .eq("application_id", applicationId)
    .maybeSingle();

  if (error) {
    return databaseErrorResponse(error);
  }

  if (!document) {
    return errorResponse(404, "Document introuvable.");
  }

  if (!PREVIEWABLE_MIME_TYPES.has(document.mime_type)) {
    return errorResponse(
      409,
      "Ce type de fichier ne peut pas être prévisualisé : téléchargez-le.",
    );
  }

  const { data: check, error: checkError } = await session.supabase
    .from("application_document_checks")
    .select("status")
    .eq("document_id", documentId)
    .maybeSingle();

  if (checkError) {
    return databaseErrorResponse(checkError);
  }

  if (check?.status !== "verified") {
    return errorResponse(
      409,
      "Le contenu de ce fichier n'a pas été vérifié : prévisualisation indisponible.",
    );
  }

  const { data: signed, error: signError } = await session.supabase.storage
    .from(document.storage_bucket)
    .createSignedUrl(document.storage_path, SIGNED_URL_TTL_SECONDS);

  if (signError || !signed?.signedUrl) {
    return errorResponse(404, "Document introuvable.");
  }

  return NextResponse.redirect(signed.signedUrl, {
    status: 302,
    headers: { "Cache-Control": "no-store" },
  });
}
