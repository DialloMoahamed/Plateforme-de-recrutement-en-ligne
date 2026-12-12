// Module C : validation des corps de requête, correspondance des refus avec
// les statuts HTTP et formatage des résultats d'évaluation.
//
// Ce fichier est volontairement sans dépendance serveur (ni « server-only »,
// ni next/server) : il est testé par `npm run test:unit`.
//
// RÈGLES MÉTIER : elles ne sont PAS dupliquées ici. La fenêtre d'évaluation
// (statuts éligibles), les bornes des notes, les droits et l'anti
// auto-évaluation sont portés par PostgreSQL (private.evaluation_open_statuses,
// triggers, RLS, fonctions SECURITY DEFINER). Ce fichier ne fait que valider
// la forme des demandes et traduire les réponses.
//
// Le module C ne change jamais un statut et n'enregistre aucune décision.

import type {
  DbError,
  HandlerResult,
  RpcClient,
} from "../applications/status.ts";

export type { DbError, HandlerResult, RpcClient };

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export const MAX_SCORES_PER_REQUEST = 100;
export const MAX_SCORE_COMMENT_LENGTH = 2000;
export const MAX_OVERALL_COMMENT_LENGTH = 4000;
export const MAX_OBSERVATION_LENGTH = 4000;
export const MAX_CRITERION_POINTS = 10000;

export function isUuidString(value: unknown): value is string {
  return typeof value === "string" && UUID_PATTERN.test(value);
}

type Parsed<T> = { ok: true; value: T } | { ok: false; message: string };

function unknownKey(
  body: Record<string, unknown>,
  allowed: readonly string[],
): string | null {
  for (const key of Object.keys(body)) {
    if (!allowed.includes(key)) {
      return key;
    }
  }
  return null;
}

function readRequestId(
  body: Record<string, unknown>,
  headerRequestId: string | null | undefined,
): Parsed<string | null> {
  const raw = body["request_id"] ?? headerRequestId ?? null;

  if (raw === null) {
    return { ok: true, value: null };
  }

  if (typeof raw !== "string" || !UUID_PATTERN.test(raw)) {
    return {
      ok: false,
      message: "request_id (ou Idempotency-Key) doit être un UUID.",
    };
  }

  return { ok: true, value: raw.toLowerCase() };
}

function readExpectedRevision(
  body: Record<string, unknown>,
): Parsed<number | null> {
  const raw = body["expected_revision"];

  if (raw === undefined || raw === null) {
    return { ok: true, value: null };
  }

  if (typeof raw !== "number" || !Number.isInteger(raw) || raw < 1) {
    return {
      ok: false,
      message: "expected_revision doit être un entier supérieur ou égal à 1.",
    };
  }

  return { ok: true, value: raw };
}

// ------------------------------------------------------------------
// Saisie d'une évaluation
// ------------------------------------------------------------------

export type ScoreInput = {
  criterion_id: string;
  score: number;
  comment?: string | null;
};

export type SaveEvaluationInput = {
  scores: ScoreInput[];
  overallComment: string | null;
  submit: boolean;
  expectedRevision: number | null;
  requestId: string | null;
};

/**
 * Corps : { scores: [{criterion_id, score, comment?}], overall_comment?,
 *           submit?, expected_revision?, request_id? }
 * Champs inconnus refusés. Les bornes des notes sont contrôlées par la base
 * (grille figée de la candidature) : seule la forme est vérifiée ici.
 */
