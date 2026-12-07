import { requireSession } from "@/lib/api/admin-session";
import { databaseErrorResponse, jsonResponse } from "@/lib/api/http";

/**
 * GET /api/admin/assignments/consistency
 *
 * Rapport de cohérence rôle / affectation : liste les affectations
 * actives dont l'agent n'a plus le rôle requis, dont le compte est
 * désactivé, ou qui portent sur sa propre candidature.
 * Le résultat attendu est une liste vide.
 * Permission : roles.manage ou applications.assign.
 */
export async function GET() {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { data, error } = await session.supabase.rpc(
    "admin_assignment_consistency_report",
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  const items = data ?? [];

  return jsonResponse({ consistent: items.length === 0, items });
}
