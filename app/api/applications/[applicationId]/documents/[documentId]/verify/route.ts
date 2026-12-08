import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
} from "@/lib/api/http";
import {
  DocumentInspectionError,
  inspectApplicationDocument,
} from "@/lib/documents/inspection";
import { createSupabaseAdminClient } from "@/lib/supabase/admin";

type Params = {
  params: Promise<{ applicationId: string; documentId: string }>;
};

type StorageInfo = {
  application_id: string;
  candidate_id: string;
  application_status: string;
  storage_bucket: string;
  storage_path: string;
  original_filename: string;
  declared_mime_type: string;
  max_file_size_bytes: number | string;
  object_id: string | null;
  object_etag: string | null;
  object_size: number | string | null;
};

const UUID =
  "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const MAX_FILE_SIZE_BYTES = 10 * 1024 * 1024;

function validStoragePath(path: string, userId: string, applicationId: string) {
  const pattern = new RegExp(
    `^${userId}/${applicationId}/${UUID}\\.(?:pdf|jpe?g|png)$`,
    "i",
  );
  return pattern.test(path);
}

// Réponse 422 : le code (non sensible) permet à l'interface d'expliquer le
// refus au candidat sans exposer de détail technique.
function rejectedResponse(message: string, reason: string) {
  return jsonResponse({ error: message, reason }, 422);
}

async function recordRejected(
  admin: ReturnType<typeof createSupabaseAdminClient>,
  documentId: string,
  reason: string,
) {
  const { error } = await admin.rpc("record_document_verification", {
    p_document_id: documentId,
    p_status: "rejected",
    p_content_sha256: null,
    p_object_id: null,
    p_object_etag: null,
    p_detail: { scanner: "structural-v1", reason },
  });
  return error;
}

/**
 * POST /api/applications/{applicationId}/documents/{documentId}/verify
 *
 * Vérifie une pièce déjà déposée dans le stockage privé. Le navigateur ne
 * transmet jamais les octets ni le résultat de contrôle : le serveur relit
 * l'objet avec service_role, inspecte son contenu, calcule son SHA-256 et
 * enregistre le résultat en base.
 */
