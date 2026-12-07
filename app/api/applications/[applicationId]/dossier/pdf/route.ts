import { requireSession } from "@/lib/api/admin-session";
import { recordAccessEvent } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
} from "@/lib/api/http";
import { buildDossierPdf, type DossierPiece } from "@/lib/pdf/dossier";

type Params = { params: Promise<{ applicationId: string }> };

type PieceRow = {
  item_no: number;
  name: string;
  is_required: boolean;
  document_id: string | null;
  storage_bucket: string | null;
  storage_path: string | null;
  original_filename: string | null;
  mime_type: string | null;
  file_size_bytes: number | string | null;
};

/**
 * GET /api/applications/{applicationId}/dossier/pdf
 *
 * Dossier PDF consolidé d'une candidature SOUMISE : informations figées,
 * index des pièces, pièces intégrables (PDF, JPEG, PNG vérifiés par
 * signature binaire). Les autres pièces restent des fichiers séparés,
 * référencés dans l'index (route .../documents/{documentId}/download).
 *
 * Autorisation : lecture de la candidature, des réponses et des fichiers
 * Storage avec la session de l'appelant (RLS) ; sans droit, 404. Aucune
 * donnée interne (observations, évaluations, décisions) n'est lue.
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

  const { supabase } = session;

  const auditFailure = await recordAccessEvent(
    supabase,
    request,
    "dossier_downloaded",
    applicationId,
  );

  if (auditFailure) {
    return auditFailure;
  }

  const { data: application, error: applicationError } = await supabase
    .from("applications")
    .select(
      "id, status, submitted_at, candidate_snapshot, offer_snapshot, form_fields_snapshot",
    )
    .eq("id", applicationId)
    .maybeSingle();

  if (applicationError) {
    return databaseErrorResponse(applicationError);
  }

  if (!application) {
    return errorResponse(404, "Candidature introuvable.");
  }

  if (application.status === "draft" || !application.submitted_at) {
    return errorResponse(
      409,
      "Le dossier PDF n'est disponible qu'après la soumission.",
    );
  }

  const [receiptResult, answersResult, piecesResult] = await Promise.all([
    supabase
      .from("application_receipts")
      .select("reference")
      .eq("application_id", applicationId)
      .maybeSingle(),
    supabase
      .from("application_answers")
      .select("field_key, answer")
      .eq("application_id", applicationId),
    supabase.rpc("get_application_dossier_documents", {
      p_application_id: applicationId,
    }),
  ]);

  for (const result of [receiptResult, answersResult, piecesResult]) {
    if (result.error) {
      return databaseErrorResponse(result.error);
    }
  }

  const rows = (piecesResult.data ?? []) as PieceRow[];
  const storageByItem = new Map<number, { bucket: string; path: string }>();

  const pieces: DossierPiece[] = rows.map((row) => {
    if (row.document_id && row.storage_bucket && row.storage_path) {
      storageByItem.set(row.item_no, {
        bucket: row.storage_bucket,
        path: row.storage_path,
      });
    }

    return {
      item_no: row.item_no,
      name: row.name,
      is_required: row.is_required,
      file:
        row.document_id && row.original_filename && row.mime_type
          ? {
              original_filename: row.original_filename,
              mime_type: row.mime_type,
              file_size_bytes: Number(row.file_size_bytes ?? 0),
            }
          : null,
    };
  });

  const answers = new Map<string, unknown>(
    (answersResult.data ?? []).map((row) => [row.field_key, row.answer]),
  );

  const { pdf, separateCount } = await buildDossierPdf({
    receiptReference: receiptResult.data?.reference ?? null,
    submittedAt: application.submitted_at,
    candidate: application.candidate_snapshot ?? {},
    offer: application.offer_snapshot ?? {},
    fields: Array.isArray(application.form_fields_snapshot)
      ? application.form_fields_snapshot
      : [],
    answers,
    pieces,
    loadFile: async (piece) => {
      const location = storageByItem.get(piece.item_no);

      if (!location) {
        return null;
      }

      const { data, error } = await supabase.storage
        .from(location.bucket)
        .download(location.path);

      if (error || !data) {
        return null;
      }

      return new Uint8Array(await data.arrayBuffer());
    },
  });

  const filename = `dossier-${receiptResult.data?.reference ?? applicationId}.pdf`;

  return new Response(Buffer.from(pdf), {
    status: 200,
    headers: {
      "Content-Type": "application/pdf",
      "Content-Disposition": `attachment; filename="${filename}"`,
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "X-Separate-Documents": String(separateCount),
    },
  });
}
