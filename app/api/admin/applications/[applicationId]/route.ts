import { requireSession } from "@/lib/api/admin-session";
import { requestContext } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
} from "@/lib/api/http";

type Params = { params: Promise<{ applicationId: string }> };

/**
 * GET /api/admin/applications/{applicationId}
 *
 * Fiche de consultation d'un dossier soumis : copies figées du candidat
 * et de l'offre, réponses, pièces (avec résultat du contrôle de contenu),
 * historique des statuts. Réservée au personnel habilité (accès global ou
 * dossier affecté) ; la consultation est inscrite au journal AVANT la
 * lecture. Ne contient ni évaluation, ni note interne, ni décision, ni
 * chemin de stockage.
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

  const { data, error } = await session.supabase.rpc("get_application_detail", {
    p_application_id: applicationId,
    p_context: requestContext(request),
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  if (
    data !== null &&
    typeof data === "object" &&
    (data as Record<string, unknown>)["_access"] === "denied"
  ) {
    return errorResponse(
      403,
      "Vous n'êtes pas autorisé à consulter ce dossier.",
    );
  }

  return jsonResponse(data);
}