export async function POST(_request: Request, { params }: Params) {
  const session = await requireSession();
  if (!session.ok) return session.response;

  const { applicationId, documentId } = await params;
  if (!isUuid(applicationId) || !isUuid(documentId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  // La lecture sous la session de l'appelant applique les politiques RLS.
  // Le client service_role n'est utilisé qu'après cette vérification.
  const { data: accessibleDocument, error: accessError } = await session.supabase
    .from("application_documents")
    .select("id")
    .eq("id", documentId)
    .eq("application_id", applicationId)
    .maybeSingle();

  if (accessError) return databaseErrorResponse(accessError);
  if (!accessibleDocument) return errorResponse(404, "Document introuvable.");

  const admin = createSupabaseAdminClient();
  const { data: storageInfoRows, error: infoError } = await admin.rpc(
    "get_document_storage_info",
    { p_document_id: documentId },
  );

  if (infoError) {
    console.error("[document-verification] Storage metadata lookup failed:", infoError.code);
    return errorResponse(500, "Impossible de vérifier le document pour le moment.");
  }

  const rows = (storageInfoRows ?? []) as unknown as StorageInfo[];
  const info = rows[0];
  if (!info || info.application_id !== applicationId) {
    return errorResponse(404, "Document introuvable.");
  }

  // Cette route est réservée au propriétaire candidat du brouillon.
  if (info.candidate_id !== session.userId) {
    return errorResponse(404, "Document introuvable.");
  }

  if (info.application_status !== "draft") {
    return errorResponse(409, "Le dossier n'est plus modifiable.");
  }

  if (
    info.storage_bucket !== "candidate-applications" ||
    typeof info.storage_path !== "string" ||
    !validStoragePath(info.storage_path, session.userId, applicationId)
  ) {
    return errorResponse(409, "Le chemin du document n'est pas conforme.");
  }

  if (!info.object_id) {
    return errorResponse(404, "Fichier introuvable dans le stockage.");
  }

  // Fichier déjà vérifié et inchangé (même objet, même ETag) : inutile de
  // le télécharger et de l'analyser à nouveau. Cela borne aussi le coût
  // d'appels répétés sur un même document.
  const { data: previous } = await session.supabase
    .from("application_document_checks")
    .select("status, storage_object_id, storage_etag, content_sha256")
    .eq("document_id", documentId)
    .maybeSingle();

  if (
    previous?.status === "verified" &&
    previous.storage_object_id === info.object_id &&
    previous.storage_etag === info.object_etag
  ) {
    return jsonResponse({
      status: "verified",
      already_verified: true,
      file_size_bytes: Number(info.object_size),
    });
  }

  const maxSize = Math.min(
    Number(info.max_file_size_bytes) || MAX_FILE_SIZE_BYTES,
    MAX_FILE_SIZE_BYTES,
  );
  const metadataSize = Number(info.object_size);

  if (!Number.isSafeInteger(metadataSize) || metadataSize <= 0) {
    const rejected = await recordRejected(admin, documentId, "invalid_storage_size");
    if (rejected) {
      console.error("[document-verification] Rejection could not be recorded:", rejected.code);
      return errorResponse(500, "Impossible d'enregistrer le contrôle du document.");
    }
    return rejectedResponse("Les métadonnées du fichier sont invalides.", "invalid_storage_size");
  }

  if (metadataSize > maxSize) {
    const rejected = await recordRejected(admin, documentId, "file_too_large");
    if (rejected) {
      console.error("[document-verification] Rejection could not be recorded:", rejected.code);
      return errorResponse(500, "Impossible d'enregistrer le contrôle du document.");
    }
    return rejectedResponse("Le fichier dépasse la taille maximale autorisée.", "file_too_large");
  }

  if (!info.object_etag) {
    const rejected = await recordRejected(admin, documentId, "storage_etag_missing");
    if (rejected) {
      console.error("[document-verification] Rejection could not be recorded:", rejected.code);
      return errorResponse(500, "Impossible d'enregistrer le contrôle du document.");
    }
    return rejectedResponse("Le stockage ne fournit pas les éléments nécessaires à la vérification.", "storage_etag_missing");
  }

  const { data: blob, error: downloadError } = await admin.storage
    .from(info.storage_bucket)
    .download(info.storage_path);

  if (downloadError || !blob) {
    console.error("[document-verification] Storage download failed:", downloadError?.message ?? "empty response");
    return errorResponse(503, "Le document ne peut pas être lu pour le moment.");
  }

  let bytes: Buffer;
  try {
    bytes = Buffer.from(await blob.arrayBuffer());
  } catch {
    return errorResponse(503, "Le document ne peut pas être lu pour le moment.");
  }

  if (bytes.length !== metadataSize || bytes.length > maxSize) {
    const rejected = await recordRejected(admin, documentId, "storage_size_mismatch");
    if (rejected) {
      console.error("[document-verification] Rejection could not be recorded:", rejected.code);
      return errorResponse(500, "Impossible d'enregistrer le contrôle du document.");
    }
    return rejectedResponse("Le contenu du fichier ne correspond pas à ses métadonnées.", "storage_size_mismatch");
  }

  let inspection;
  try {
    inspection = await inspectApplicationDocument({
      bytes,
      originalFilename: info.original_filename,
      declaredMimeType: info.declared_mime_type,
      maxFileSizeBytes: maxSize,
    });
  } catch (error) {
    if (!(error instanceof DocumentInspectionError)) {
      console.error("[document-verification] Unexpected inspection failure:", error);
      return errorResponse(500, "Une erreur est survenue pendant le contrôle du document.");
    }

    const rejected = await recordRejected(admin, documentId, error.reason);
    if (rejected) {
      console.error("[document-verification] Rejection could not be recorded:", rejected.code);
      return errorResponse(500, "Impossible d'enregistrer le contrôle du document.");
    }

    return rejectedResponse("Le document a été refusé par les contrôles de sécurité.", error.reason);
  }

  const { error: recordError } = await admin.rpc("record_document_verification", {
    p_document_id: documentId,
    p_status: "verified",
    p_content_sha256: inspection.sha256,
    p_object_id: info.object_id,
    p_object_etag: info.object_etag,
    p_detail: {
      scanner: "structural-v1",
      detected_mime_type: inspection.mimeType,
      size_bytes: inspection.sizeBytes,
    },
  });

  if (recordError) {
    console.error("[document-verification] Result could not be recorded:", recordError.code);
    return errorResponse(409, "Le fichier a changé ou le dossier n'est plus vérifiable. Recommencez le contrôle.");
  }

  return jsonResponse({
    status: "verified",
    mime_type: inspection.mimeType,
    file_size_bytes: inspection.sizeBytes,
  });
}
