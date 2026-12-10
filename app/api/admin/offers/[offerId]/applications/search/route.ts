import { requireSession } from "@/lib/api/admin-session";
import { parseSearchBody } from "@/lib/api/application-search";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

type SearchRow = {
  application_id: string;
  status: string;
  submitted_at: string;
  candidate_first_name: string | null;
  candidate_last_name: string | null;
  matches_filter: boolean;
  criteria_results: unknown;
  total_count: number;
};

/**
 * POST /api/admin/offers/{offerId}/applications/search
 *
 * Corps (tous les champs sont facultatifs) :
 * {
 *   "filter_id": uuid,                  // filtre enregistré, exclusif avec « criteria »
 *   "criteria": [{ "field_key", "operator", "value" }],
 *   "match_mode": "all" | "any",
 *   "scope": "matching" | "non_matching" | "all",
 *   "statuses": ["under_review", ...],
 *   "search": "texte",
 *   "sort_field": "submitted_at" | "status" | "last_name" | "first_name" | "field:<clé>",
 *   "sort_direction": "asc" | "desc",
 *   "limit": 1..100, "offset": >= 0
 * }
 *
 * Aide à l'instruction uniquement : cette route ne modifie aucun statut et
 * ne prend aucune décision. Les dossiers retournés sont ceux que l'appelant
 * a le droit de consulter (RLS), les validations sont faites en base.
 */
export async function POST(
  request: Request,
  { params }: { params: Promise<{ offerId: string }> },
) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId } = await params;

  if (!isUuid(offerId)) {
    return errorResponse(400, "Identifiant d'offre invalide.");
  }

  const body = (await readJsonObject(request)) ?? {};

  const parsed = parseSearchBody(offerId, body, { limit: 25 });

  if (!parsed.ok) {
    return parsed.response;
  }

  const { limit, offset } = parsed;

  const { data, error } = await session.supabase.rpc("search_applications", {
    ...parsed.params,
    p_limit: limit,
    p_offset: offset,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  const rows = (data ?? []) as SearchRow[];

  return jsonResponse({
    items: rows.map((row) => ({
      application_id: row.application_id,
      status: row.status,
      submitted_at: row.submitted_at,
      candidate_first_name: row.candidate_first_name,
      candidate_last_name: row.candidate_last_name,
      matches_filter: row.matches_filter,
      criteria_results: row.criteria_results,
    })),
    total: rows.length > 0 ? Number(rows[0].total_count) : 0,
    limit,
    offset,
    notice:
      "Résultat d'aide à l'instruction : il ne constitue pas une décision et ne modifie aucun statut.",
  });
}
