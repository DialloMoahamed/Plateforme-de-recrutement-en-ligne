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

/**
 * GET /api/applications/{applicationId}/documents/{documentId}/download
 *
 * Téléchargement contrôlé d'une pièce de candidature : la ligne du
 * document est lue avec la session de l'appelant (RLS), puis le lien
 * signé est créé avec cette même session, donc soumis à la politique
 * Storage de lecture. Redirection vers un lien de 60 secondes ; aucun
 * lien permanent. Sans droit : 404.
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
    "document_downloaded",
    applicationId,
    documentId,
  );

  if (auditFailure) {
    return auditFailure;
  }

  const { data: document, error } = await session.supabase
    .from("application_documents")
    .select("storage_bucket, storage_path, original_filename")
    .eq("id", documentId)
    .eq("application_id", applicationId)
    .maybeSingle();

  if (error) {
    return databaseErrorResponse(error);
  }

  if (!document) {
    return errorResponse(404, "Document introuvable.");
  }

  const { data: signed, error: signError } = await session.supabase.storage
    .from(document.storage_bucket)
    .createSignedUrl(document.storage_path, SIGNED_URL_TTL_SECONDS, {
      download: document.original_filename,
    });

  if (signError || !signed?.signedUrl) {
    return errorResponse(404, "Document introuvable.");
  }

  return NextResponse.redirect(signed.signedUrl, {
    status: 302,
    headers: { "Cache-Control": "no-store" },
  });
}
