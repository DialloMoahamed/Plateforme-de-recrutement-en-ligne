import "server-only";

import nodemailer, { type Transporter } from "nodemailer";

import { classifySmtpError, configurationError } from "./smtp-errors";
import {
  ProviderError,
  type EmailMessage,
  type EmailProvider,
  type SendResult,
} from "./types";

export class SmtpEmailProvider implements EmailProvider {
  readonly name = "smtp";

  private readonly transporter: Transporter;
  private readonly from: string;

  constructor(env: NodeJS.ProcessEnv = process.env) {
    const host = env.SMTP_HOST;
    const port = Number(env.SMTP_PORT ?? "54325");
    const user = env.SMTP_USER;
    const password = env.SMTP_PASSWORD;

    if (!host) {
      throw configurationError("SMTP_HOST is not configured.");
    }

    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw configurationError("SMTP_PORT is invalid.");
    }

    if (Boolean(user) !== Boolean(password)) {
      throw configurationError(
        "SMTP_USER and SMTP_PASSWORD must be configured together.",
      );
    }

    if (env.NODE_ENV === "production" && (!user || !password)) {
      throw configurationError("SMTP authentication is required in production.");
    }

    if (!env.EMAIL_FROM) {
      throw configurationError("EMAIL_FROM is not configured.");
    }

    this.from = env.EMAIL_FROM;

    this.transporter = nodemailer.createTransport({
      host,
      port,
      secure: env.SMTP_SECURE === "true",
      ...(user && password ? { auth: { user, pass: password } } : {}),
      connectionTimeout: 10_000,
      greetingTimeout: 10_000,
      socketTimeout: 20_000,
    });
  }

  async send(message: EmailMessage): Promise<SendResult> {
    let info;

    try {
      info = await this.transporter.sendMail({
        from: this.from,
        to: message.to,
        subject: message.subject,
        text: message.text,
        ...(message.html ? { html: message.html } : {}),
        messageId: message.messageId,
      });
    } catch (error) {
      throw classifySmtpError(error);
    }

    const accepted = Array.isArray(info.accepted) ? info.accepted : [];
    const rejected = Array.isArray(info.rejected) ? info.rejected : [];

    if (accepted.length === 0 || rejected.length > 0) {
      throw new ProviderError(
        "SMTP_RECIPIENT_REJECTED",
        "permanent",
        "SMTP did not accept the notification recipient.",
      );
    }

    return {
      provider: this.name,
      providerMessageId: info.messageId || message.messageId,
      simulated: false,
      metadata: {
        accepted_count: accepted.length,
        rejected_count: rejected.length,
      },
    };
  }

  close(): void {
    this.transporter.close();
  }
}
