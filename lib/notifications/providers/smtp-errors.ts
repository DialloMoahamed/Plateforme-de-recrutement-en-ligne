import { ProviderError } from "./types.ts";

/** Codes pour lesquels le message n'a certainement pas été accepté. */
const NOT_SENT_CODES = new Set([
  "ECONNECTION",
  "ECONNREFUSED",
  "ENOTFOUND",
  "EDNS",
  "EHOSTUNREACH",
  "ENETUNREACH",
]);

/** Codes où la coupure a pu survenir pendant la transmission. */
const UNKNOWN_CODES = new Set(["ETIMEDOUT", "ESOCKET", "ECONNRESET", "EPIPE"]);

/** Erreurs définitives : inutile de réessayer. */
const PERMANENT_CODES = new Set(["EAUTH", "EENVELOPE", "EMESSAGE", "EINVALID"]);

export function configurationError(message: string): ProviderError {
  return new ProviderError("SMTP_CONFIGURATION_ERROR", "permanent", message);
}

export function classifySmtpError(error: unknown): ProviderError {
  if (error instanceof ProviderError) {
    return error;
  }

  const candidate =
    error && typeof error === "object"
      ? (error as { code?: unknown; responseCode?: unknown })
      : {};

  const code =
    typeof candidate.code === "string"
      ? candidate.code.slice(0, 100)
      : "SMTP_SEND_FAILED";

  const responseCode =
    typeof candidate.responseCode === "number" ? candidate.responseCode : null;

  if (PERMANENT_CODES.has(code) || (responseCode !== null && responseCode >= 500)) {
    return new ProviderError(
      code,
      "permanent",
      responseCode !== null
        ? `SMTP server rejected the message (response ${responseCode}).`
        : "SMTP delivery was permanently refused.",
    );
  }

  if (responseCode !== null && responseCode >= 400) {
    return new ProviderError(
      code,
      "not_sent",
      `SMTP server temporarily refused the message (response ${responseCode}).`,
    );
  }

  if (UNKNOWN_CODES.has(code)) {
    return new ProviderError(
      code,
      "unknown",
      `SMTP connection interrupted during delivery (${code}): outcome unknown.`,
    );
  }

  if (NOT_SENT_CODES.has(code)) {
    return new ProviderError(
      code,
      "not_sent",
      `SMTP transport unavailable (${code}).`,
    );
  }

  // Erreur inconnue : on ne prend pas le risque d'un doublon.
  return new ProviderError(
    code,
    "unknown",
    "The SMTP delivery attempt failed with an unclassified error.",
  );
}

