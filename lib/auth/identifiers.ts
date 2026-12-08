/**
 * Normalisation et validation des coordonnées. Fichier pur (sans accès
 * serveur) pour pouvoir être testé directement.
 */

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const PHONE_PATTERN = /^\+?[1-9]\d{7,14}$/;

export function normalizeEmail(value: unknown): string | null {
  if (typeof value !== "string") {
    return null;
  }

  const email = value.trim().toLowerCase();

  if (email.length === 0 || email.length > 320 || !EMAIL_PATTERN.test(email)) {
    return null;
  }

  return email;
}

/** Accepte « +227 70 00 00 00 », « 22770000000 », etc. ; retourne chiffres avec « + » initial. */
export function normalizePhone(value: unknown): string | null {
  if (typeof value !== "string") {
    return null;
  }

  const compact = value.replace(/[\s().-]/g, "");

  if (!PHONE_PATTERN.test(compact)) {
    return null;
  }

  return compact.startsWith("+") ? compact : `+${compact}`;
}
