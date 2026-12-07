import "server-only";

import { createClient } from "@supabase/supabase-js";

/**
 * Client Supabase ANONYME, sans cookie ni session.
 *
 * Utilisé par les routes publiques : même si le visiteur est connecté,
 * la réponse ne dépend jamais de ses droits (une offre ou un document
 * non public reste invisible, y compris pour un administrateur).
 */
export function createSupabasePublicClient() {
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;

  if (!supabaseUrl || !publishableKey) {
    throw new Error("Les variables Supabase publiques sont manquantes.");
  }

  return createClient(supabaseUrl, publishableKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
}
