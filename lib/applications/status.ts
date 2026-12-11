// Module D : nomenclature des statuts et traitement des requêtes de décision.
//
// Ce fichier est volontairement sans dépendance serveur (ni « server-only »,
// ni next/server) : il est testé par `npm run test:unit`.
//
// Les RÈGLES DE TRANSITION ne sont PAS dupliquées ici : la source de vérité
// est la table PostgreSQL application_status_transitions (exposée par
// GET /api/admin/application-status/transitions). Ce fichier ne porte que la
// nomenclature (codes, libellés) et la validation de forme des requêtes.

export const APPLICATION_STATUSES = [
  "draft",
  "submitted",
  "under_review",
  "admissible",
  "non_admissible",
  "shortlisted",
  "waitlisted",
  "accepted",
  "rejected",
] as const;

export type ApplicationStatus = (typeof APPLICATION_STATUSES)[number];

export const STATUS_LABELS_FR: Record<ApplicationStatus, string> = {
  draft: "Brouillon",
  submitted: "Soumise",
  under_review: "En cours d'examen",
  admissible: "Admissible",
  non_admissible: "Non admissible",
  shortlisted: "Présélectionné",
  waitlisted: "Liste d'attente",
  accepted: "Accepté",
  rejected: "Rejeté",
};

/** Cibles autorisées par chaque route spécialisée (la matrice reste en base). */
export const ADMISSIBILITY_TARGETS: readonly ApplicationStatus[] = [
  "admissible",
  "non_admissible",
];

export const SELECTION_TARGETS: readonly ApplicationStatus[] = [
  "shortlisted",
  "waitlisted",
  "accepted",
  "rejected",
];

export const MIN_REASON_LENGTH = 3;
export const MAX_REASON_LENGTH = 2000;
export const MAX_PUBLIC_MESSAGE_LENGTH = 2000;

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isApplicationStatus(value: unknown): value is ApplicationStatus {
  return (
    typeof value === "string" &&
    (APPLICATION_STATUSES as readonly string[]).includes(value)
  );
}

export type StatusChangeInput = {
  newStatus: ApplicationStatus;
  internalReason: string | null;
  publicMessage: string | null;
  expectedStatus: ApplicationStatus | null;
  requestId: string | null;
};

export type ParseResult =
  | { ok: true; value: StatusChangeInput }
  | { ok: false; message: string };

function optionalText(
  value: unknown,
  field: string,
  min: number,
  max: number,
): { ok: true; value: string | null } | { ok: false; message: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }

  if (typeof value !== "string") {
    return { ok: false, message: `Le champ ${field} doit être du texte.` };
  }

  const trimmed = value.trim();

  if (trimmed === "") {
    return { ok: true, value: null };
  }

  if (trimmed.length < min || trimmed.length > max) {
    return {
      ok: false,
      message: `Le champ ${field} doit comporter de ${min} à ${max} caractères.`,
    };
  }

  return { ok: true, value: trimmed };
}

/**
 * Valide le corps d'une demande de changement de statut.
 *
 * @param statusField nom du champ portant le statut cible
 *   ("new_status" ou "decision").
 * @param allowedTargets restreint les cibles (routes spécialisées) ; absent =
 *   tout statut de la nomenclature (la base tranche ensuite).
 * @param headerRequestId valeur de l'en-tête Idempotency-Key, utilisée si le
 *   corps ne fournit pas request_id.
 */
