import "server-only";

import { randomUUID } from "node:crypto";
import type { SupabaseClient } from "@supabase/supabase-js";

import { createSupabaseAdminClient } from "@/lib/supabase/admin";

import { createEmailProvider, createSmsProvider } from "./providers/registry";
import {
  ProviderError,
  type EmailProvider,
  type SendResult,
  type SmsProvider,
} from "./providers/types";
import {
  TemplateRenderError,
  renderTemplate,
  variablesFromPayload,
  type NotificationTemplate,
} from "./templates";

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
  smsSent: number;
  smsSimulated: number;
  failed: number;
  outcomeUnknown: number;
  persistenceErrors: number;
};

type AdminClient = SupabaseClient;

/** Taille d'un lot de réservation. */
const BATCH_SIZE = 20;

const PERSIST_ATTEMPTS = 3;

function sleep(milliseconds: number) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

function emptySummary(): WorkerSummary {
  return {
    claimed: 0,
    emailSent: 0,
    smsSent: 0,
    smsSimulated: 0,
    failed: 0,
    outcomeUnknown: 0,
    persistenceErrors: 0,
  };
}

/** Enregistre un résultat en base, avec quelques reprises (erreurs transitoires). */
async function persist(
  operation: () => PromiseLike<{ error: { message: string } | null }>,
): Promise<boolean> {
  for (let attempt = 1; attempt <= PERSIST_ATTEMPTS; attempt += 1) {
    const { error } = await operation();

    if (!error) {
      return true;
    }

    if (attempt < PERSIST_ATTEMPTS) {
      await sleep(200 * attempt * attempt);
    }
  }

  return false;
}

async function recordFailure(
  supabase: AdminClient,
  job: NotificationJob,
  workerId: string,
  provider: string,
  details: FailureDetails,
  summary: WorkerSummary,
): Promise<void> {
  const saved = await persist(() =>
    supabase.rpc("fail_notification_job", {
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
    }),
  );

  if (!saved) {
    summary.persistenceErrors += 1;
    return;
  }

  summary.failed += 1;

  if (details.code === "outcome_unknown") {
    summary.outcomeUnknown += 1;
  }
}

function failureFrom(error: unknown): { provider: string; details: FailureDetails } {
  if (error instanceof ProviderError) {
    // Issue inconnue : on n'autorise aucun rejeu automatique.
    if (error.kind === "unknown") {
      return {
        provider: "provider",
        details: {
          code: "outcome_unknown",
          message: `${error.code}: ${error.message}`.slice(0, 500),
          retryable: false,
        },
      };
    }

    return {
      provider: "provider",
      details: {
        code: error.code,
        message: error.message,
        retryable: error.kind === "not_sent",
      },
    };
  }

  if (error instanceof TemplateRenderError) {
    return {
      provider: "template",
      details: {
        code: "TEMPLATE_RENDER_ERROR",
        message: error.message,
        retryable: false,
      },
    };
  }

  return {
    provider: "worker",
    details: {
      code: "WORKER_UNEXPECTED_ERROR",
      message: "Unexpected error while processing the notification.",
      retryable: true,
    },
  };
}

async function loadTemplate(
  supabase: AdminClient,
  cache: Map<string, NotificationTemplate | null>,
  key: string,
  channel: string,
): Promise<NotificationTemplate | null> {
  const cacheKey = `${key}|${channel}`;

  if (cache.has(cacheKey)) {
    return cache.get(cacheKey) ?? null;
  }

  const { data, error } = await supabase
    .from("notification_templates")
    .select("version, subject, body_text, body_html")
    .eq("template_key", key)
    .eq("channel", channel)
    .eq("is_active", true)
    .maybeSingle();

  if (error) {
    throw new Error("Unable to load the notification template.");
  }

  cache.set(cacheKey, data ?? null);

  return data ?? null;
}

function emailDomain(): string {
  const from = process.env.EMAIL_FROM ?? "";
  const domain = from.split("@").pop()?.replace(/[>\s].*$/, "");

  return domain && /^[a-z0-9.-]+$/i.test(domain) ? domain : "notifications.local";
}

type Providers = {
  email: EmailProvider | null;
  emailError: unknown;
  sms: SmsProvider | null;
  smsError: unknown;
};

