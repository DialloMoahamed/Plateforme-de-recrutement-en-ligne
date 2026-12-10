/**
 * Rendu des modèles de messages (versionnés en base).
 *
 * Seules les variables de la liste blanche sont acceptées : un modèle
 * qui référence une autre variable est refusé au rendu (jamais d'accès
 * à des données arbitraires). Les valeurs sont échappées dans la partie
 * HTML ; les retours à la ligne sont retirés de l'objet (injection
 * d'en-têtes).
 */

export const TEMPLATE_VARIABLES = [
  "message",
  "offer_title",
  "offer_reference",
] as const;

export type TemplateVariable = (typeof TEMPLATE_VARIABLES)[number];

export type TemplateVariables = Record<TemplateVariable, string>;

export type NotificationTemplate = {
  version: number;
  subject: string | null;
  body_text: string;
  body_html: string | null;
};

export type RenderedMessage = {
  subject: string | null;
  text: string;
  html: string | null;
};

export class TemplateRenderError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TemplateRenderError";
  }
}

const PLACEHOLDER = /\{\{\s*([a-z_]+)\s*\}\}/g;

const ALLOWED = new Set<string>(TEMPLATE_VARIABLES);

export function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (character) => {
    switch (character) {
      case "&":
        return "&amp;";
      case "<":
        return "&lt;";
      case ">":
        return "&gt;";
      case '"':
        return "&quot;";
      default:
        return "&#39;";
    }
  });
}

function fill(
  source: string,
  variables: TemplateVariables,
  transform: (value: string) => string,
): string {
  return source.replace(PLACEHOLDER, (_match, name: string) => {
    if (!ALLOWED.has(name)) {
      throw new TemplateRenderError(`Variable de modèle non autorisée : ${name}`);
    }

    return transform(variables[name as TemplateVariable]);
  });
}

export function renderTemplate(
  template: NotificationTemplate,
  variables: TemplateVariables,
): RenderedMessage {
  const subject =
    template.subject === null
      ? null
      : fill(template.subject, variables, (value) =>
          value.replace(/[\r\n]+/g, " "),
        )
          .replace(/[\r\n]+/g, " ")
          .trim();

  return {
    subject,
    text: fill(template.body_text, variables, (value) => value),
    html:
      template.body_html === null
        ? null
        : fill(template.body_html, variables, escapeHtml),
  };
}

function textFromPayload(
  payload: Record<string, unknown> | null,
  key: string,
  fallback: string,
): string {
  const value = payload?.[key];

  return typeof value === "string" && value.trim() ? value.trim() : fallback;
}

/** Variables du modèle, tirées de la charge utile figée de la tâche. */
export function variablesFromPayload(
  payload: Record<string, unknown> | null,
): TemplateVariables {
  return {
    message: textFromPayload(
      payload,
      "public_message",
      "Le statut de votre candidature a été mis à jour.",
    ),
    offer_title: textFromPayload(payload, "offer_title", "Offre de recrutement"),
    offer_reference: textFromPayload(payload, "offer_reference", "—"),
  };
}
