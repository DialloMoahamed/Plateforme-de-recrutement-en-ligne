import "server-only";

import { isSimulationAllowed } from "@/lib/config/environment";

import { SmtpEmailProvider } from "./smtp";
import { MockSmsProvider } from "./sms-mock";
import {
  ProviderError,
  type EmailProvider,
  type SmsProvider,
} from "./types";

/**
 * Sélection des adaptateurs par variables d'environnement.
 *
 *   EMAIL_PROVIDER = smtp (défaut)
 *   SMS_PROVIDER   = mock (simulation, interdite quand APP_ENV=production) | none
 *
 * Aucun fournisseur SMS réel n'est choisi tant que la décision D08 n'est
 * pas prise : toute autre valeur est refusée explicitement.
 */
export function createEmailProvider(
  env: NodeJS.ProcessEnv = process.env,
): EmailProvider {
  const name = (env.EMAIL_PROVIDER ?? "smtp").trim().toLowerCase();

  if (name === "smtp") {
    return new SmtpEmailProvider(env);
  }

  throw new ProviderError(
    "EMAIL_PROVIDER_UNKNOWN",
    "permanent",
    `Unknown EMAIL_PROVIDER: ${name}`,
  );
}

export function createSmsProvider(
  env: NodeJS.ProcessEnv = process.env,
): SmsProvider {
  const name = (env.SMS_PROVIDER ?? "none").trim().toLowerCase();

  if (name === "mock") {
    if (!isSimulationAllowed(env)) {
      throw new ProviderError(
        "SMS_PROVIDER_NOT_CONFIGURED",
        "permanent",
        "La simulation de SMS est interdite en production.",
      );
    }

    return new MockSmsProvider();
  }

  if (name === "none" || name === "") {
    throw new ProviderError(
      "SMS_PROVIDER_NOT_CONFIGURED",
      "permanent",
      "Aucun fournisseur SMS réel n'est configuré pour ce traitement.",
    );
  }

  throw new ProviderError(
    "SMS_PROVIDER_UNKNOWN",
    "permanent",
    `Unknown SMS_PROVIDER: ${name}`,
  );
}
