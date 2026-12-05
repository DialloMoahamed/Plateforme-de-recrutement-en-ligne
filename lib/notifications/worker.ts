
import "server-only";

import { randomUUID } from "node:crypto";
import nodemailer, { type Transporter } from "nodemailer";
import type { SupabaseClient } from "@supabase/supabase-js";

import { createSupabaseAdminClient } from "@/lib/supabase/admin";

type NotificationJob = {
  id: string;
  candidate_id: string;
  application_id: string;
  event_type: string;
  application_status: string;
  channel: string;
  recipient_address: string;
  template_key: string;
  payload: Record<string, unknown> | null;
  attempt_count: number;
  max_attempts: number;
};

type FailureDetails = {
  code: string;
  message: string;
  retryable: boolean;
};

export type WorkerSummary = {
  claimed: number;
  emailSent: number;
  smsSimulated: number;
  failed: number;
  persistenceErrors: number;
};

type AdminClient = SupabaseClient;

class NotificationProcessingError extends Error {
  constructor(
    public readonly errorCode: string,
    public readonly retryable: boolean,
    message: string,
  ) {
    super(message);
    this.name = "NotificationProcessingError";
  }
}

const STATUS_LABELS: Record<string, string> = {
  submitted: "Candidature reçue",
  under_review: "Dossier en cours d'examen",
  shortlisted: "Candidature présélectionnée",
  waitlisted: "Candidature sur liste d'attente",
  accepted: "Candidature retenue",
  rejected: "Décision concernant votre candidature",
};

function getPayloadText(
  payload: Record<string, unknown> | null,
  key: string,
  fallback: string,
): string {
  const value = payload?.[key];

  return typeof value === "string" && value.trim()
    ? value.trim()
    : fallback;
}

function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (character) => {
    const entities: Record<string, string> = {
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      '"': "&quot;",
      "'": "&#39;",
    };

    return entities[character] ?? character;
  });
}

function createEmailContent(job: NotificationJob) {
  const payload = job.payload;

  const offerTitle = getPayloadText(
    payload,
    "offer_title",
    "Offre de recrutement",
  );

  const offerReference = getPayloadText(
    payload,
    "offer_reference",
    "",
  );

  const statusMessage = getPayloadText(
    payload,
    "public_message",
    "Le statut de votre candidature a été mis à jour.",
  );

  const statusLabel =
    STATUS_LABELS[job.application_status] ??
    "Mise à jour de votre candidature";

  const subject = offerReference
    ? `${statusLabel} — ${offerReference}`
    : statusLabel;

  const text = [
    "Bonjour,",
    "",
    statusMessage,
    "",
    `Offre : ${offerTitle}`,
    offerReference ? `Référence : ${offerReference}` : "",
    "",
    "Ce message est envoyé automatiquement par la plateforme de recrutement.",
  ]
    .filter(Boolean)
    .join("\n");

  const html = `
    <!doctype html>
    <html lang="fr">
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>${escapeHtml(subject)}</title>
      </head>
      <body style="font-family: Arial, sans-serif; color: #222; line-height: 1.6;">
        <main style="max-width: 600px; margin: 24px auto; padding: 24px;">
          <h2>${escapeHtml(statusLabel)}</h2>
          <p>Bonjour,</p>
          <p>${escapeHtml(statusMessage)}</p>
          <p>
            <strong>Offre :</strong>
            ${escapeHtml(offerTitle)}
          </p>
          ${
            offerReference
              ? `<p><strong>Référence :</strong> ${escapeHtml(offerReference)}</p>`
              : ""
          }
          <hr>
          <p style="font-size: 12px; color: #666;">
            Ce message est envoyé automatiquement par la plateforme de recrutement.
            Merci de ne pas répondre à cet e-mail.
          </p>
        </main>
      </body>
    </html>
  `;

  return { subject, text, html };
}

