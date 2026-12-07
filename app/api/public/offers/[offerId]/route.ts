import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
} from "@/lib/api/http";
import { createSupabasePublicClient } from "@/lib/supabase/public";

type Params = { params: Promise<{ offerId: string }> };

/**
 * GET /api/public/offers/{offerId}
 * Détail public d'une offre publiée et ouverte (404 sinon : un
 * brouillon, une offre non ouverte ou close n'est pas distinguable
 * d'une offre inexistante). Aucune authentification requise.
 */
export async function GET(_request: Request, { params }: Params) {
  const { offerId } = await params;

  if (!isUuid(offerId)) {
    return errorResponse(400, "Identifiant d'offre invalide.");
  }

  const supabase = createSupabasePublicClient();

  const { data, error } = await supabase.rpc("get_public_offer", {
    p_offer_id: offerId,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  if (!data) {
    return errorResponse(404, "Offre introuvable.");
  }

  return jsonResponse({ offer: data });
}
