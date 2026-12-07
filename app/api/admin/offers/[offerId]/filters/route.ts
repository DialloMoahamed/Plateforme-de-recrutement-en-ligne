import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

type Params = { params: Promise<{ offerId: string }> };

/**
 * GET /api/admin/offers/{offerId}/filters
 * Liste les filtres enregistrés de l'offre visibles par l'appelant (RLS).
 */
export async function GET(_request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId } = await params;

  if (!isUuid(offerId)) {
    return errorResponse(400, "Identifiant d'offre invalide.");
  }

  const { data, error } = await session.supabase
    .from("offer_application_filters")
    .select("id, offer_id, name, match_mode, criteria, created_at, updated_at")
    .eq("offer_id", offerId)
    .order("name", { ascending: true })
    .limit(100);

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ items: data ?? [] });
}

/**
 * POST /api/admin/offers/{offerId}/filters
 * Corps : { "name": string, "match_mode"?: "all" | "any", "criteria": [...] }
 * Crée un filtre enregistré. Permission : offers.manage.
 */
export async function POST(request: Request, { params }: Params) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId } = await params;

  if (!isUuid(offerId)) {
    return errorResponse(400, "Identifiant d'offre invalide.");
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

  const { data, error } = await session.supabase.rpc(
    "admin_save_offer_filter",
    {
      p_offer_id: offerId,
      p_name: body.name,
      p_match_mode: body.match_mode ?? "all",
      p_criteria: body.criteria,
      p_filter_id: null,
    },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ filter_id: data }, 201);
}
