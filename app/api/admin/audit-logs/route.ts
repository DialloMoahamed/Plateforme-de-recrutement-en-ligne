import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  parseBoundedInteger,
} from "@/lib/api/http";

const CODE_PATTERN = /^[a-z][a-z0-9_.]{1,99}$/;

type AuditRow = {
  id: number | string;
  created_at: string;
  actor_id: string | null;
  actor_type: string;
  action: string;
  entity_type: string;
  entity_id: string | null;
  outcome: string;
  metadata: Record<string, unknown>;
  context: Record<string, unknown>;
  total_count: number | string;
};

function parseDate(raw: string | null): string | null | undefined {
  if (raw === null || raw === "") {
    return null;
  }

  const time = Date.parse(raw);

  return Number.isNaN(time) ? undefined : new Date(time).toISOString();
}

/**
 * GET /api/admin/audit-logs
 *   ?actor_id=&action=&entity_type=&entity_id=&outcome=success|denied
 *   &from=&to=&limit=50&offset=0
 *
 * Consultation filtrée et paginée du journal d'audit. Permission
 * audit_logs.read vérifiée dans la fonction SQL et par la RLS ; le
 * journal est en lecture seule (aucune route d'écriture).
 */
export async function GET(request: Request) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { searchParams } = new URL(request.url);

  const actorId = searchParams.get("actor_id");
  const entityId = searchParams.get("entity_id");
  const action = searchParams.get("action");
  const entityType = searchParams.get("entity_type");
  const outcome = searchParams.get("outcome");

  if (actorId !== null && !isUuid(actorId)) {
    return errorResponse(400, "Paramètre « actor_id » invalide.");
  }

  if (entityId !== null && !isUuid(entityId)) {
    return errorResponse(400, "Paramètre « entity_id » invalide.");
  }

  if (action !== null && !CODE_PATTERN.test(action)) {
    return errorResponse(400, "Paramètre « action » invalide.");
  }

  if (entityType !== null && !CODE_PATTERN.test(entityType)) {
    return errorResponse(400, "Paramètre « entity_type » invalide.");
  }

  if (outcome !== null && outcome !== "success" && outcome !== "denied") {
    return errorResponse(400, "Paramètre « outcome » invalide.");
  }

  const from = parseDate(searchParams.get("from"));
  const to = parseDate(searchParams.get("to"));

  if (from === undefined || to === undefined) {
    return errorResponse(400, "Date invalide (format ISO 8601 attendu).");
  }

  const limit = parseBoundedInteger(searchParams.get("limit"), {
    defaultValue: 50,
    min: 1,
    max: 200,
  });

  const offset = parseBoundedInteger(searchParams.get("offset"), {
    defaultValue: 0,
    min: 0,
    max: 1_000_000,
  });

  if (limit === null || offset === null) {
    return errorResponse(400, "Paramètres de pagination invalides.");
  }

  const { data, error } = await session.supabase.rpc("admin_list_audit_logs", {
    p_actor_id: actorId,
    p_action: action,
    p_entity_type: entityType,
    p_entity_id: entityId,
    p_outcome: outcome,
    p_from: from,
    p_to: to,
    p_limit: limit,
    p_offset: offset,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  const rows = (data ?? []) as AuditRow[];

  return jsonResponse({
    items: rows.map((row) => ({
      id: Number(row.id),
      created_at: row.created_at,
      actor_id: row.actor_id,
      actor_type: row.actor_type,
      action: row.action,
      entity_type: row.entity_type,
      entity_id: row.entity_id,
      outcome: row.outcome,
      metadata: row.metadata,
      context: row.context,
    })),
    total: rows.length > 0 ? Number(rows[0].total_count) : 0,
    limit,
    offset,
  });
}