export function parseSaveEvaluationBody(
  body: Record<string, unknown> | null,
  options: { headerRequestId?: string | null } = {},
): Parsed<SaveEvaluationInput> {
  if (body === null) {
    return { ok: false, message: "Corps de requête JSON invalide." };
  }

  const bad = unknownKey(body, [
    "scores",
    "overall_comment",
    "submit",
    "expected_revision",
    "request_id",
  ]);
  if (bad) {
    return { ok: false, message: `Champ non reconnu : ${bad}.` };
  }

  const rawScores = body["scores"] ?? [];

  if (!Array.isArray(rawScores)) {
    return { ok: false, message: "Le champ scores doit être une liste." };
  }

  if (rawScores.length > MAX_SCORES_PER_REQUEST) {
    return {
      ok: false,
      message: `Trop de notes dans une même demande (${MAX_SCORES_PER_REQUEST} au plus).`,
    };
  }

  const scores: ScoreInput[] = [];
  const seen = new Set<string>();

  for (const item of rawScores) {
    if (item === null || typeof item !== "object" || Array.isArray(item)) {
      return { ok: false, message: "Chaque note doit être un objet." };
    }

    const entry = item as Record<string, unknown>;
    const badEntry = unknownKey(entry, ["criterion_id", "score", "comment"]);
    if (badEntry) {
      return {
        ok: false,
        message: `Champ non reconnu dans une note : ${badEntry}.`,
      };
    }

    if (!isUuidString(entry["criterion_id"])) {
      return { ok: false, message: "Identifiant de critère invalide." };
    }

    const criterionId = entry["criterion_id"].toLowerCase();

    if (seen.has(criterionId)) {
      return {
        ok: false,
        message: "Un critère ne peut être noté qu'une fois par demande.",
      };
    }
    seen.add(criterionId);

    const score = entry["score"];
    if (typeof score !== "number" || !Number.isFinite(score)) {
      return {
        ok: false,
        message: "La note de chaque critère doit être un nombre.",
      };
    }

    const parsed: ScoreInput = { criterion_id: criterionId, score };

    if ("comment" in entry) {
      const comment = entry["comment"];
      if (comment !== null && typeof comment !== "string") {
        return {
          ok: false,
          message: "L'appréciation d'un critère doit être du texte.",
        };
      }
      if (typeof comment === "string" && comment.length > MAX_SCORE_COMMENT_LENGTH) {
        return {
          ok: false,
          message: `L'appréciation d'un critère ne peut dépasser ${MAX_SCORE_COMMENT_LENGTH} caractères.`,
        };
      }
      parsed.comment = comment;
    }

    scores.push(parsed);
  }

  let overallComment: string | null = null;
  if (body["overall_comment"] !== undefined && body["overall_comment"] !== null) {
    if (typeof body["overall_comment"] !== "string") {
      return { ok: false, message: "overall_comment doit être du texte." };
    }
    if (body["overall_comment"].length > MAX_OVERALL_COMMENT_LENGTH) {
      return {
        ok: false,
        message: `L'appréciation générale ne peut dépasser ${MAX_OVERALL_COMMENT_LENGTH} caractères.`,
      };
    }
    overallComment = body["overall_comment"];
  }

  const submitRaw = body["submit"];
  if (submitRaw !== undefined && typeof submitRaw !== "boolean") {
    return { ok: false, message: "Le champ submit doit être un booléen." };
  }

  const expected = readExpectedRevision(body);
  if (!expected.ok) return expected;

  const requestId = readRequestId(body, options.headerRequestId);
  if (!requestId.ok) return requestId;

  return {
    ok: true,
    value: {
      scores,
      overallComment,
      submit: submitRaw === true,
      expectedRevision: expected.value,
      requestId: requestId.value,
    },
  };
}

export type ReopenInput = {
  expectedRevision: number | null;
  requestId: string | null;
};

/** Corps de la réouverture : { expected_revision?, request_id? }. */
export function parseReopenBody(
  body: Record<string, unknown> | null,
  options: { headerRequestId?: string | null } = {},
): Parsed<ReopenInput> {
  if (body === null) {
    return { ok: false, message: "Corps de requête JSON invalide." };
  }

  const bad = unknownKey(body, ["expected_revision", "request_id"]);
  if (bad) {
    return { ok: false, message: `Champ non reconnu : ${bad}.` };
  }

  const expected = readExpectedRevision(body);
  if (!expected.ok) return expected;

  const requestId = readRequestId(body, options.headerRequestId);
  if (!requestId.ok) return requestId;

  return {
    ok: true,
    value: { expectedRevision: expected.value, requestId: requestId.value },
  };
}

// ------------------------------------------------------------------
// Grille d'évaluation
// ------------------------------------------------------------------

