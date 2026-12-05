
import { timingSafeEqual } from "node:crypto";
import { NextResponse } from "next/server";

import { runNotificationBatch } from "@/lib/notifications/worker";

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

export async function POST(request: Request) {
  if (!process.env.NOTIFICATION_WORKER_SECRET) {
    return NextResponse.json(
      { error: "Notification worker is not configured." },
      {
        status: 503,
        headers: { "Cache-Control": "no-store" },
      },
    );
  }

  if (!isAuthorized(request)) {
    return NextResponse.json(
      { error: "Unauthorized." },
      {
        status: 401,
        headers: { "Cache-Control": "no-store" },
      },
    );
  }

  try {
    const summary = await runNotificationBatch();

    return NextResponse.json(
      {
        success: true,
        summary,
      },
      {
        status: 200,
        headers: { "Cache-Control": "no-store" },
      },
    );
  } catch (error) {
    // Ne jamais retourner les détails internes ou les secrets
    // dans la réponse HTTP.
    console.error(
      "[notification-worker] Batch processing failed:",
      error instanceof Error ? error.message : "Unknown error",
    );

    return NextResponse.json(
      { error: "Notification processing failed." },
      {
        status: 500,
        headers: { "Cache-Control": "no-store" },
      },
    );
  }
}
