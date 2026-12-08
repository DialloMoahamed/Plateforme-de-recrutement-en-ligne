import { errorResponse, jsonResponse, readJsonObject } from "@/lib/api/http";
import { createClient } from "@/lib/supabase/server";

/**
 * POST /api/auth/logout   { scope?: "local" | "global" | "others" }
 *
 * Termine la session courante (« local », par défaut), toutes les sessions
 * du compte (« global ») ou toutes les autres (« others »).
 */
export async function POST(request: Request) {
  const body = await readJsonObject(request);
  const scope = body?.scope ?? "local";

  if (scope !== "local" && scope !== "global" && scope !== "others") {
    return errorResponse(400, "Portée de déconnexion invalide.");
  }

  const supabase = await createClient();
  const { error } = await supabase.auth.signOut({ scope });

  if (error) {
    return errorResponse(500, "La déconnexion a échoué.");
  }

  return jsonResponse({ signed_out: true });
}
