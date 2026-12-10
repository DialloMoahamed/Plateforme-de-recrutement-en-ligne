/**
 * Environnement d'exécution de l'application : local, demo ou production.
 *
 * NODE_ENV ne suffit pas : un site de démonstration hébergé tourne avec
 * NODE_ENV=production. APP_ENV distingue donc les trois environnements.
 *
 * Règle de sécurité : toute valeur absente (sur un hébergement) ou
 * inconnue est traitée comme « production », jamais comme un environnement
 * plus permissif.
 */

export type AppEnvironment = "local" | "demo" | "production";

type Env = Record<string, string | undefined>;

export function getAppEnvironment(env: Env = process.env): AppEnvironment {
  const raw = env.APP_ENV?.trim().toLowerCase();

  if (raw === "local" || raw === "demo" || raw === "production") {
    return raw;
  }

  if (raw) {
    return "production";
  }

  return env.NODE_ENV === "production" ? "production" : "local";
}

/** Les envois simulés (SMS fictifs) ne sont jamais autorisés en production. */
export function isSimulationAllowed(env: Env = process.env): boolean {
  return getAppEnvironment(env) !== "production";
}