function createSmtpTransporter(): Transporter {
  const host = process.env.SMTP_HOST;
  const port = Number(process.env.SMTP_PORT ?? "54325");
  const secure = process.env.SMTP_SECURE === "true";

  const user = process.env.SMTP_USER;
  const password = process.env.SMTP_PASSWORD;

  if (!host) {
    throw new NotificationProcessingError(
      "SMTP_CONFIGURATION_ERROR",
      false,
      "SMTP_HOST is not configured.",
    );
  }

  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new NotificationProcessingError(
      "SMTP_CONFIGURATION_ERROR",
      false,
      "SMTP_PORT is invalid.",
    );
  }

  if (Boolean(user) !== Boolean(password)) {
    throw new NotificationProcessingError(
      "SMTP_CONFIGURATION_ERROR",
      false,
      "SMTP_USER and SMTP_PASSWORD must be configured together.",
    );
  }

  if (
    process.env.NODE_ENV === "production" &&
    (!user || !password)
  ) {
    throw new NotificationProcessingError(
      "SMTP_CONFIGURATION_ERROR",
      false,
      "SMTP authentication is required in production.",
    );
  }

  return nodemailer.createTransport({
    host,
    port,
    secure,
    ...(user && password
      ? { auth: { user, pass: password } }
      : {}),
    connectionTimeout: 10_000,
    greetingTimeout: 10_000,
    socketTimeout: 20_000,
  });
}

function describeProviderError(error: unknown): FailureDetails {
  if (error instanceof NotificationProcessingError) {
    return {
      code: error.errorCode,
      message: error.message,
      retryable: error.retryable,
    };
  }

  const candidate =
    error && typeof error === "object"
      ? (error as {
          code?: unknown;
          responseCode?: unknown;
        })
      : {};

  const providerCode =
    typeof candidate.code === "string"
      ? candidate.code.slice(0, 100)
      : "SMTP_SEND_FAILED";

  const responseCode =
    typeof candidate.responseCode === "number"
      ? candidate.responseCode
      : null;

  const permanentCodes = new Set([
    "EAUTH",
    "EENVELOPE",
    "EMESSAGE",
    "EINVALID",
  ]);

  const retryable =
    !permanentCodes.has(providerCode) &&
    !(responseCode !== null && responseCode >= 500);

  let message = "The SMTP delivery attempt failed.";

  if (providerCode === "EAUTH") {
    message = "SMTP authentication failed.";
  } else if (responseCode !== null && responseCode >= 500) {
    message = `SMTP server rejected the message (response ${responseCode}).`;
  } else if (
    providerCode === "ETIMEDOUT" ||
    providerCode === "ECONNECTION" ||
    providerCode === "ESOCKET"
  ) {
    message = `SMTP transport unavailable (${providerCode}).`;
  }

  return {
    code: providerCode,
    message,
    retryable,
  };
}

async function recordFailure(
  supabase: AdminClient,
  job: NotificationJob,
  workerId: string,
  provider: string,
  details: FailureDetails,
  summary: WorkerSummary,
): Promise<void> {
  const { error } = await supabase.rpc("fail_notification_job", {
    p_notification_id: job.id,
    p_worker_id: workerId,
    p_provider: provider,
    p_error_code: details.code,
    p_error_message: details.message,
    p_response_metadata: {
      channel: job.channel,
      template_key: job.template_key,
    },
    p_retryable: details.retryable,
  });

  if (error) {
    summary.persistenceErrors += 1;
    return;
  }

  summary.failed += 1;
}


async function processEmailJob(
  supabase: AdminClient,
  job: NotificationJob,
  workerId: string,
  transporter: Transporter | null,
  transporterError: unknown,
  summary: WorkerSummary,
): Promise<void> {
  let providerMessageId: string | null = null;
  let acceptedCount = 0;
  let rejectedCount = 0;

  try {
    if (transporterError) {
      throw transporterError;
    }

    if (!transporter) {
      throw new NotificationProcessingError(
        "SMTP_CONFIGURATION_ERROR",
        false,
        "SMTP transporter is unavailable.",
      );
    }

    const emailFrom = process.env.EMAIL_FROM;

    if (!emailFrom) {
      throw new NotificationProcessingError(
        "SMTP_CONFIGURATION_ERROR",
        false,
        "EMAIL_FROM is not configured.",
      );
    }

    const content = createEmailContent(job);

    // Le type du résultat est maintenant inféré directement
    // depuis la méthode Promise de Nodemailer.
    const info = await transporter.sendMail({
      from: emailFrom,
      to: job.recipient_address,
      subject: content.subject,
      text: content.text,
      html: content.html,
    });

    const accepted = Array.isArray(info.accepted)
      ? info.accepted
      : [];

    const rejected = Array.isArray(info.rejected)
      ? info.rejected
      : [];

    if (accepted.length === 0 || rejected.length > 0) {
      throw new NotificationProcessingError(
        "SMTP_RECIPIENT_REJECTED",
        false,
        "SMTP did not accept the notification recipient.",
      );
    }

    providerMessageId = info.messageId || null;
    acceptedCount = accepted.length;
    rejectedCount = rejected.length;

  } catch (error) {
    await recordFailure(
      supabase,
      job,
      workerId,
      "smtp",
      describeProviderError(error),
      summary,
    );

    return;
  }

  // Le fournisseur a accepté le message.
  // On enregistre maintenant ce résultat dans PostgreSQL.
  const { error: completionError } = await supabase.rpc(
    "complete_notification_job",
    {
      p_notification_id: job.id,
      p_worker_id: workerId,
      p_provider: "smtp",
      p_provider_message_id: providerMessageId,
      p_result: "sent",
      p_response_metadata: {
        accepted_count: acceptedCount,
        rejected_count: rejectedCount,
      },
    },
  );

  if (completionError) {
    summary.persistenceErrors += 1;
    return;
  }

  summary.emailSent += 1;
}


