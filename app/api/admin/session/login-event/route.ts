import { requireSession } from "@/lib/api/admin-session";
import { requestContext } from "@/lib/api/audit";
import { databaseErrorResponse, jsonResponse } from "@/lib/api/http";

/**
 * POST /api/admin/session/login-event
 *
 * À appeler par le client juste après une connexion réussie : la
 * connexion elle-même est traitée par Supabase Auth, hors de ce
 * backend. Inscrit « auth.staff_login » pour les comptes du personnel ;
 * sans effet pour un candidat. Un doublon dans les 60 secondes est ignoré.
 */
export async function POST(request: Request) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { data, error } = await session.supabase.rpc("record_staff_login", {
    p_context: requestContext(request),
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ recorded: data === true });
}
