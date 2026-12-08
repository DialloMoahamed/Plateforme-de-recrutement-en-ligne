import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";

/**
 * GET /api/admin/security/mfa-policy
 *   Liste la politique MFA par rôle (permission roles.manage, via la RLS).
 *
 * PUT /api/admin/security/mfa-policy   { role_code, required }
 *   Exige ou lève l'exigence de MFA pour un rôle. Exiger la MFA demande une
 *   session déjà en aal2 (protection contre l'auto-verrouillage). Politique
 *   par défaut : aucune exigence — décision D13 ouverte.
 */
export async function GET() {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { data, error } = await session.supabase
    .from("mfa_policy")
    .select("role_code, required, updated_at")
    .order("role_code");

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ policy: data });
}

export async function PUT(request: Request) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const body = await readJsonObject(request);

  if (
    typeof body?.role_code !== "string" ||
    typeof body.required !== "boolean"
  ) {
    return errorResponse(400, "role_code (texte) et required (booléen) sont obligatoires.");
  }

  const { error } = await session.supabase.rpc("admin_set_mfa_requirement", {
    p_role_code: body.role_code,
    p_required: body.required,
  });

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse({ updated: true });
}