const CRITERION_KEYS = [
  "criterion_key",
  "title",
  "description",
  "max_points",
  "display_order",
  "is_active",
] as const;

const CRITERION_KEY_PATTERN = /^[a-z0-9][a-z0-9_-]{0,59}$/;

/**
 * Valide le corps de création (mode "create") ou de modification
 * (mode "update") d'un critère. En modification, criterion_key est refusée
 * (clé immuable) et au moins un champ est requis.
 */
export function parseCriterionBody(
  body: Record<string, unknown> | null,
  mode: "create" | "update",
): Parsed<Record<string, unknown>> {
  if (body === null) {
    return { ok: false, message: "Corps de requête JSON invalide." };
  }

  const bad = unknownKey(body, CRITERION_KEYS);
  if (bad) {
    return { ok: false, message: `Champ non reconnu : ${bad}.` };
  }

  const data: Record<string, unknown> = {};

  if (mode === "create") {
    for (const field of ["criterion_key", "title", "max_points"]) {
      if (body[field] === undefined) {
        return { ok: false, message: `Le champ ${field} est obligatoire.` };
      }
    }
  } else if (body["criterion_key"] !== undefined) {
    return {
      ok: false,
      message: "La clé d'un critère ne peut pas être modifiée.",
    };
  } else if (Object.keys(body).length === 0) {
    return { ok: false, message: "Aucun champ à modifier." };
  }

  if (body["criterion_key"] !== undefined) {
    if (
      typeof body["criterion_key"] !== "string" ||
      !CRITERION_KEY_PATTERN.test(body["criterion_key"])
    ) {
      return {
        ok: false,
        message:
          "criterion_key : minuscules, chiffres, « _ » et « - », 60 caractères au plus.",
      };
    }
    data["criterion_key"] = body["criterion_key"];
  }

  if (body["title"] !== undefined) {
    if (
      typeof body["title"] !== "string" ||
      body["title"].trim().length < 1 ||
      body["title"].trim().length > 200
    ) {
      return { ok: false, message: "title doit comporter de 1 à 200 caractères." };
    }
    data["title"] = body["title"].trim();
  }

  if (body["description"] !== undefined) {
    if (body["description"] !== null && typeof body["description"] !== "string") {
      return { ok: false, message: "description doit être du texte." };
    }
    if (typeof body["description"] === "string" && body["description"].length > 2000) {
      return { ok: false, message: "description : 2000 caractères au plus." };
    }
    data["description"] = body["description"];
  }

  if (body["max_points"] !== undefined) {
    const points = body["max_points"];
    if (
      typeof points !== "number" ||
      !Number.isFinite(points) ||
      points <= 0 ||
      points > MAX_CRITERION_POINTS ||
      Math.round(points * 100) / 100 !== points
    ) {
      return {
        ok: false,
        message: `max_points doit être un nombre positif de ${MAX_CRITERION_POINTS} au plus, avec deux décimales au plus.`,
      };
    }
    data["max_points"] = points;
  }

  if (body["display_order"] !== undefined) {
    const order = body["display_order"];
    if (typeof order !== "number" || !Number.isInteger(order) || order < 0) {
      return {
        ok: false,
        message: "display_order doit être un entier positif ou nul.",
      };
    }
    data["display_order"] = order;
  }

  if (body["is_active"] !== undefined) {
    if (typeof body["is_active"] !== "boolean") {
      return { ok: false, message: "is_active doit être un booléen." };
    }
    data["is_active"] = body["is_active"];
  }

  return { ok: true, value: data };
}

// ------------------------------------------------------------------
// Observations internes
// ------------------------------------------------------------------

export type ObservationInput = { content: string; requestId: string | null };

