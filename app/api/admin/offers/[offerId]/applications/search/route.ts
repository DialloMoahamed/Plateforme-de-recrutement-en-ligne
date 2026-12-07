import { requireSession } from "@/lib/api/admin-session";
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

function optionalString(value: unknown): string | null | undefined {
  if (value === undefined || value === null) {
    return null;
  }

  return typeof value === "string" ? value : undefined;
}

function optionalInteger(value: unknown, fallback: number): number | undefined {
  if (value === undefined || value === null) {
    return fallback;
  }

  return typeof value === "number" && Number.isInteger(value)
    ? value
    : undefined;
}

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

  if (body.filter_id !== undefined && body.filter_id !== null && !isUuid(body.filter_id)) {
    return errorResponse(400, "Le champ « filter_id » doit être un UUID.");
  }

  if (
    body.criteria !== undefined &&
    body.criteria !== null &&
    !Array.isArray(body.criteria)
  ) {
    return errorResponse(400, "Le champ « criteria » doit être une liste.");
  }

  if (
    body.statuses !== undefined &&
    body.statuses !== null &&
    (!Array.isArray(body.statuses) ||
      body.statuses.some((status) => typeof status !== "string"))
  ) {
    return errorResponse(400, "Le champ « statuses » doit être une liste de textes.");
  }

  const matchMode = optionalString(body.match_mode);
  const scope = optionalString(body.scope);
  const search = optionalString(body.search);
  const sortField = optionalString(body.sort_field);
  const sortDirection = optionalString(body.sort_direction);
  const limit = optionalInteger(body.limit, 25);
  const offset = optionalInteger(body.offset, 0);

  if (
    matchMode === undefined ||
    scope === undefined ||
    search === undefined ||
    sortField === undefined ||
    sortDirection === undefined ||
    limit === undefined ||
    offset === undefined
  ) {
    return errorResponse(400, "Un paramètre de recherche a un type invalide.");
  }

  const { data, error } = await session.supabase.rpc("search_applications", {
    p_offer_id: offerId,
    p_filter_id: body.filter_id ?? null,
    p_criteria: body.criteria ?? null,
    p_match_mode: matchMode ?? "all",
    p_scope: scope ?? "matching",
    p_statuses: body.statuses ?? null,
    p_search: search,
    p_sort_field: sortField ?? "submitted_at",
    p_sort_direction: sortDirection ?? "desc",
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
