import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

type Params = { params: Promise<{ offerId: string; filterId: string }> };

/**
 * PUT /api/admin/offers/{offerId}/filters/{filterId}
 * Corps : { "name": string, "match_mode"?: "all" | "any", "criteria": [...] }
 * Remplace un filtre enregistré. Permission : offers.manage.
 */
export async function PUT(request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId, filterId } = await params;

  if (!isUuid(offerId) || !isUuid(filterId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  const body = await readJsonObject(request);

  if (
    !body ||
    typeof body.name !== "string" ||
    !Array.isArray(body.criteria) ||
    (body.match_mode !== undefined && typeof body.match_mode !== "string")
  ) {
    return errorResponse(
      400,
      "Les champs « name » (texte) et « criteria » (liste) sont obligatoires.",
    );
  }

  const { error } = await session.supabase.rpc("admin_save_offer_filter", {
    p_offer_id: offerId,
    p_name: body.name,
    p_match_mode: body.match_mode ?? "all",
    p_criteria: body.criteria,
    p_filter_id: filterId,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ success: true });
}

/**
 * DELETE /api/admin/offers/{offerId}/filters/{filterId}
 * Supprime un filtre enregistré. Permission : offers.manage.
 */
export async function DELETE(_request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId, filterId } = await params;

  if (!isUuid(offerId) || !isUuid(filterId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  const { error } = await session.supabase.rpc("admin_delete_offer_filter", {
    p_filter_id: filterId,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ success: true });
}
