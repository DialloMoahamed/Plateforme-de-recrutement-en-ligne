import { NextResponse } from "next/server";

import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
} from "@/lib/api/http";
import { createSupabaseAdminClient } from "@/lib/supabase/admin";

type Params = {
  params: Promise<{ offerId: string; documentId: string }>;
};

/** Durée de validité du lien temporaire, en secondes. */
const SIGNED_URL_TTL_SECONDS = 60;

/**
 * GET /api/public/offers/{offerId}/documents/{documentId}/download
 *
 * Téléchargement d'un document PUBLIC d'une offre ouverte. Aucune
 * authentification requise. Le chemin Storage n'est jamais fourni par
 * le visiteur : il est résolu côté serveur par la fonction SQL
 * resolve_public_offer_document (réservée à service_role), puis le
 * visiteur est redirigé vers un lien signé de courte durée.
 */
export async function GET(_request: Request, { params }: Params) {
  const { offerId, documentId } = await params;

  if (!isUuid(offerId) || !isUuid(documentId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  const admin = createSupabaseAdminClient();

  const { data, error } = await admin.rpc("resolve_public_offer_document", {
    p_offer_id: offerId,
    p_document_id: documentId,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  const document = Array.isArray(data) ? data[0] : null;

  if (!document) {
    return errorResponse(404, "Document introuvable.");
  }

  const { data: signed, error: signError } = await admin.storage
    .from(document.storage_bucket)
    .createSignedUrl(document.storage_path, SIGNED_URL_TTL_SECONDS, {
      download: document.original_filename,
    });

  if (signError || !signed?.signedUrl) {
    console.error("[api] Signature du document public impossible.");
    return errorResponse(404, "Document introuvable.");
  }

  return NextResponse.redirect(signed.signedUrl, {
    status: 302,
    headers: { "Cache-Control": "no-store" },
  });
}