export function parseObservationBody(
  body: Record<string, unknown> | null,
  options: { headerRequestId?: string | null } = {},
): Parsed<ObservationInput> {
  if (body === null) {
    return { ok: false, message: "Corps de requête JSON invalide." };
  }

  const bad = unknownKey(body, ["content", "request_id"]);
  if (bad) {
    return { ok: false, message: `Champ non reconnu : ${bad}.` };
  }

  const content = body["content"];
  if (
    typeof content !== "string" ||
    content.trim().length < 1 ||
    content.trim().length > MAX_OBSERVATION_LENGTH
  ) {
    return {
      ok: false,
      message: `content doit comporter de 1 à ${MAX_OBSERVATION_LENGTH} caractères.`,
    };
  }

  const requestId = readRequestId(body, options.headerRequestId);
  if (!requestId.ok) return requestId;

  return {
    ok: true,
    value: { content: content.trim(), requestId: requestId.value },
  };
}

// ------------------------------------------------------------------
// Pagination (paramètres d'URL)
// ------------------------------------------------------------------

export function parsePagination(
  params: URLSearchParams,
  defaults: { limit: number; maxLimit: number },
): Parsed<{ limit: number; offset: number }> {
  const read = (name: string, fallback: number, min: number, max: number) => {
    const raw = params.get(name);
    if (raw === null || raw === "") return fallback;
    if (!/^\d{1,9}$/.test(raw)) return null;
    const value = Number(raw);
    return value < min || value > max ? null : value;
  };

  const limit = read("limit", defaults.limit, 1, defaults.maxLimit);
  const offset = read("offset", 0, 0, 1_000_000);

  if (limit === null || offset === null) {
    return {
      ok: false,
      message: `Pagination invalide (limit de 1 à ${defaults.maxLimit}, offset positif).`,
    };
  }

  return { ok: true, value: { limit, offset } };
}

// ------------------------------------------------------------------
// Refus métier -> statut HTTP
// ------------------------------------------------------------------

/** Code de refus renvoyé par les fonctions SQL du module C -> statut HTTP. */
export const REFUSAL_HTTP_STATUS: Record<string, number> = {
  not_found: 404,
  evaluation_not_found: 404,
  forbidden: 403,
  own_application: 403,
  window_closed: 409,
  evaluation_submitted: 409,
  stale_revision: 409,
  request_id_conflict: 409,
  criteria_locked: 409,
  duplicate_key: 409,
  criterion_in_use: 409,
  unknown_criterion: 422,
  score_out_of_range: 422,
  incomplete: 422,
};

/**
 * Interprète la réponse d'une fonction SQL :
 *  - { _access: "denied" } -> 404 uniforme (aucune fuite d'existence) ;
 *  - { ok: false, code }   -> statut du refus (422 par défaut) ;
 *  - sinon                 -> 200 (y compris un rejeu : replayed = true).
 */
export function interpretResult(data: unknown): HandlerResult {
  const result = (data ?? {}) as Record<string, unknown>;

  if (result["_access"] === "denied") {
    return {
      kind: "response",
      status: 404,
      body: { error: "Ressource introuvable.", code: "not_found" },
    };
  }

  if (result["ok"] === false) {
    const code = typeof result["code"] === "string" ? result["code"] : "";
    return {
      kind: "response",
      status: REFUSAL_HTTP_STATUS[code] ?? 422,
      body: {
        error:
          typeof result["message"] === "string"
            ? result["message"]
            : "Opération refusée.",
        code,
      },
    };
  }

  return { kind: "response", status: 200, body: data };
}

async function call(
  client: RpcClient,
  fn: string,
  args: Record<string, unknown>,
): Promise<HandlerResult> {
  const { data, error } = await client.rpc(fn, args);

  if (error) {
    return { kind: "db_error", error };
  }

  return interpretResult(data);
}

// ------------------------------------------------------------------
// Exécution (une fonction par route ; l'autorisation est en base)
// ------------------------------------------------------------------

export function runSaveEvaluation(
  client: RpcClient,
  applicationId: string,
  input: SaveEvaluationInput,
  context: Record<string, unknown>,
) {
  return call(client, "save_evaluation", {
    p_application_id: applicationId,
    p_scores: input.scores,
    p_overall_comment: input.overallComment,
    p_submit: input.submit,
    p_expected_revision: input.expectedRevision,
    p_request_id: input.requestId,
    p_context: context,
  });
}

