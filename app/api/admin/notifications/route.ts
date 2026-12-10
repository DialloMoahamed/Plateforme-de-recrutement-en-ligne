import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  parseBoundedInteger,
} from "@/lib/api/http";

const STATUSES = new Set([
  "queued",
  "processing",
  "sent",
  "delivered",
  "failed",
  "cancelled",
]);

/** Masque l'adresse de destination (minimisation). */
function maskRecipient(channel: string, value: string): string {
  if (channel === "email") {
    const [local, domain] = value.split("@");

    return domain ? `${local.slice(0, 1)}***@${domain}` : "***";
  }

  return value.length > 4 ? `${"*".repeat(value.length - 2)}${value.slice(-2)}` : "***";
}

type JobRow = {
  channel: string;
  recipient_address: string;
} & Record<string, unknown>;

/**
 * GET /api/admin/notifications
 *   ?status=&channel=email|sms&application_id=&mode=live|simulated
 *   &outcome_unknown=true&limit=50&offset=0
 *
 * Historique des envois avec leurs tentatives et accusés de réception.
 * Permission notifications.read (RLS). Adresses masquées ; aucun contenu
 * de message ni charge utile n'est retourné.
 */
export async function GET(request: Request) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { searchParams } = new URL(request.url);

  const status = searchParams.get("status");
  const channel = searchParams.get("channel");
  const mode = searchParams.get("mode");
  const applicationId = searchParams.get("application_id");
  const outcomeUnknown = searchParams.get("outcome_unknown");

  if (status !== null && !STATUSES.has(status)) {
    return errorResponse(400, "Paramètre « status » invalide.");
  }

  if (channel !== null && channel !== "email" && channel !== "sms") {
    return errorResponse(400, "Paramètre « channel » invalide.");
  }

  if (mode !== null && mode !== "live" && mode !== "simulated") {
    return errorResponse(400, "Paramètre « mode » invalide.");
  }

  if (applicationId !== null && !isUuid(applicationId)) {
    return errorResponse(400, "Paramètre « application_id » invalide.");
  }

  const limit = parseBoundedInteger(searchParams.get("limit"), {
    defaultValue: 50,
    min: 1,
    max: 200,
  });
  const offset = parseBoundedInteger(searchParams.get("offset"), {
    defaultValue: 0,
    min: 0,
    max: 100000,
  });

  if (limit === null || offset === null) {
    return errorResponse(400, "Paramètres de pagination invalides.");
  }

  let query = session.supabase
    .from("notification_jobs")
    .select(
      `id, application_id, event_type, application_status, channel,
       recipient_address, template_key, template_version, status,
       delivery_mode, attempt_count, max_attempts, retryable, provider,
       provider_message_id, last_error_code, sent_at, delivered_at,
       created_at, updated_at,
       notification_attempts(attempt_number, provider, result, error_code,
         provider_message_id, attempted_at),
       notification_delivery_events(event, occurred_at, received_at, reason)`,
    )
    .order("created_at", { ascending: false })
    .range(offset, offset + limit - 1);

  if (status) query = query.eq("status", status);
  if (channel) query = query.eq("channel", channel);
  if (mode) query = query.eq("delivery_mode", mode);
  if (applicationId) query = query.eq("application_id", applicationId);
  if (outcomeUnknown === "true") query = query.eq("last_error_code", "outcome_unknown");

  const { data, error } = await query;

  if (error) {
    return databaseErrorResponse(error);
  }

  const items = ((data ?? []) as unknown as JobRow[]).map((job) => ({
    ...job,
    recipient_address: maskRecipient(job.channel, job.recipient_address),
  }));

  return jsonResponse({ items, limit, offset });
}
