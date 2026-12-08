import { requireSession } from "@/lib/api/admin-session";
import { errorResponse, jsonResponse, readJsonObject } from "@/lib/api/http";
import { validatePassword } from "@/lib/auth/password-policy";

/**
 * POST /api/auth/password   { password }
 *
 * Définit un nouveau mot de passe pour la session courante (session
 * ouverte par le lien de récupération, ou session normale). La règle de
 * mot de passe (D24 provisoire) est contrôlée ici et par Supabase Auth.
 */
export async function POST(request: Request) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const body = await readJsonObject(request);
  const problems = validatePassword(body?.password);

  if (problems.length > 0) {
    return jsonResponse(
      { error: "Mot de passe non conforme.", problems },
      422,
    );
  }

  const { error } = await session.supabase.auth.updateUser({
    password: body?.password as string,
  });

  if (error) {
    if (error.code === "same_password") {
      return errorResponse(
        422,
        "Le nouveau mot de passe doit être différent de l'ancien.",
      );
    }

    if (error.code === "weak_password") {
      return errorResponse(422, "Mot de passe trop faible.");
    }

    if (error.code === "reauthentication_needed") {
      return jsonResponse(
        {
          error: "Une nouvelle authentification est nécessaire.",
          code: "reauthentication_needed",
        },
        403,
      );
    }

    return errorResponse(400, "Le mot de passe n'a pas pu être modifié.");
  }

  return jsonResponse({ updated: true });
}
