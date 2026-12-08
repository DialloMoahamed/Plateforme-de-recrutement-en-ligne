import { errorResponse, jsonResponse, readJsonObject } from "@/lib/api/http";
import { normalizeEmail } from "@/lib/auth/identifiers";
import { beginThrottle, throttledResponse } from "@/lib/auth/throttle";
import { createClient } from "@/lib/supabase/server";

/**
 * POST /api/auth/recovery   { email }
 *
 * Demande de récupération du mot de passe (3 demandes par compte / heure,
 * 10 par IP / heure — D26 provisoire). La réponse est identique que le
 * compte existe ou non : aucune information sur l'existence du compte.
 * Le lien envoyé ramène vers /auth/callback?next=/reinitialiser-mot-de-passe.
 * Aucun contenu confidentiel n'est placé dans le message.
 */
export async function POST(request: Request) {
  const body = await readJsonObject(request);
  const email = normalizeEmail(body?.email);

  if (!email) {
    return errorResponse(400, "Adresse e-mail invalide.");
  }

  const throttle = await beginThrottle(request, "recovery", email);

  if (!throttle.allowed) {
    return throttledResponse(throttle);
  }

  const origin =
    process.env.NEXT_PUBLIC_SITE_URL?.replace(/\/+$/, "") ??
    new URL(request.url).origin;

  const supabase = await createClient();
  const { error } = await supabase.auth.resetPasswordForEmail(email, {
    redirectTo: `${origin}/auth/callback?next=/reinitialiser-mot-de-passe`,
  });

  if (error?.code === "over_email_send_rate_limit") {
    return errorResponse(429, "Trop de demandes. Réessayez plus tard.");
  }

  return jsonResponse(
    {
      message:
        "Si un compte correspond à cette adresse, un message de récupération a été envoyé.",
    },
    202,
  );
}