async function processJob(
  supabase: AdminClient,
  job: NotificationJob,
  workerId: string,
  providers: Providers,
  templates: Map<string, NotificationTemplate | null>,
  summary: WorkerSummary,
): Promise<void> {
  // 1. Modèle actif et rendu — avant tout envoi.
  let rendered;
  let templateVersion: number;

  try {
    const template = await loadTemplate(
      supabase,
      templates,
      job.template_key,
      job.channel,
    );

    if (!template) {
      throw new ProviderError(
        "TEMPLATE_NOT_FOUND",
        "permanent",
        "No active template for this notification.",
      );
    }

    templateVersion = template.version;
    rendered = renderTemplate(template, variablesFromPayload(job.payload));
  } catch (error) {
    const failure = failureFrom(error);
    await recordFailure(supabase, job, workerId, failure.provider, failure.details, summary);
    return;
  }

  // 2. Adaptateur du canal.
  const isEmail = job.channel === "email";
  const provider = isEmail ? providers.email : providers.sms;
  const providerError = isEmail ? providers.emailError : providers.smsError;

  if (!provider) {
    const failure = failureFrom(
      providerError ??
        new ProviderError(
          "UNSUPPORTED_NOTIFICATION_CHANNEL",
          "permanent",
          "Notification channel is not supported.",
        ),
    );
    await recordFailure(
      supabase,
      job,
      workerId,
      isEmail ? "email" : "sms",
      failure.details,
      summary,
    );
    return;
  }

  // 3. Marqueur « envoi démarré » : si on ne peut pas l'enregistrer, on
  //    n'envoie rien (la réservation expirera et sera reprise sans risque).
  const marked = await persist(() =>
    supabase.rpc("start_notification_send", {
      p_notification_id: job.id,
      p_worker_id: workerId,
      p_template_version: templateVersion,
    }),
  );

  if (!marked) {
    summary.persistenceErrors += 1;
    return;
  }

  // 4. Envoi réel (ou simulé).
  let result: SendResult;

  try {
    if (isEmail) {
      result = await (provider as EmailProvider).send({
        to: job.recipient_address,
        subject: rendered.subject ?? "Notification",
        text: rendered.text,
        html: rendered.html,
        messageId: `<${job.id}.${job.attempt_count}@${emailDomain()}>`,
      });
    } else {
      result = await (provider as SmsProvider).send({
        to: job.recipient_address,
        text: rendered.text,
        reference: `${job.id}-${job.attempt_count}`,
      });
    }
  } catch (error) {
    const failure = failureFrom(error);
    await recordFailure(supabase, job, workerId, provider.name, failure.details, summary);
    return;
  }

  // 5. Le fournisseur a répondu : on enregistre le résultat. En cas
  //    d'échec persistant, la tâche reste « processing » avec son marqueur
  //    et deviendra « outcome_unknown » (aucun doublon).
  const saved = await persist(() =>
    supabase.rpc("complete_notification_job", {
      p_notification_id: job.id,
      p_worker_id: workerId,
      p_provider: result.provider,
      p_provider_message_id: result.providerMessageId,
      p_result: "sent",
      p_response_metadata: result.metadata,
    }),
  );

  if (!saved) {
    summary.persistenceErrors += 1;
    return;
  }

  if (isEmail) {
    summary.emailSent += 1;
  } else if (result.simulated) {
    summary.smsSimulated += 1;
  } else {
    summary.smsSent += 1;
  }
}

/** Traite un lot ; retourne le résumé. */
export async function runNotificationBatch(): Promise<WorkerSummary> {
  const supabase = createSupabaseAdminClient();
  const workerId = `notification-worker-${randomUUID()}`;

  const { data, error } = await supabase.rpc("claim_notification_jobs", {
    p_limit: BATCH_SIZE,
    p_worker_id: workerId,
  });

  if (error) {
    throw new Error(`Unable to claim notification jobs: ${error.message}`);
  }

  const jobs = (data ?? []) as NotificationJob[];
  const summary = emptySummary();
  summary.claimed = jobs.length;

  const providers: Providers = {
    email: null,
    emailError: null,
    sms: null,
    smsError: null,
  };

  if (jobs.some((job) => job.channel === "email")) {
    try {
      providers.email = createEmailProvider();
    } catch (providerError) {
      providers.emailError = providerError;
    }
  }

  if (jobs.some((job) => job.channel === "sms")) {
    try {
      providers.sms = createSmsProvider();
    } catch (providerError) {
      providers.smsError = providerError;
    }
  }

  const templates = new Map<string, NotificationTemplate | null>();

  try {
    // Chaque tâche est isolée : l'échec d'un canal ou d'une tâche
    // n'empêche jamais le traitement des autres.
    for (const job of jobs) {
      try {
        await processJob(supabase, job, workerId, providers, templates, summary);
      } catch (unexpected) {
        console.error(
          "[notification-worker] Unexpected job error:",
          unexpected instanceof Error ? unexpected.message : "unknown",
        );
        const failure = failureFrom(unexpected);
        await recordFailure(
          supabase,
          job,
          workerId,
          failure.provider,
          failure.details,
          summary,
        );
      }
    }
  } finally {
    providers.email?.close();
    providers.sms?.close();
  }

  return summary;
}

/**
 * Traite plusieurs lots consécutifs tant que la file est pleine, dans la
 * limite du nombre de lots et du temps disponible (un appel planifié ne
 * doit pas dépasser la durée maximale de la fonction hébergée).
 */
export async function runNotificationBatches(options?: {
  maxBatches?: number;
  maxDurationMs?: number;
}): Promise<WorkerSummary & { batches: number }> {
  const maxBatches = options?.maxBatches ?? 5;
  const deadline = Date.now() + (options?.maxDurationMs ?? 40_000);
  const total = { ...emptySummary(), batches: 0 };

  while (total.batches < maxBatches && Date.now() < deadline) {
    const summary = await runNotificationBatch();

    total.batches += 1;
    total.claimed += summary.claimed;
    total.emailSent += summary.emailSent;
    total.smsSent += summary.smsSent;
    total.smsSimulated += summary.smsSimulated;
    total.failed += summary.failed;
    total.outcomeUnknown += summary.outcomeUnknown;
    total.persistenceErrors += summary.persistenceErrors;

    if (summary.claimed < BATCH_SIZE) {
      break;
    }
  }

  return total;
}
