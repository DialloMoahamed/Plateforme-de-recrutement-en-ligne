import "server-only";

import type { SendResult, SmsMessage, SmsProvider } from "./types";

/**
 * Simulation de SMS pour l'environnement local et la démonstration.
 * AUCUN SMS réel n'est émis ; le résultat est marqué « simulated » et ne
 * pourra jamais être confirmé comme livré (contrainte en base).
 */
export class MockSmsProvider implements SmsProvider {
  readonly name = "mock-sms";

  async send(message: SmsMessage): Promise<SendResult> {
    return {
      provider: this.name,
      providerMessageId: `mock-${message.reference}`,
      simulated: true,
      metadata: {
        simulated: true,
        delivery: "not_sent",
        explanation: "Aucun SMS réel n'a été envoyé.",
      },
    };
  }

  close(): void {}
}
