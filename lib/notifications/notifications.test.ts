import assert from "node:assert/strict";
import test from "node:test";

import {
  TemplateRenderError,
  renderTemplate,
  variablesFromPayload,
} from "./templates.ts";
import {
  parseReceipt,
  signReceipt,
  verifyReceiptSignature,
} from "./receipts.ts";
import { classifySmtpError } from "./providers/smtp-errors.ts";
import { ProviderError } from "./providers/types.ts";

const SECRET = "x".repeat(40);

const variables = {
  message: "Bonjour <b>&\"'",
  offer_title: "Administrateur\r\ncivil",
  offer_reference: "REF-1",
};

test("rendu : texte brut, HTML échappé, objet sans retour à la ligne", () => {
  const out = renderTemplate(
    {
      version: 1,
      subject: "Statut — {{offer_title}} — {{ offer_reference }}",
      body_text: "{{message}}",
      body_html: "<p>{{message}}</p>",
    },
    variables,
  );

  assert.equal(out.text, "Bonjour <b>&\"'");
  assert.equal(out.html, "<p>Bonjour &lt;b&gt;&amp;&quot;&#39;</p>");
  assert.equal(out.subject, "Statut — Administrateur civil — REF-1");
});

test("rendu : variable hors liste blanche refusée", () => {
  assert.throws(
    () =>
      renderTemplate(
        { version: 1, subject: "x", body_text: "{{secret_key}}", body_html: null },
        variables,
      ),
    TemplateRenderError,
  );
});

test("rendu : SMS sans objet ni HTML", () => {
  const out = renderTemplate(
    { version: 1, subject: null, body_text: "Réf {{offer_reference}}", body_html: null },
    variables,
  );

  assert.equal(out.subject, null);
  assert.equal(out.html, null);
  assert.equal(out.text, "Réf REF-1");
});

test("variables : valeurs par défaut sans charge utile", () => {
  const values = variablesFromPayload(null);

  assert.equal(values.offer_reference, "—");
  assert.ok(values.message.length > 0);
});

test("accusé : signature valide, altérée, expirée, secret trop court", () => {
  const body = JSON.stringify({ a: 1 });
  const now = 1_800_000_000;
  const timestamp = String(now);
  const signature = `sha256=${signReceipt(SECRET, timestamp, body)}`;

  const base = { secret: SECRET, timestamp, signature, rawBody: body, nowSeconds: now };

  assert.equal(verifyReceiptSignature(base), true);
  assert.equal(verifyReceiptSignature({ ...base, rawBody: body + " " }), false);
  assert.equal(verifyReceiptSignature({ ...base, nowSeconds: now + 301 }), false);
  assert.equal(verifyReceiptSignature({ ...base, secret: "court" }), false);
  assert.equal(verifyReceiptSignature({ ...base, signature: null }), false);
  assert.equal(verifyReceiptSignature({ ...base, signature: "sha256=zz" }), false);
});

test("accusé : validation du corps", () => {
  const valid = {
    provider: "acme-sms",
    provider_message_id: "m-1",
    event: "delivered",
    occurred_at: "2026-12-09T10:00:00Z",
  };

  const ok = parseReceipt(valid);
  assert.equal(ok.ok, true);

  assert.equal(parseReceipt({ ...valid, event: "opened" }).ok, false);
  assert.equal(parseReceipt({ ...valid, provider: "Bad Name" }).ok, false);
  assert.equal(parseReceipt({ ...valid, occurred_at: "pas une date" }).ok, false);
  assert.equal(parseReceipt({ ...valid, metadata: [] }).ok, false);
  assert.equal(parseReceipt("x").ok, false);
});

test("SMTP : classification des erreurs", () => {
  assert.equal(classifySmtpError({ code: "EAUTH" }).kind, "permanent");
  assert.equal(classifySmtpError({ code: "EENVELOPE", responseCode: 550 }).kind, "permanent");
  assert.equal(classifySmtpError({ code: "EPROTOCOL", responseCode: 451 }).kind, "not_sent");
  assert.equal(classifySmtpError({ code: "ECONNREFUSED" }).kind, "not_sent");
  assert.equal(classifySmtpError({ code: "ETIMEDOUT" }).kind, "unknown");
  assert.equal(classifySmtpError({ code: "ESOCKET" }).kind, "unknown");
  assert.equal(classifySmtpError(new Error("inconnue")).kind, "unknown");

  const existing = new ProviderError("X", "permanent", "m");
  assert.equal(classifySmtpError(existing), existing);
});
