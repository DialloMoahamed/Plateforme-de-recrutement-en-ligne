// Tests unitaires du module D : statuts, validation des requêtes, refus.
// Exécution : npm run test:unit
//
// Ces tests exercent la logique pure et un client RPC SIMULÉ. Ils ne
// remplacent ni les tests SQL (supabase/tests/module_d_status_decisions.sql)
// ni un test HTTP réel contre Next.js + Supabase.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import {
  ADMISSIBILITY_TARGETS,
  APPLICATION_STATUSES,
  REFUSAL_HTTP_STATUS,
  SELECTION_TARGETS,
  STATUS_LABELS_FR,
  isApplicationStatus,
  parseStatusChangeBody,
  runRead,
  runStatusChange,
  type RpcClient,
} from "./status.ts";

const UUID = "11111111-2222-3333-4444-555555555555";
const OPTIONS = { statusField: "new_status" as const };

function fakeClient(response: { data?: unknown; error?: unknown }) {
  const calls: Array<{ fn: string; args?: Record<string, unknown> }> = [];
  const client: RpcClient = {
    rpc: (fn, args) => {
      calls.push({ fn, args });
      return Promise.resolve({
        data: response.data ?? null,
        error: (response.error as never) ?? null,
      });
    },
  };
  return { client, calls };
}

test("nomenclature : neuf statuts officiels avec libellés français", () => {
  assert.deepEqual([...APPLICATION_STATUSES], [
    "draft", "submitted", "under_review", "admissible", "non_admissible",
    "shortlisted", "waitlisted", "accepted", "rejected",
  ]);
  for (const status of APPLICATION_STATUSES) {
    assert.ok(STATUS_LABELS_FR[status].length > 0);
  }
  assert.equal(STATUS_LABELS_FR.admissible, "Admissible");
  assert.equal(STATUS_LABELS_FR.non_admissible, "Non admissible");
  assert.equal(isApplicationStatus("admissible"), true);
  assert.equal(isApplicationStatus("approved"), false);
  assert.equal(isApplicationStatus(undefined), false);
});

test("nomenclature TypeScript = contrainte SQL de la migration", () => {
  const sql = readFileSync(
    new URL(
      "../../supabase/migrations/20261210090000_module_d_status_and_decisions.sql",
      import.meta.url,
    ),
    "utf8",
  );
  const block = sql.match(
    /add constraint applications_status_check\s+check \(\s+status in \(([^)]*)\)/,
  );
  assert.ok(block, "contrainte applications_status_check introuvable");
  const sqlStatuses = [...block[1].matchAll(/'([a-z_]+)'/g)].map((m) => m[1]);
  assert.deepEqual([...sqlStatuses].sort(), [...APPLICATION_STATUSES].sort());
});

test("cibles des routes spécialisées : disjointes, sans submitted/draft", () => {
  for (const status of ADMISSIBILITY_TARGETS) {
    assert.ok(!SELECTION_TARGETS.includes(status));
  }
  for (const status of [...ADMISSIBILITY_TARGETS, ...SELECTION_TARGETS]) {
    assert.ok(!["draft", "submitted", "under_review"].includes(status));
  }
});

test("validation : corps valide normalisé", () => {
  const result = parseStatusChangeBody(
    {
      new_status: "admissible",
      internal_reason: "  Pièces conformes  ",
      public_message: " Dossier recevable ",
      expected_status: "under_review",
      request_id: UUID.toUpperCase(),
    },
    OPTIONS,
  );
  assert.ok(result.ok);
  assert.deepEqual(result.value, {
    newStatus: "admissible",
    internalReason: "Pièces conformes",
    publicMessage: "Dossier recevable",
    expectedStatus: "under_review",
    requestId: UUID,
  });
});

test("validation : refus des corps invalides", () => {
  const cases: Array<[Record<string, unknown> | null, string]> = [
    [null, "corps absent"],
    [{}, "statut manquant"],
    [{ new_status: "approved" }, "statut inconnu"],
    [{ new_status: 42 }, "statut non textuel"],
    [{ new_status: "admissible", internal_reason: "ab" }, "motif trop court"],
    [{ new_status: "admissible", internal_reason: "x".repeat(2001) }, "motif trop long"],
    [{ new_status: "admissible", internal_reason: 12 }, "motif non textuel"],
    [{ new_status: "admissible", public_message: "m".repeat(2001) }, "message trop long"],
    [{ new_status: "admissible", expected_status: "zzz" }, "statut attendu inconnu"],
    [{ new_status: "admissible", request_id: "pas-un-uuid" }, "request_id invalide"],
    [{ new_status: "admissible", status: "accepted" }, "champ non reconnu"],
    [{ new_status: "admissible", candidate_id: UUID }, "champ non reconnu (candidat)"],
  ];
  for (const [body, label] of cases) {
    const result = parseStatusChangeBody(body, OPTIONS);
    assert.equal(result.ok, false, label);
  }
});

test("validation : motif vide ou blanc devient absent (la base décide)", () => {
  const result = parseStatusChangeBody(
    { new_status: "under_review", internal_reason: "   " },
    OPTIONS,
  );
  assert.ok(result.ok);
  assert.equal(result.value.internalReason, null);
});

