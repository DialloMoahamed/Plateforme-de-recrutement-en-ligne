import { requireSession } from "@/lib/api/admin-session";
import { databaseErrorResponse, jsonResponse } from "@/lib/api/http";

/**
 * GET /api/auth/status
 *
 * État du compte de l'appelant : e-mail et téléphone vérifiés, compte du
 * personnel, MFA exigée, niveau d'assurance de la session (aal1 / aal2).
 */
export async function GET() {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { data, error } = await session.supabase.rpc("my_account_status");

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse(data);
}
