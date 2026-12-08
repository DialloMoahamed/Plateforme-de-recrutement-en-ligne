/**
 * Règles de mot de passe (décision D24, PROVISOIRE : le cahier des
 * charges n'impose pas de règle). Doit rester alignée sur
 * `minimum_password_length` et `password_requirements` de
 * supabase/config.jsonc ; Supabase Auth applique la règle côté serveur
 * en dernier recours.
 */

export const PASSWORD_MIN_LENGTH = 10;
export const PASSWORD_MAX_LENGTH = 72; // limite bcrypt

export function validatePassword(value: unknown): string[] {
  if (typeof value !== "string") {
    return ["Le mot de passe est obligatoire."];
  }

  const problems: string[] = [];

  if (value.length < PASSWORD_MIN_LENGTH) {
    problems.push(
      `Au moins ${PASSWORD_MIN_LENGTH} caractères sont nécessaires.`,
    );
  }

  if (new TextEncoder().encode(value).length > PASSWORD_MAX_LENGTH) {
    problems.push(`Au plus ${PASSWORD_MAX_LENGTH} octets sont acceptés.`);
  }

  if (!/[a-z]/.test(value)) {
    problems.push("Une lettre minuscule est nécessaire.");
  }

  if (!/[A-Z]/.test(value)) {
    problems.push("Une lettre majuscule est nécessaire.");
  }

  if (!/\d/.test(value)) {
    problems.push("Un chiffre est nécessaire.");
  }

  return problems;
}
