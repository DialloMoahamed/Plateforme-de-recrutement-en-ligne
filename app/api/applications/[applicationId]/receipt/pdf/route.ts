import { requireSession } from "@/lib/api/admin-session";
import { recordAccessEvent } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
} from "@/lib/api/http";
import { buildReceiptPdf } from "@/lib/pdf/receipt";

type Params = { params: Promise<{ applicationId: string }> };

/**
 * GET /api/applications/{applicationId}/receipt/pdf
 * PDF du reçu, généré à la demande depuis le contenu figé. Autorisation :
 * la lecture du reçu passe par la RLS de l'appelant ; sans droit, 404.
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

  const pdf = await buildReceiptPdf(data);

  return new Response(Buffer.from(pdf), {
    status: 200,
    headers: {
      "Content-Type": "application/pdf",
      "Content-Disposition": `attachment; filename="${data.reference}.pdf"`,
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
