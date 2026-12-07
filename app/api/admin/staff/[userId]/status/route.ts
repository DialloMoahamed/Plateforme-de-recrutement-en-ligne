import { requireSession } from "@/lib/api/admin-session";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  jsonResponse,
  readJsonObject,
} from "@/lib/api/http";
import { createSupabaseAdminClient } from "@/lib/supabase/admin";

// Durée de blocage Auth pour un compte désactivé (~100 ans).
const BAN_DURATION = "876000h";

/**
 * PATCH /api/admin/staff/{userId}/status
 * Corps : { "active": boolean, "reason"?: string }
 *
 * Désactive ou réactive un compte du personnel (permission roles.manage,
 * vérifiée dans la fonction SQL).
 *
 * 1. La fonction SQL coupe immédiatement toutes les permissions du compte
 *    et désactive ses affectations : effet dès la requête suivante.
 * 2. Le compte est ensuite bloqué auprès de Supabase Auth pour empêcher
 *    toute nouvelle connexion et tout renouvellement de jeton. Un jeton
 *    déjà émis reste syntaxiquement valide jusqu'à son expiration, mais
 *    n'ouvre plus aucun droit.
 */
export async function PATCH(
  request: Request,
  { params }: { params: Promise<{ userId: string }> },
) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { userId } = await params;

  if (!isUuid(userId)) {
    return errorResponse(400, "Identifiant de compte invalide.");
  }

  const body = await readJsonObject(request);

  if (!body || typeof body.active !== "boolean") {
    return errorResponse(400, "Le champ « active » (booléen) est obligatoire.");
  }

  if (
    body.reason !== undefined &&
    body.reason !== null &&
    typeof body.reason !== "string"
  ) {
    return errorResponse(400, "Le champ « reason » doit être un texte.");
  }

  const active = body.active;
  const reason = typeof body.reason === "string" ? body.reason : null;

  const { error } = await session.supabase.rpc(
    "admin_set_staff_account_active",
    {
      p_user_id: userId,
      p_active: active,
      p_reason: reason,
    },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  // La base a déjà appliqué la décision. Le blocage Auth complète la
  // mesure ; son échec est signalé sans annuler la désactivation.
  let authBlock: "applied" | "failed" = "applied";

  try {
    const admin = createSupabaseAdminClient();

    const { error: banError } = await admin.auth.admin.updateUserById(
      userId,
      { ban_duration: active ? "none" : BAN_DURATION },
    );

    if (banError) {
      authBlock = "failed";
      console.error("[api] Auth block update failed:", banError.status);
    }
  } catch {
    authBlock = "failed";
    console.error("[api] Auth block update failed.");
  }

  return jsonResponse({
    success: true,
    active,
    auth_block: authBlock,
    ...(authBlock === "failed"
      ? {
          warning:
            "Les permissions sont déjà modifiées en base, mais le blocage de connexion n'a pas pu être appliqué. Relancez la même requête.",
        }
      : {}),
  });
}