export function parseStatusChangeBody(
  body: Record<string, unknown> | null,
  options: {
    statusField: "new_status" | "decision";
    allowedTargets?: readonly ApplicationStatus[];
    headerRequestId?: string | null;
  },
): ParseResult {
  if (body === null) {
    return { ok: false, message: "Corps de requête JSON invalide." };
  }

  const allowedKeys = new Set([
    options.statusField,
    "internal_reason",
    "public_message",
    "expected_status",
    "request_id",
  ]);

  for (const key of Object.keys(body)) {
    if (!allowedKeys.has(key)) {
      return { ok: false, message: `Champ non reconnu : ${key}.` };
    }
  }

  const target = body[options.statusField];

  if (!isApplicationStatus(target)) {
    return { ok: false, message: "Statut demandé inconnu." };
  }

  if (options.allowedTargets && !options.allowedTargets.includes(target)) {
    return {
      ok: false,
      message: "Ce statut ne peut pas être demandé par cette route.",
    };
  }

  const reason = optionalText(
    body["internal_reason"],
    "internal_reason",
    MIN_REASON_LENGTH,
    MAX_REASON_LENGTH,
  );
  if (!reason.ok) return reason;

  const message = optionalText(
    body["public_message"],
    "public_message",
    1,
    MAX_PUBLIC_MESSAGE_LENGTH,
  );
  if (!message.ok) return message;

  let expected: ApplicationStatus | null = null;
  if (body["expected_status"] !== undefined && body["expected_status"] !== null) {
    if (!isApplicationStatus(body["expected_status"])) {
      return { ok: false, message: "Statut attendu inconnu." };
    }
    expected = body["expected_status"];
  }

  const rawRequest = body["request_id"] ?? options.headerRequestId ?? null;
  let requestId: string | null = null;
  if (rawRequest !== null) {
    if (typeof rawRequest !== "string" || !UUID_PATTERN.test(rawRequest)) {
      return {
        ok: false,
        message: "request_id (ou Idempotency-Key) doit être un UUID.",
      };
    }
    requestId = rawRequest.toLowerCase();
  }

  return {
    ok: true,
    value: {
      newStatus: target,
      internalReason: reason.value,
      publicMessage: message.value,
      expectedStatus: expected,
      requestId,
    },
  };
}

/** Code de refus renvoyé par change_application_status -> statut HTTP. */
export const REFUSAL_HTTP_STATUS: Record<string, number> = {
  not_found: 404,
  forbidden: 403,
  own_application: 403,
  stale_status: 409,
  already_in_status: 409,
  request_id_conflict: 409,
  transition_not_allowed: 422,
  reason_required: 422,
};

export type DbError = { code?: string; message?: string };

export type HandlerResult =
  | { kind: "response"; status: number; body: unknown }
  | { kind: "db_error"; error: DbError };

export type RpcClient = {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: DbError | null }>;
};

function isDenied(data: unknown): boolean {
  return (
    data !== null &&
    typeof data === "object" &&
    (data as Record<string, unknown>)["_access"] === "denied"
  );
}

/** Applique une demande de changement de statut déjà validée. */
export async function runStatusChange(
  client: RpcClient,
  applicationId: string,
  input: StatusChangeInput,
  context: Record<string, unknown>,
): Promise<HandlerResult> {
  const { data, error } = await client.rpc("change_application_status", {
    p_application_id: applicationId,
    p_new_status: input.newStatus,
    p_internal_reason: input.internalReason,
    p_public_message: input.publicMessage,
    p_expected_status: input.expectedStatus,
    p_request_id: input.requestId,
    p_context: context,
  });

  if (error) {
    return { kind: "db_error", error };
  }

  const result = (data ?? {}) as Record<string, unknown>;

  if (result["ok"] === true) {
    return { kind: "response", status: 200, body: result };
  }

  const code = typeof result["code"] === "string" ? result["code"] : "";
  const status = REFUSAL_HTTP_STATUS[code] ?? 422;

  return {
    kind: "response",
    status,
    body: {
      error:
        typeof result["message"] === "string"
          ? result["message"]
          : "Opération refusée.",
      code,
    },
  };
}

export type ReadKind =
  | "status-history"
  | "decisions"
  | "my-status-history"
  | "transitions";

/** Lectures : historique, décisions, historique du candidat, matrice. */
export async function runRead(
  client: RpcClient,
  kind: ReadKind,
  applicationId: string | null,
  context: Record<string, unknown>,
): Promise<HandlerResult> {
  const call =
    kind === "status-history"
      ? client.rpc("get_application_status_history", {
          p_application_id: applicationId,
          p_context: context,
        })
      : kind === "decisions"
        ? client.rpc("get_application_decisions", {
            p_application_id: applicationId,
            p_context: context,
          })
        : kind === "my-status-history"
          ? client.rpc("get_my_application_status_history", {
              p_application_id: applicationId,
            })
          : client.rpc("list_application_status_transitions");

  const { data, error } = await call;

  if (error) {
    return { kind: "db_error", error };
  }

  if (isDenied(data)) {
    // Même réponse qu'un dossier inexistant : aucune fuite d'existence.
    return {
      kind: "response",
      status: 404,
      body: { error: "Candidature introuvable.", code: "not_found" },
    };
  }

  return { kind: "response", status: 200, body: data };
}