test("validation : routes spécialisées restreignent les cibles", () => {
  const admissibility = {
    statusField: "decision" as const,
    allowedTargets: ADMISSIBILITY_TARGETS,
  };
  assert.ok(parseStatusChangeBody({ decision: "non_admissible", internal_reason: "Motif" }, admissibility).ok);
  assert.equal(parseStatusChangeBody({ decision: "accepted", internal_reason: "Motif" }, admissibility).ok, false);
  assert.equal(parseStatusChangeBody({ decision: "shortlisted", internal_reason: "Motif" }, admissibility).ok, false);
  const selection = { statusField: "decision" as const, allowedTargets: SELECTION_TARGETS };
  assert.ok(parseStatusChangeBody({ decision: "rejected", internal_reason: "Motif" }, selection).ok);
  assert.equal(parseStatusChangeBody({ decision: "admissible", internal_reason: "Motif" }, selection).ok, false);
  // Le champ de statut doit correspondre à la route.
  assert.equal(parseStatusChangeBody({ new_status: "rejected" }, selection).ok, false);
});

test("idempotence : l'en-tête Idempotency-Key sert de request_id", () => {
  const fromHeader = parseStatusChangeBody(
    { new_status: "under_review" },
    { ...OPTIONS, headerRequestId: UUID },
  );
  assert.ok(fromHeader.ok);
  assert.equal(fromHeader.value.requestId, UUID);

  const bodyWins = parseStatusChangeBody(
    { new_status: "under_review", request_id: "aaaaaaaa-2222-3333-4444-555555555555" },
    { ...OPTIONS, headerRequestId: UUID },
  );
  assert.ok(bodyWins.ok);
  assert.equal(bodyWins.value.requestId, "aaaaaaaa-2222-3333-4444-555555555555");

  assert.equal(
    parseStatusChangeBody({ new_status: "under_review" }, { ...OPTIONS, headerRequestId: "x" }).ok,
    false,
  );
});

test("changement de statut : paramètres transmis à la fonction SQL", async () => {
  const { client, calls } = fakeClient({
    data: { ok: true, new_status: "admissible", replayed: false },
  });
  const result = await runStatusChange(
    client,
    UUID,
    {
      newStatus: "admissible",
      internalReason: "Motif",
      publicMessage: null,
      expectedStatus: "under_review",
      requestId: null,
    },
    { ip: "10.0.0.0" },
  );
  assert.equal(result.kind, "response");
  assert.equal(result.kind === "response" && result.status, 200);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].fn, "change_application_status");
  assert.deepEqual(calls[0].args, {
    p_application_id: UUID,
    p_new_status: "admissible",
    p_internal_reason: "Motif",
    p_public_message: null,
    p_expected_status: "under_review",
    p_request_id: null,
    p_context: { ip: "10.0.0.0" },
  });
});

test("refus métier : code SQL traduit en statut HTTP", async () => {
  const expected: Record<string, number> = {
    not_found: 404,
    forbidden: 403,
    own_application: 403,
    stale_status: 409,
    already_in_status: 409,
    request_id_conflict: 409,
    transition_not_allowed: 422,
    reason_required: 422,
  };
  assert.deepEqual(REFUSAL_HTTP_STATUS, expected);

  for (const [code, status] of Object.entries(expected)) {
    const { client } = fakeClient({ data: { ok: false, code, message: "Refus." } });
    const result = await runStatusChange(
      client,
      UUID,
      { newStatus: "admissible", internalReason: "Motif", publicMessage: null, expectedStatus: null, requestId: null },
      {},
    );
    assert.ok(result.kind === "response");
    assert.equal(result.status, status, code);
    assert.deepEqual(result.body, { error: "Refus.", code });
  }
});

test("refus de code inconnu : 422 sans détail interne", async () => {
  const { client } = fakeClient({ data: { ok: false, code: "nouveau_code" } });
  const result = await runStatusChange(
    client, UUID,
    { newStatus: "admissible", internalReason: "Motif", publicMessage: null, expectedStatus: null, requestId: null },
    {},
  );
  assert.ok(result.kind === "response");
  assert.equal(result.status, 422);
});

test("erreur de base : renvoyée à la couche HTTP, jamais détaillée ici", async () => {
  const { client } = fakeClient({ error: { code: "28000", message: "Authentification obligatoire." } });
  const result = await runStatusChange(
    client, UUID,
    { newStatus: "admissible", internalReason: "Motif", publicMessage: null, expectedStatus: null, requestId: null },
    {},
  );
  assert.equal(result.kind, "db_error");
});

test("demande répétée : le rejeu renvoyé par la base reste un succès 200", async () => {
  const { client } = fakeClient({ data: { ok: true, replayed: true } });
  const result = await runStatusChange(
    client, UUID,
    { newStatus: "admissible", internalReason: "Motif", publicMessage: null, expectedStatus: null, requestId: UUID },
    {},
  );
  assert.ok(result.kind === "response");
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, { ok: true, replayed: true });
});

test("lectures : bonne fonction SQL et refus converti en 404 uniforme", async () => {
  const kinds = [
    ["status-history", "get_application_status_history"],
    ["decisions", "get_application_decisions"],
    ["my-status-history", "get_my_application_status_history"],
    ["transitions", "list_application_status_transitions"],
  ] as const;

  for (const [kind, fn] of kinds) {
    const ok = fakeClient({ data: { items: [] } });
    const result = await runRead(ok.client, kind, kind === "transitions" ? null : UUID, {});
    assert.equal(ok.calls[0].fn, fn);
    assert.ok(result.kind === "response");
    assert.equal(result.status, 200);

    const denied = fakeClient({ data: { _access: "denied" } });
    const refusal = await runRead(denied.client, kind, UUID, {});
    assert.ok(refusal.kind === "response");
    assert.equal(refusal.status, 404);
    assert.deepEqual(refusal.body, { error: "Candidature introuvable.", code: "not_found" });
  }
});

test("lecture candidat : aucun contexte d'audit ni identifiant d'agent transmis", async () => {
  const { client, calls } = fakeClient({ data: { items: [] } });
  await runRead(client, "my-status-history", UUID, { ip: "10.0.0.0" });
  assert.deepEqual(calls[0].args, { p_application_id: UUID });
});
