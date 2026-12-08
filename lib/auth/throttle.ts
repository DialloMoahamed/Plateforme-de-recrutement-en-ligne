import "server-only";

import { createHmac } from "node:crypto";

import { NextResponse } from "next/server";

import { requestContext } from "@/lib/api/audit";
import { createSupabaseAdminClient } from "@/lib/supabase/admin";

export type ThrottleScope = "login" | "recovery" | "contact_check";

export type ThrottleResult =
  | { allowed: true }
  | { allowed: false; retryAfterSeconds: number }
  | { allowed: false; unavailable: true };

function secret(): string {
  const value = process.env.AUTH_THROTTLE_SECRET;

  if (!value || value.length < 32) {
    throw new Error(
      "AUTH_THROTTLE_SECRET doit contenir au moins 32 caractères.",
    );
  }

  return value;
}

/** Empreinte HMAC : la base ne conserve ni e-mail, ni téléphone, ni IP en clair. */
export function fingerprint(value: string): string {
  return createHmac("sha256", secret()).update(value).digest("hex");
}

function clientIp(request: Request): string {
  const forwarded = request.headers.get("x-forwarded-for");
  const candidate =
    forwarded?.split(",")[0]?.trim() ||
    request.headers.get("x-real-ip")?.trim();

  return candidate || "unknown";
}

/**
 * Enregistre une tentative et indique si elle est autorisée.
 * `subject` : e-mail normalisé pour la connexion et la récupération ;
 * absent pour le contrôle de coordonnées (limité par IP seulement).
 * Échec fermé : si la base ne répond pas, la tentative est refusée.
 */
export async function beginThrottle(
  request: Request,
  scope: ThrottleScope,
  subject?: string,
): Promise<ThrottleResult> {
  const ip = clientIp(request);
  const ipHash = fingerprint(`ip:${ip}`);
  const subjectHash = fingerprint(
    subject ? `subject:${scope}:${subject}` : `ip-subject:${ip}`,
  );

  const admin = createSupabaseAdminClient();

  const { data, error } = await admin.rpc("auth_throttle_begin", {
    p_scope: scope,
    p_subject_hash: subjectHash,
    p_ip_hash: ipHash,
  });

  const row = Array.isArray(data) ? data[0] : data;

  if (error || !row) {
    return { allowed: false, unavailable: true };
  }

  if (row.allowed === true) {
    return { allowed: true };
  }

  await admin.rpc("auth_record_throttled", {
    p_scope: scope,
    p_context: requestContext(request),
  });

  return {
    allowed: false,
    retryAfterSeconds: Number(row.retry_after_seconds) || 60,
  };
}

export async function releaseThrottle(
  scope: ThrottleScope,
  subject: string,
): Promise<void> {
  const admin = createSupabaseAdminClient();

  await admin.rpc("auth_throttle_release", {
    p_scope: scope,
    p_subject_hash: fingerprint(`subject:${scope}:${subject}`),
  });
}

export function throttledResponse(result: Exclude<ThrottleResult, { allowed: true }>) {
  if ("unavailable" in result) {
    return NextResponse.json(
      { error: "Service momentanément indisponible." },
      { status: 503, headers: { "Cache-Control": "no-store" } },
    );
  }

  return NextResponse.json(
    { error: "Trop de tentatives. Réessayez plus tard.", retry_after_seconds: result.retryAfterSeconds },
    {
      status: 429,
      headers: {
        "Cache-Control": "no-store",
        "Retry-After": String(result.retryAfterSeconds),
      },
    },
  );
}
