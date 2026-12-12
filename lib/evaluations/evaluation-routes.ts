import "server-only";

import { requireSession } from "@/lib/api/admin-session";
import { requestContext } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

import {
  parseCriterionBody,
  parseObservationBody,
  parsePagination,
  parseReopenBody,
  parseSaveEvaluationBody,
  runAddObservation,
  runDeleteCriterion,
  runGetApplicationEvaluations,
  runGetMyEvaluation,
  runListCriteria,
  runListObservations,
  runListRevisions,
  runOfferResults,
  runReopenEvaluation,
  runSaveCriterion,
  runSaveEvaluation,
  type HandlerResult,
  type RpcClient,
} from "./evaluations.ts";

// Module C — enveloppe serveur des routes d'évaluation.
// L'autorisation réelle (rôle, affectation, fenêtre d'évaluation, droits)
// est portée par les fonctions SQL avec l'identité du jeton de session.

type AppParams = { params: Promise<{ applicationId: string }> };
type OfferParams = { params: Promise<{ offerId: string }> };
type CriterionParams = {
  params: Promise<{ offerId: string; criterionId: string }>;
};

function toResponse(result: HandlerResult) {
  return result.kind === "db_error"
    ? databaseErrorResponse(result.error)
    : jsonResponse(result.body, result.status);
}

type Ctx = {
  client: RpcClient;
  request: Request;
  context: Record<string, unknown>;
};

/** Session + identifiant de candidature valide, puis exécution. */
function onApplication(
  handler: (ctx: Ctx, applicationId: string) => Promise<HandlerResult | Response>,
) {
  return async function route(request: Request, { params }: AppParams) {
    const session = await requireSession();

    if (!session.ok) {
      return session.response;
    }

    const { applicationId } = await params;

    if (!isUuid(applicationId)) {
      return errorResponse(400, "Identifiant de candidature invalide.");
    }

    const out = await handler(
      {
        client: session.supabase as unknown as RpcClient,
        request,
        context: requestContext(request),
      },
      applicationId,
    );

    return out instanceof Response ? out : toResponse(out);
  };
}

function onOffer(
  handler: (ctx: Ctx, offerId: string) => Promise<HandlerResult | Response>,
) {
  return async function route(request: Request, { params }: OfferParams) {
    const session = await requireSession();

    if (!session.ok) {
      return session.response;
    }

    const { offerId } = await params;

    if (!isUuid(offerId)) {
      return errorResponse(400, "Identifiant d'offre invalide.");
    }

    const out = await handler(
      {
        client: session.supabase as unknown as RpcClient,
        request,
        context: requestContext(request),
      },
      offerId,
    );

    return out instanceof Response ? out : toResponse(out);
  };
}

// ---------------------------- candidature ----------------------------

/** GET : ma propre évaluation, la grille figée et l'état de la fenêtre. */
export const getMyEvaluationRoute = onApplication((ctx, applicationId) =>
  runGetMyEvaluation(ctx.client, applicationId, ctx.context),
);

/** PUT : brouillon ou soumission (submit: true) de ma propre évaluation. */
export const saveEvaluationRoute = onApplication(async (ctx, applicationId) => {
  const parsed = parseSaveEvaluationBody(await readJsonObject(ctx.request), {
    headerRequestId: ctx.request.headers.get("idempotency-key"),
  });

  if (!parsed.ok) {
    return errorResponse(400, parsed.message);
  }

  return runSaveEvaluation(ctx.client, applicationId, parsed.value, ctx.context);
});

