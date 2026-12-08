import { databaseErrorResponse, errorResponse, jsonResponse, readJsonObject } from "@/lib/api/http";
import { normalizeEmail, normalizePhone } from "@/lib/auth/identifiers";
import { beginThrottle, throttledResponse } from "@/lib/auth/throttle";
import { createSupabaseAdminClient } from "@/lib/supabase/admin";

/**
 * POST /api/auth/contact-availability   { email?, phone? }
 *
 * REC-03 : indique si l'e-mail ou le téléphone est déjà utilisé, pour
 * orienter vers la connexion ou la récupération avant l'inscription.
 * Limité à 10 contrôles / 10 min par IP (D26 provisoire).
 *
 * COMPROMIS (D27) : cette route révèle l'existence d'un compte à qui la
 * sollicite. Elle est donc limitée par IP ; un CAPTCHA est recommandé
 * avant la production. Le contrôle atomique reste l'unicité en base.
 */
export async function POST(request: Request) {
  const body = await readJsonObject(request);

  const hasEmail = body?.email !== undefined && body.email !== null;
  const hasPhone = body?.phone !== undefined && body.phone !== null;

  const email = hasEmail ? normalizeEmail(body?.email) : null;
  const phone = hasPhone ? normalizePhone(body?.phone) : null;

  if ((!hasEmail && !hasPhone) || (hasEmail && !email) || (hasPhone && !phone)) {
    return errorResponse(400, "E-mail ou téléphone invalide.");
  }

  const throttle = await beginThrottle(request, "contact_check");

  if (!throttle.allowed) {
    return throttledResponse(throttle);
  }

  const { data, error } = await createSupabaseAdminClient().rpc(
    "check_contact_availability",
    { p_email: email, p_phone: phone },
  );

  if (error) {
    return databaseErrorResponse(error);
  }

  return jsonResponse(data);
}
