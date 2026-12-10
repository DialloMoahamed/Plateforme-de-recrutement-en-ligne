import { NextResponse } from "next/server";

import { createSupabaseAdminClient } from "@/lib/supabase/admin";
import {
  MAX_RECEIPT_BODY_BYTES,
  parseReceipt,
  verifyReceiptSignature,
} from "@/lib/notifications/receipts";

const NO_STORE = { "Cache-Control": "no-store" };

function reply(status: number, body: Record<string, unknown>) {
  return NextResponse.json(body, { status, headers: NO_STORE });
}

/**
 * POST /api/internal/notifications/receipts
 *
 * Accusé de réception de livraison (format interne, indépendant du
 * fournisseur). En-têtes obligatoires :
 *   x-receipt-timestamp : secondes Unix (tolérance ± 5 minutes)
 *   x-receipt-signature : sha256=<HMAC-SHA256(secret, "<timestamp>.<corps>")>
 * Secret : NOTIFICATION_RECEIPT_SECRET (32 caractères minimum).
 *
 * L'enregistrement est idempotent (le même accusé reçu deux fois est
 * accepté sans effet). Les notifications simulées sont refusées.
 */
export async function POST(request: Request) {
  if (!process.env.NOTIFICATION_RECEIPT_SECRET) {
    return reply(503, { error: "Receipt endpoint is not configured." });
  }

  const rawBody = await request.text();

  if (Buffer.byteLength(rawBody, "utf8") > MAX_RECEIPT_BODY_BYTES) {
    return reply(413, { error: "Payload too large." });
  }

  const authorized = verifyReceiptSignature({
    secret: process.env.NOTIFICATION_RECEIPT_SECRET,
    timestamp: request.headers.get("x-receipt-timestamp"),
    signature: request.headers.get("x-receipt-signature"),
    rawBody,
  });

  if (!authorized) {
    return reply(401, { error: "Unauthorized." });
  }

  let json: unknown;

  try {
    json = JSON.parse(rawBody);
  } catch {
    return reply(400, { error: "Invalid JSON." });
  }

  const parsed = parseReceipt(json);

  if (!parsed.ok) {
    return reply(400, { error: parsed.error });
  }

  const { receipt } = parsed;
  const supabase = createSupabaseAdminClient();

  const { data, error } = await supabase.rpc("apply_notification_delivery_receipt", {
    p_provider: receipt.provider,
    p_provider_message_id: receipt.providerMessageId,
    p_event: receipt.event,
    p_occurred_at: receipt.occurredAt,
    p_reason: receipt.reason,
    p_metadata: receipt.metadata,
  });

  if (error) {
    if (error.code === "P0002") {
      return reply(404, { error: "Unknown notification." });
    }

    if (error.message.includes("simulée")) {
      return reply(409, { error: "Simulated notifications cannot be confirmed." });
    }

    console.error("[notification-receipts] Persistence failed.");
    return reply(500, { error: "Receipt processing failed." });
  }

  return reply(200, { success: true, result: data });
}
