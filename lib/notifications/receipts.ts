import { createHmac, timingSafeEqual } from "node:crypto";

/**
 * Accusés de réception de livraison : contrat interne, indépendant du
 * fournisseur. Un adaptateur propre au fournisseur retraduit ses webhooks
 * dans ce format ; il est authentifié par une signature HMAC-SHA256
 * horodatée (anti-rejeu en plus de l'idempotence en base).
 */

export const MAX_RECEIPT_BODY_BYTES = 8 * 1024;
export const MAX_CLOCK_SKEW_SECONDS = 300;

export type DeliveryReceipt = {
  provider: string;
  providerMessageId: string;
  event: "delivered" | "failed" | "bounced";
  occurredAt: string;
  reason: string | null;
  metadata: Record<string, unknown>;
};

export function signReceipt(
  secret: string,
  timestamp: string,
  rawBody: string,
): string {
  return createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");
}

export function verifyReceiptSignature(input: {
  secret: string | undefined;
  timestamp: string | null;
  signature: string | null;
  rawBody: string;
  nowSeconds?: number;
}): boolean {
  const { secret, timestamp, signature, rawBody } = input;

  if (!secret || secret.length < 32 || !timestamp || !signature) {
    return false;
  }

  if (!/^[0-9]{9,12}$/.test(timestamp)) {
    return false;
  }

  const now = input.nowSeconds ?? Math.floor(Date.now() / 1000);

  if (Math.abs(now - Number(timestamp)) > MAX_CLOCK_SKEW_SECONDS) {
    return false;
  }

  const provided = signature.startsWith("sha256=")
    ? signature.slice("sha256=".length)
    : signature;

  if (!/^[0-9a-f]{64}$/i.test(provided)) {
    return false;
  }

  const expected = Buffer.from(signReceipt(secret, timestamp, rawBody), "hex");
  const received = Buffer.from(provided.toLowerCase(), "hex");

  return expected.length === received.length && timingSafeEqual(expected, received);
}

export function parseReceipt(
  value: unknown,
): { ok: true; receipt: DeliveryReceipt } | { ok: false; error: string } {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return { ok: false, error: "Le corps doit être un objet JSON." };
  }

  const body = value as Record<string, unknown>;

  const provider = body.provider;
  const messageId = body.provider_message_id;
  const event = body.event;
  const occurredAt = body.occurred_at;
  const reason = body.reason;
  const metadata = body.metadata;

  if (typeof provider !== "string" || !/^[a-z][a-z0-9_.-]{0,99}$/.test(provider)) {
    return { ok: false, error: "Champ « provider » invalide." };
  }

  if (
    typeof messageId !== "string" ||
    messageId.length < 1 ||
    messageId.length > 300
  ) {
    return { ok: false, error: "Champ « provider_message_id » invalide." };
  }

  if (event !== "delivered" && event !== "failed" && event !== "bounced") {
    return { ok: false, error: "Champ « event » invalide." };
  }

  if (typeof occurredAt !== "string" || Number.isNaN(Date.parse(occurredAt))) {
    return { ok: false, error: "Champ « occurred_at » invalide (ISO 8601)." };
  }

  if (reason !== undefined && reason !== null && typeof reason !== "string") {
    return { ok: false, error: "Champ « reason » invalide." };
  }

  if (
    metadata !== undefined &&
    (metadata === null || typeof metadata !== "object" || Array.isArray(metadata))
  ) {
    return { ok: false, error: "Champ « metadata » invalide." };
  }

  return {
    ok: true,
    receipt: {
      provider,
      providerMessageId: messageId,
      event,
      occurredAt: new Date(Date.parse(occurredAt)).toISOString(),
      reason: typeof reason === "string" ? reason.slice(0, 500) : null,
      metadata: (metadata as Record<string, unknown> | undefined) ?? {},
    },
  };
}
