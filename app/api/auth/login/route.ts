import { requestContext } from "@/lib/api/audit";
import { errorResponse, jsonResponse, readJsonObject } from "@/lib/api/http";
import { normalizeEmail } from "@/lib/auth/identifiers";
import {
  beginThrottle,
  releaseThrottle,
  throttledResponse,
} from "@/lib/auth/throttle";
import { createClient } from "@/lib/supabase/server";

/**
 * POST /api/auth/login   { email, password }
 *
 * Connexion par e-mail et mot de passe avec limitation des tentatives
 * (5 par compte / 15 min, 30 par IP / 15 min — D26 provisoire). Le message
 * d'échec est identique que le compte existe ou non. Pour le personnel,
 * la connexion est journalisée (auth.staff_login).
 *
 * Réponse : { user: { id }, mfa_required } — mfa_required vaut true si
 * la session doit encore être vérifiée par MFA (aal2) ; l'interface doit
 * alors proposer la vérification du second facteur.
 */
export async function POST(request: Request) {
  const body = await readJsonObject(request);
  const email = normalizeEmail(body?.email);
  const password = body?.password;

  if (
    !email ||
    typeof password !== "string" ||
    password.length === 0 ||
    password.length > 256
  ) {
    return errorResponse(400, "E-mail et mot de passe obligatoires.");
  }

  const throttle = await beginThrottle(request, "login", email);

  if (!throttle.allowed) {
    return throttledResponse(throttle);
  }

  const supabase = await createClient();

  const { data, error } = await supabase.auth.signInWithPassword({
    email,
    password,
  });

  if (error || !data.user) {
    if (error?.code === "email_not_confirmed") {
      return jsonResponse(
        {
          error: "Adresse e-mail non vérifiée.",
          code: "email_not_confirmed",
        },
        403,
      );
    }

    if (error?.code === "user_banned") {
      return jsonResponse(
        { error: "Compte désactivé.", code: "account_disabled" },
        403,
      );
    }

    return errorResponse(401, "Identifiants invalides.");
  }

  await releaseThrottle("login", email);

  // Sans effet pour un candidat ; une erreur ici ne bloque pas la connexion.
  await supabase.rpc("record_staff_login", {
    p_context: requestContext(request),
  });

  const { data: aal } =
    await supabase.auth.mfa.getAuthenticatorAssuranceLevel();

  return jsonResponse({
    user: { id: data.user.id },
    mfa_required:
      aal?.nextLevel === "aal2" && aal.currentLevel !== "aal2",
  });
}
