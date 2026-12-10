import "server-only";

import { isIP } from "node:net";

import type { SupabaseClient } from "@supabase/supabase-js";

import { databaseErrorResponse } from "./http";

export type AccessEvent =
  | "viewed"
  | "document_downloaded"
  | "document_previewed"
  | "receipt_downloaded"
  | "dossier_downloaded";

export type AuditContext = { ip?: string; user_agent?: string };

/**
 * Tronque une adresse IP avant conservation (minimisation, décision D21
 * provisoire) : IPv4 en /24 (a.b.c.0), IPv6 en /48 (a:b:c::).
 * Retourne null si l'adresse est absente ou invalide.
 */
export function truncateIp(raw: string | null | undefined): string | null {
  const value = raw?.trim();

  if (!value) {
    return null;
  }

  const kind = isIP(value);

  if (kind === 4) {
    const parts = value.split(".");
    return `${parts[0]}.${parts[1]}.${parts[2]}.0`;
  }

  if (kind !== 6) {
    return null;
  }

  // IPv6 mappée sur IPv4 (::ffff:a.b.c.d) : on tronque la partie IPv4.
  const lastColon = value.lastIndexOf(":");
  const tail = value.slice(lastColon + 1);

  if (tail.includes(".")) {
    return truncateIp(tail);
  }

  const [headRaw, tailRaw] = value.split("::");
  const head = headRaw ? headRaw.split(":") : [];
  const rest = tailRaw === undefined ? [] : tailRaw ? tailRaw.split(":") : [];
  const groups =
    tailRaw === undefined
      ? head
      : [...head, ...Array(8 - head.length - rest.length).fill("0"), ...rest];

  if (groups.length !== 8) {
    return null;
  }

  return `${groups
    .slice(0, 3)
    .map((group) => group.toLowerCase().replace(/^0+(?=.)/, ""))
    .join(":")}::`;
}

/**
 * Contexte technique minimal de la requête. L'en-tête x-forwarded-for
 * n'est fiable que derrière un proxy de confiance (Vercel le réécrit) ;
 * l'information reste indicative.
 */
export function requestContext(request: Request): AuditContext {
  const forwarded = request.headers.get("x-forwarded-for");
  const candidate =
    forwarded?.split(",")[0] ?? request.headers.get("x-real-ip");

  const context: AuditContext = {};
  const ip = truncateIp(candidate);

  if (ip) {
    context.ip = ip;
  }

  const userAgent = request.headers.get("user-agent")?.trim();

  if (userAgent) {
    context.user_agent = userAgent.slice(0, 200);
  }

  return context;
}

/**
 * Inscrit un accès à un dossier dans le journal d'audit AVANT de servir
 * la ressource. Retourne une réponse d'erreur à renvoyer telle quelle si
 * l'inscription échoue (on refuse de servir ce qu'on ne peut pas tracer),
 * ou null si l'on peut continuer.
 *
 * L'autorisation réelle reste portée par la RLS / les fonctions SQL des
 * routes : cet appel ne donne aucun droit. Le candidat qui consulte son
 * propre dossier n'est pas journalisé.
 */
export async function recordAccessEvent(
  supabase: SupabaseClient,
  request: Request,
  event: AccessEvent,
  applicationId: string,
  documentId?: string,
): Promise<Response | null> {
  const { error } = await supabase.rpc("record_access_event", {
    p_event: event,
    p_application_id: applicationId,
    p_document_id: documentId ?? null,
    p_context: requestContext(request),
  });

  return error ? databaseErrorResponse(error) : null;
}
