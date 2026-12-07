import "server-only";

import { NextResponse } from "next/server";

const NO_STORE = { "Cache-Control": "no-store" } as const;

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_PATTERN.test(value);
}

export function jsonResponse(body: unknown, status = 200) {
  return NextResponse.json(body, { status, headers: NO_STORE });
}

export function errorResponse(status: number, message: string) {
  return jsonResponse({ error: message }, status);
}

/**
 * Lit un corps JSON qui doit être un objet. Retourne null si le corps
 * est absent, invalide ou n'est pas un objet.
 */
export async function readJsonObject(
  request: Request,
): Promise<Record<string, unknown> | null> {
  try {
    const body: unknown = await request.json();

    if (body === null || typeof body !== "object" || Array.isArray(body)) {
      return null;
    }

    return body as Record<string, unknown>;
  } catch {
    return null;
  }
}

type DatabaseError = {
  code?: string;
  message?: string;
};

/**
 * Convertit une erreur PostgreSQL / PostgREST en réponse HTTP.
 *
 * Les fonctions SQL du projet lèvent des messages métier en français
 * (code P0001) destinés à l'utilisateur : ils sont renvoyés tels quels.
 * Toute autre erreur reste interne et n'est jamais détaillée au client.
 */
export function databaseErrorResponse(error: DatabaseError) {
  switch (error.code) {
    case "28000":
      return errorResponse(401, "Authentification obligatoire.");

    case "42501":
      return errorResponse(
        403,
        "Vous n'êtes pas autorisé à effectuer cette opération.",
      );

    case "23514":
      return errorResponse(409, error.message ?? "Opération refusée.");

    case "P0001":
      return errorResponse(422, error.message ?? "Opération refusée.");

    default:
      console.error("[api] Database error:", error.code ?? "unknown");
      return errorResponse(500, "Erreur interne.");
  }
}

/**
 * Entier borné issu d'un paramètre d'URL. Retourne la valeur par défaut
 * si le paramètre est absent, null s'il est invalide.
 */
export function parseBoundedInteger(
  raw: string | null,
  options: { defaultValue: number; min: number; max: number },
): number | null {
  if (raw === null || raw === "") {
    return options.defaultValue;
  }

  if (!/^\d{1,9}$/.test(raw)) {
    return null;
  }

  const value = Number(raw);

  if (value < options.min || value > options.max) {
    return null;
  }

  return value;
}