export function runReopenEvaluation(
  client: RpcClient,
  applicationId: string,
  input: ReopenInput,
  context: Record<string, unknown>,
) {
  return call(client, "reopen_evaluation", {
    p_application_id: applicationId,
    p_expected_revision: input.expectedRevision,
    p_request_id: input.requestId,
    p_context: context,
  });
}

export function runGetMyEvaluation(
  client: RpcClient,
  applicationId: string,
  context: Record<string, unknown>,
) {
  return call(client, "get_my_evaluation", {
    p_application_id: applicationId,
    p_context: context,
  });
}

export function runGetApplicationEvaluations(
  client: RpcClient,
  applicationId: string,
  context: Record<string, unknown>,
) {
  return call(client, "get_application_evaluations", {
    p_application_id: applicationId,
    p_context: context,
  });
}

export function runListRevisions(
  client: RpcClient,
  applicationId: string,
  context: Record<string, unknown>,
) {
  return call(client, "list_evaluation_revisions", {
    p_application_id: applicationId,
    p_context: context,
  });
}

export function runOfferResults(
  client: RpcClient,
  offerId: string,
  page: { limit: number; offset: number },
  context: Record<string, unknown>,
) {
  return call(client, "list_offer_evaluation_results", {
    p_offer_id: offerId,
    p_limit: page.limit,
    p_offset: page.offset,
    p_context: context,
  });
}

export function runListCriteria(
  client: RpcClient,
  offerId: string,
  context: Record<string, unknown>,
) {
  return call(client, "list_evaluation_criteria", {
    p_offer_id: offerId,
    p_context: context,
  });
}

export function runSaveCriterion(
  client: RpcClient,
  offerId: string,
  criterionId: string | null,
  data: Record<string, unknown>,
  context: Record<string, unknown>,
) {
  return call(client, "save_evaluation_criterion", {
    p_offer_id: offerId,
    p_criterion_id: criterionId,
    p_data: data,
    p_context: context,
  });
}

export function runDeleteCriterion(
  client: RpcClient,
  offerId: string,
  criterionId: string,
  context: Record<string, unknown>,
) {
  return call(client, "delete_evaluation_criterion", {
    p_offer_id: offerId,
    p_criterion_id: criterionId,
    p_context: context,
  });
}

export function runAddObservation(
  client: RpcClient,
  applicationId: string,
  input: ObservationInput,
  context: Record<string, unknown>,
) {
  return call(client, "add_application_observation", {
    p_application_id: applicationId,
    p_content: input.content,
    p_request_id: input.requestId,
    p_context: context,
  });
}

export function runListObservations(
  client: RpcClient,
  applicationId: string,
  page: { limit: number; offset: number },
  context: Record<string, unknown>,
) {
  return call(client, "list_application_observations", {
    p_application_id: applicationId,
    p_limit: page.limit,
    p_offset: page.offset,
    p_context: context,
  });
}

// ------------------------------------------------------------------
// Formatage des résultats
// ------------------------------------------------------------------

/** « 23 / 35 (65,71 %) » : total brut sur maximum, jamais présenté comme officiel. */
export function formatTotal(total: number, max: number): string {
  const fmt = (n: number) =>
    new Intl.NumberFormat("fr-FR", { maximumFractionDigits: 2 }).format(n);

  if (!(max > 0)) {
    return `${fmt(total)} / ${fmt(max)}`;
  }

  return `${fmt(total)} / ${fmt(max)} (${fmt((total / max) * 100)} %)`;
}

/** Écart entre le plus haut et le plus bas total (null si moins de deux évaluateurs). */
export function spreadOf(totals: readonly number[]): number | null {
  if (totals.length < 2) {
    return null;
  }

  return Math.round((Math.max(...totals) - Math.min(...totals)) * 100) / 100;
}

/**
 * Moyenne simple des totaux : agrégation PROVISOIRE (décision D04 ouverte),
 * calculée à la lecture, jamais stockée, jamais présentée comme officielle.
 */
export function provisionalMean(totals: readonly number[]): number | null {
  if (totals.length === 0) {
    return null;
  }

  const sum = totals.reduce((acc, value) => acc + value, 0);
  return Math.round((sum / totals.length) * 100) / 100;
}