/** POST : rouvrir ma propre évaluation soumise (révision). */
export const reopenEvaluationRoute = onApplication(
  async (ctx, applicationId) => {
    // Corps facultatif : un corps absent équivaut à {}.
    const raw = await ctx.request.text();
    let body: Record<string, unknown> | null = {};

    if (raw.trim() !== "") {
      try {
        const value: unknown = JSON.parse(raw);
        body =
          value !== null && typeof value === "object" && !Array.isArray(value)
            ? (value as Record<string, unknown>)
            : null;
      } catch {
        body = null;
      }
    }

    const parsed = parseReopenBody(body, {
      headerRequestId: ctx.request.headers.get("idempotency-key"),
    });

    if (!parsed.ok) {
      return errorResponse(400, parsed.message);
    }

    return runReopenEvaluation(
      ctx.client,
      applicationId,
      parsed.value,
      ctx.context,
    );
  },
);

/** GET : comparatif inter-évaluateurs (permission evaluations.compare). */
export const compareEvaluationsRoute = onApplication((ctx, applicationId) =>
  runGetApplicationEvaluations(ctx.client, applicationId, ctx.context),
);

/** GET : historique des révisions (les siennes, ou toutes si habilité). */
export const revisionsRoute = onApplication((ctx, applicationId) =>
  runListRevisions(ctx.client, applicationId, ctx.context),
);

/** GET : observations internes (jamais visibles du candidat). */
export const listObservationsRoute = onApplication((ctx, applicationId) => {
  const page = parsePagination(new URL(ctx.request.url).searchParams, {
    limit: 50,
    maxLimit: 100,
  });

  if (!page.ok) {
    return Promise.resolve(errorResponse(400, page.message));
  }

  return runListObservations(ctx.client, applicationId, page.value, ctx.context);
});

/** POST : ajouter une observation interne. */
export const addObservationRoute = onApplication(async (ctx, applicationId) => {
  const parsed = parseObservationBody(await readJsonObject(ctx.request), {
    headerRequestId: ctx.request.headers.get("idempotency-key"),
  });

  if (!parsed.ok) {
    return errorResponse(400, parsed.message);
  }

  return runAddObservation(ctx.client, applicationId, parsed.value, ctx.context);
});

// -------------------------------- offre --------------------------------

/** GET : tableau comparatif de l'offre (paginé, sans classement). */
export const offerResultsRoute = onOffer((ctx, offerId) => {
  const page = parsePagination(new URL(ctx.request.url).searchParams, {
    limit: 25,
    maxLimit: 100,
  });

  if (!page.ok) {
    return Promise.resolve(errorResponse(400, page.message));
  }

  return runOfferResults(ctx.client, offerId, page.value, ctx.context);
});

export const listCriteriaRoute = onOffer((ctx, offerId) =>
  runListCriteria(ctx.client, offerId, ctx.context),
);

export const createCriterionRoute = onOffer(async (ctx, offerId) => {
  const parsed = parseCriterionBody(await readJsonObject(ctx.request), "create");

  if (!parsed.ok) {
    return errorResponse(400, parsed.message);
  }

  const result = await runSaveCriterion(
    ctx.client,
    offerId,
    null,
    parsed.value,
    ctx.context,
  );

  // 201 pour une création réussie.
  return result.kind === "response" && result.status === 200
    ? jsonResponse(result.body, 201)
    : result;
});

export async function updateCriterionRoute(
  request: Request,
  { params }: CriterionParams,
) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId, criterionId } = await params;

  if (!isUuid(offerId) || !isUuid(criterionId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  const parsed = parseCriterionBody(await readJsonObject(request), "update");

  if (!parsed.ok) {
    return errorResponse(400, parsed.message);
  }

  return toResponse(
    await runSaveCriterion(
      session.supabase as unknown as RpcClient,
      offerId,
      criterionId,
      parsed.value,
      requestContext(request),
    ),
  );
}

export async function deleteCriterionRoute(
  request: Request,
  { params }: CriterionParams,
) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId, criterionId } = await params;

  if (!isUuid(offerId) || !isUuid(criterionId)) {
    return errorResponse(400, "Identifiant invalide.");
  }

  return toResponse(
    await runDeleteCriterion(
      session.supabase as unknown as RpcClient,
      offerId,
      criterionId,
      requestContext(request),
    ),
  );
}
