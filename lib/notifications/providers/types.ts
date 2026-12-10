/**
 * Contrat des adaptateurs de canaux. Le worker ne connaît que ces
 * interfaces : changer de fournisseur e-mail ou SMS revient à ajouter un
 * adaptateur et à l'enregistrer dans `registry.ts`.
 */

export type SendResult = {
  /** Nom du fournisseur, enregistré dans l'historique (ex. « smtp »). */
  provider: string;
  providerMessageId: string | null;
  /** true : aucun message réel n'a été émis (mode de démonstration). */
  simulated: boolean;
  metadata: Record<string, unknown>;
};

export type FailureKind =
  /** L'envoi n'a certainement pas eu lieu : nouvelle tentative sûre. */
  | "not_sent"
  /** Erreur définitive (adresse refusée, configuration) : pas de reprise. */
  | "permanent"
  /** L'issue est inconnue (délai dépassé en cours d'envoi) : pas de rejeu automatique. */
  | "unknown";

export class ProviderError extends Error {
  readonly code: string;
  readonly kind: FailureKind;

  constructor(code: string, kind: FailureKind, message: string) {
    super(message);
    this.name = "ProviderError";
    this.code = code;
    this.kind = kind;
  }
}

export type EmailMessage = {
  to: string;
  subject: string;
  text: string;
  html: string | null;
  /** Identifiant stable, dérivé de la tâche et de la tentative. */
  messageId: string;
};

export type SmsMessage = {
  to: string;
  text: string;
  /** Identifiant stable de la tâche, pour corréler les accusés. */
  reference: string;
};

export interface EmailProvider {
  readonly name: string;
  send(message: EmailMessage): Promise<SendResult>;
  close(): void;
}

export interface SmsProvider {
  readonly name: string;
  send(message: SmsMessage): Promise<SendResult>;
  close(): void;
}