async function processSmsJob(
  supabase: AdminClient,
  job: NotificationJob,
  workerId: string,
  summary: WorkerSummary,
): Promise<void> {
  const smsProvider = process.env.SMS_PROVIDER?.trim().toLowerCase();

  // Le mode mock est interdit en production.
  if (process.env.NODE_ENV === "production" || smsProvider !== "mock") {
    await recordFailure(
      supabase,
      job,
      workerId,
      "sms",
      {
        code: "SMS_PROVIDER_NOT_CONFIGURED",
        message:
          "Aucun fournisseur SMS réel n'est configuré pour ce traitement.",
        retryable: false,
      },
      summary,
    );

    return;
  }

  // Simulation locale uniquement :
  // aucun SMS n'est envoyé à un numéro réel.
  const mockMessageId =
    `mock-${job.id}-${job.attempt_count}`;

  const { error } = await supabase.rpc(
    "complete_notification_job",
    {
      p_notification_id: job.id,
      p_worker_id: workerId,
      p_provider: "mock-sms",
      p_provider_message_id: mockMessageId,
      p_result: "sent",
      p_response_metadata: {
        simulated: true,
        delivery: "not_sent",
        environment: "local",
        explanation: "Aucun SMS réel n'a été envoyé.",
      },
    },
  );

  if (error) {
    summary.persistenceErrors += 1;
    return;
  }

  summary.smsSimulated += 1;
}


export async function runNotificationBatch(): Promise<WorkerSummary> {
  const supabase = createSupabaseAdminClient();

  const workerId = `notification-worker-${randomUUID()}`;

  const { data, error } = await supabase.rpc(
    "claim_notification_jobs",
    {
      p_limit: 20,
      p_worker_id: workerId,
    },
  );

  if (error) {
    throw new Error(
      `Unable to claim notification jobs: ${error.message}`,
    );
  }

  const jobs = (data ?? []) as NotificationJob[];

  const summary: WorkerSummary = {
    claimed: jobs.length,
    emailSent: 0,
    smsSimulated: 0,
    failed: 0,
    persistenceErrors: 0,
  };

  // Initialisation directe du transporteur SMTP.
  // On évite de modifier cette variable depuis une fonction interne,
  // ce qui posait problème à TypeScript.
  let transporter: Transporter | null = null;
  let transporterError: unknown = null;

  if (jobs.some((job) => job.channel === "email")) {
    try {
      transporter = createSmtpTransporter();
    } catch (error) {
      transporterError = error;
    }
  }

  try {
    for (const job of jobs) {
      if (job.channel === "email") {
        await processEmailJob(
          supabase,
          job,
          workerId,
          transporter,
          transporterError,
          summary,
        );
      } else if (job.channel === "sms") {
        await processSmsJob(
          supabase,
          job,
          workerId,
          summary,
        );
      } else {
        await recordFailure(
          supabase,
          job,
          workerId,
          "unknown",
          {
            code: "UNSUPPORTED_NOTIFICATION_CHANNEL",
            message: "Notification channel is not supported.",
            retryable: false,
          },
          summary,
        );
      }
    }
  } finally {
    if (transporter !== null) {
      transporter.close();
    }
  }

  return summary;
}

