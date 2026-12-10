import { timingSafeEqual } from "node:crypto";
import { NextResponse } from "next/server";

import { runNotificationBatches } from "@/lib/notifications/worker";

const NO_STORE = { "Cache-Control": "no-store" };

function isAuthorized(request: Request): boolean {
  const secret = process.env.NOTIFICATION_WORKER_SECRET;

  if (!secret || secret.length < 32) {
    return false;
  }

  const authorization = request.headers.get("authorization") ?? "";
  const expected = `Bearer ${secret}`;

  const providedBuffer = Buffer.from(authorization, "utf8");
  const expectedBuffer = Buffer.from(expected, "utf8");

  if (providedBuffer.length !== expectedBuffer.length) {
    return false;
  }

  return timingSafeEqual(providedBuffer, expectedBuffer);
}

async function dispatch(request: Request) {
  if (!process.env.NOTIFICATION_WORKER_SECRET) {
    return NextResponse.json(
      { error: "Notification worker is not configured." },
      { status: 503, headers: NO_STORE },
    );
  }

  if (!isAuthorized(request)) {
    return NextResponse.json(
      { error: "Unauthorized." },
      { status: 401, headers: NO_STORE },
    );
  }

  try {
    const summary = await runNotificationBatches();

    return NextResponse.json(
      { success: true, summary },
      { status: 200, headers: NO_STORE },
    );
  } catch (error) {
    // Ne jamais retourner les détails internes ou les secrets.
    console.error(
      "[notification-worker] Batch processing failed:",
      error instanceof Error ? error.message : "Unknown error",
    );

    return NextResponse.json(
      { error: "Notification processing failed." },
      { status: 500, headers: NO_STORE },
    );
  }
}

/**
 * Déclenchement automatique. POST pour un ordonnanceur quelconque ; GET
 * pour les planificateurs qui n'émettent que des GET (ex. cron d'un
 * hébergeur). Dans les deux cas l'en-tête « Authorization: Bearer
 * <NOTIFICATION_WORKER_SECRET> » est obligatoire (aucun cookie : pas de
 * risque CSRF). Plusieurs appels simultanés sont sûrs (SKIP LOCKED).
 */
export async function POST(request: Request) {
  return dispatch(request);
}

export async function GET(request: Request) {
  return dispatch(request);
}
