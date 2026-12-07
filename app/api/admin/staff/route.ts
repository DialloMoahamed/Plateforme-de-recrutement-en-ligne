import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  jsonResponse,
  parseBoundedInteger,
} from "@/lib/api/http";

const ROLE_PATTERN = /^[a-z][a-z0-9_]*$/;

type StaffRow = {
  user_id: string;
  first_name: string | null;
  last_name: string | null;
  email: string | null;
  role_codes: string[];
  is_active: boolean;
  active_assignment_count: number;
  total_count: number;
};

/**
 * GET /api/admin/staff?role=evaluator&include_inactive=false&limit=50&offset=0
 *
 * Liste paginée du personnel (comptes ayant au moins un rôle autre que
 * « candidate »). Permissions : roles.manage ou applications.assign,
 * vérifiées dans la fonction SQL.
 */
export async function GET(request: Request) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { searchParams } = new URL(request.url);

  const role = searchParams.get("role");

  if (role !== null && !ROLE_PATTERN.test(role)) {
    return errorResponse(400, "Paramètre « role » invalide.");
  }

  const includeInactiveRaw = searchParams.get("include_inactive");

  if (
    includeInactiveRaw !== null &&
    includeInactiveRaw !== "true" &&
    includeInactiveRaw !== "false"
  ) {
    return errorResponse(400, "Paramètre « include_inactive » invalide.");
  }

  const limit = parseBoundedInteger(searchParams.get("limit"), {
    defaultValue: 50,
    min: 1,
    max: 100,
  });

  const offset = parseBoundedInteger(searchParams.get("offset"), {
    defaultValue: 0,
    min: 0,
    max: 1_000_000,
  });

  if (limit === null || offset === null) {
    return errorResponse(400, "Paramètres de pagination invalides.");
  }

  const { data, error } = await session.supabase.rpc("admin_list_staff", {
    p_role_code: role,
    p_include_inactive: includeInactiveRaw === "true",
    p_limit: limit,
    p_offset: offset,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  const rows = (data ?? []) as StaffRow[];

  return jsonResponse({
    items: rows.map((row) => ({
      user_id: row.user_id,
      first_name: row.first_name,
      last_name: row.last_name,
      email: row.email,
      role_codes: row.role_codes,
      is_active: row.is_active,
      active_assignment_count: Number(row.active_assignment_count),
    })),
    total: rows.length > 0 ? Number(rows[0].total_count) : 0,
    limit,
    offset,
  });
}
