import { errorResponse, isUuid } from "./http";

export type SearchParameters = {
  p_offer_id: string;
  p_filter_id: string | null;
  p_criteria: unknown[] | null;
  p_match_mode: string;
  p_scope: string;
  p_statuses: string[] | null;
  p_search: string | null;
  p_sort_field: string;
  p_sort_direction: string;
};

type ParseResult =
  | { ok: true; params: SearchParameters; limit: number; offset: number }
  | { ok: false; response: Response };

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
 * Validation commune de la recherche de candidatures (route de recherche
 * et route d'export) : mêmes paramètres, mêmes contrôles. Les valeurs
 * sont ensuite validées de nouveau par la fonction SQL.
 */
export function parseSearchBody(
  offerId: string,
  body: Record<string, unknown>,
  defaults: { limit: number },
): ParseResult {
  const fail = (message: string): ParseResult => ({
    ok: false,
    response: errorResponse(400, message),
  });

  if (body.filter_id !== undefined && body.filter_id !== null && !isUuid(body.filter_id)) {
    return fail("Le champ « filter_id » doit être un UUID.");
  }

  if (body.criteria !== undefined && body.criteria !== null && !Array.isArray(body.criteria)) {
    return fail("Le champ « criteria » doit être une liste.");
  }

  if (
    body.statuses !== undefined &&
    body.statuses !== null &&
    (!Array.isArray(body.statuses) ||
      body.statuses.some((status) => typeof status !== "string"))
  ) {
    return fail("Le champ « statuses » doit être une liste de textes.");
  }

  const matchMode = optionalString(body.match_mode);
  const scope = optionalString(body.scope);
  const search = optionalString(body.search);
  const sortField = optionalString(body.sort_field);
  const sortDirection = optionalString(body.sort_direction);
  const limit = optionalInteger(body.limit, defaults.limit);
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
    return fail("Un paramètre de recherche a un type invalide.");
  }

  return {
    ok: true,
    limit,
    offset,
    params: {
      p_offer_id: offerId,
      p_filter_id: (body.filter_id as string | null | undefined) ?? null,
      p_criteria: (body.criteria as unknown[] | null | undefined) ?? null,
      p_match_mode: matchMode ?? "all",
      p_scope: scope ?? "matching",
      p_statuses: (body.statuses as string[] | null | undefined) ?? null,
      p_search: search,
      p_sort_field: sortField ?? "submitted_at",
      p_sort_direction: sortDirection ?? "desc",
    },
  };
}
