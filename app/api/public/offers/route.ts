import {
  databaseErrorResponse,
  errorResponse,
  jsonResponse,
  parseBoundedInteger,
} from "@/lib/api/http";
import { createSupabasePublicClient } from "@/lib/supabase/public";

type PublicOfferRow = {
  total_count: number | string;
} & Record<string, unknown>;

/**
 * GET /api/public/offers?q=&location=&limit=&offset=
 * Liste publique des offres publiées et actuellement ouvertes.
 * Aucune authentification requise.
 */
export async function GET(request: Request) {
  const { searchParams } = new URL(request.url);

  const limit = parseBoundedInteger(searchParams.get("limit"), {
    defaultValue: 20,
    min: 1,
    max: 50,
  });
  const offset = parseBoundedInteger(searchParams.get("offset"), {
    defaultValue: 0,
    min: 0,
    max: 100000,
  });

  if (limit === null || offset === null) {
    return errorResponse(400, "Paramètres de pagination invalides.");
  }

  const search = searchParams.get("q");
  const location = searchParams.get("location");

  if ((search?.length ?? 0) > 100 || (location?.length ?? 0) > 100) {
    return errorResponse(400, "Critère de recherche trop long.");
  }

  const supabase = createSupabasePublicClient();

  const { data, error } = await supabase.rpc("list_public_offers", {
    p_search: search,
    p_location: location,
    p_limit: limit,
    p_offset: offset,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  const rows = (data ?? []) as PublicOfferRow[];
  const total = rows.length > 0 ? Number(rows[0].total_count) : 0;
  const items = rows.map((row) => {
    const { total_count: _ignored, ...item } = row;
    void _ignored;
    return item;
  });

  return jsonResponse({ items, total, limit, offset });
}
