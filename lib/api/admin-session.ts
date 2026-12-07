import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";

import { createClient } from "@/lib/supabase/server";

import { errorResponse } from "./http";

type AuthenticatedSession =
  | { ok: true; supabase: SupabaseClient; userId: string }
  | { ok: false; response: Response };

/**
 * Retourne un client Supabase lié à la session de l'appelant.
 *
 * Les permissions ne sont PAS vérifiées ici : elles le sont dans les
 * fonctions SQL (SECURITY DEFINER) et les politiques RLS, avec l'identité
 * du jeton de session. Cette fonction ne fait que refuser tôt les
 * requêtes sans session valide.
 *
 * getUser() valide le jeton auprès de Supabase Auth ; getSession() ne
 * doit jamais être utilisé pour une décision de sécurité côté serveur.
 */
export async function requireSession(): Promise<AuthenticatedSession> {
  const supabase = await createClient();

  const { data, error } = await supabase.auth.getUser();

  if (error || !data.user) {
    return {
      ok: false,
      response: errorResponse(401, "Authentification obligatoire."),
    };
  }

  return { ok: true, supabase, userId: data.user.id };
}
