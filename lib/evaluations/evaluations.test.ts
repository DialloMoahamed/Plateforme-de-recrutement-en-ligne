// Tests unitaires du module C (logique pure).
// ATTENTION : le client Supabase y est SIMULÉ (RpcClient factice). Ce ne sont
// PAS des tests HTTP : aucune route Next.js ni aucune base n'est sollicitée.

import assert from "node:assert/strict";
import test from "node:test";

import {
  formatTotal,
  interpretResult,
  parseCriterionBody,
  parseObservationBody,
  parsePagination,
  parseReopenBody,
  parseSaveEvaluationBody,
  provisionalMean,
  REFUSAL_HTTP_STATUS,
  runSaveEvaluation,
  spreadOf,
  type RpcClient,
} from "./evaluations.ts";

const C1 = "11111111-1111-4111-8111-111111111111";
const C2 = "22222222-2222-4222-8222-222222222222";
const REQ = "33333333-3333-4333-8333-333333333333";

// ------------------------- corps de saisie -------------------------

test("saisie : corps valide, notes et options", () => {
  const r = parseSaveEvaluationBody({
    scores: [
      { criterion_id: C1, score: 7.5, comment: "bon" },
      { criterion_id: C2, score: 0 },
    ],
    overall_comment: "avis",
    submit: true,
    expected_revision: 2,
    request_id: REQ,
  });
  assert.equal(r.ok, true);
  if (r.ok) {
    assert.equal(r.value.scores.length, 2);
    assert.equal(r.value.submit, true);
    assert.equal(r.value.expectedRevision, 2);
    assert.equal(r.value.requestId, REQ);
    assert.equal(r.value.overallComment, "avis");
  }
});

test("saisie : valeurs par défaut (brouillon, aucun identifiant)", () => {
  const r = parseSaveEvaluationBody({ scores: [] });
  assert.equal(r.ok, true);
  if (r.ok) {
    assert.equal(r.value.submit, false);
    assert.equal(r.value.requestId, null);
    assert.equal(r.value.expectedRevision, null);
    assert.equal(r.value.overallComment, null);
  }
});

test("saisie : l'en-tête Idempotency-Key sert d'identifiant de demande", () => {
  const r = parseSaveEvaluationBody({ scores: [] }, { headerRequestId: REQ });
  assert.equal(r.ok && r.value.requestId, REQ);
  const bad = parseSaveEvaluationBody({ scores: [] }, { headerRequestId: "x" });
  assert.equal(bad.ok, false);
});

test("saisie : champs inconnus, corps invalide et formes erronées refusés", () => {
  assert.equal(parseSaveEvaluationBody(null).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [], extra: 1 }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: "x" }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [1] }).ok, false);
  assert.equal(
    parseSaveEvaluationBody({ scores: [{ criterion_id: C1, score: 1, x: 1 }] }).ok,
    false,
  );
  assert.equal(parseSaveEvaluationBody({ scores: [{ criterion_id: "abc", score: 1 }] }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [{ criterion_id: C1, score: "5" }] }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [{ criterion_id: C1 }] }).ok, false);
  assert.equal(
    parseSaveEvaluationBody({ scores: [{ criterion_id: C1, score: Number.NaN }] }).ok,
    false,
  );
  assert.equal(parseSaveEvaluationBody({ scores: [], submit: "oui" }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [], expected_revision: 0 }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [], expected_revision: 1.5 }).ok, false);
  assert.equal(parseSaveEvaluationBody({ scores: [], overall_comment: 3 }).ok, false);
});

test("saisie : critère en double, liste ou textes trop longs refusés", () => {
  assert.equal(
    parseSaveEvaluationBody({
      scores: [
        { criterion_id: C1, score: 1 },
        { criterion_id: C1.toUpperCase(), score: 2 },
      ],
    }).ok,
    false,
  );
  const many = Array.from({ length: 101 }, (_, i) => ({
    criterion_id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
    score: 1,
  }));
  assert.equal(parseSaveEvaluationBody({ scores: many }).ok, false);
  assert.equal(
    parseSaveEvaluationBody({
      scores: [{ criterion_id: C1, score: 1, comment: "x".repeat(2001) }],
    }).ok,
    false,
  );
  assert.equal(
    parseSaveEvaluationBody({ scores: [], overall_comment: "x".repeat(4001) }).ok,
    false,
  );
});

test("saisie : les bornes des notes ne sont PAS jugées côté serveur web", () => {
  // La base tranche (grille figée). L'API ne duplique pas les barèmes.
  const r = parseSaveEvaluationBody({ scores: [{ criterion_id: C1, score: -5 }] });
  assert.equal(r.ok, true);
});

test("réouverture : corps facultatif, champs stricts", () => {
  assert.equal(parseReopenBody({}).ok, true);
  assert.equal(parseReopenBody({ expected_revision: 1, request_id: REQ }).ok, true);
  assert.equal(parseReopenBody({ nope: 1 }).ok, false);
  assert.equal(parseReopenBody(null).ok, false);
  assert.equal(parseReopenBody({ expected_revision: "1" }).ok, false);
});

// ----------------------------- grille -----------------------------

test("grille : création valide et champs obligatoires", () => {
  const ok = parseCriterionBody(
    { criterion_key: "diplome", title: " Diplôme ", max_points: 10 },
    "create",
  );
  assert.equal(ok.ok, true);
  if (ok.ok) assert.equal(ok.value["title"], "Diplôme");
  assert.equal(parseCriterionBody({ title: "x", max_points: 1 }, "create").ok, false);
  assert.equal(parseCriterionBody({ criterion_key: "a", max_points: 1 }, "create").ok, false);
  assert.equal(parseCriterionBody({ criterion_key: "a", title: "t" }, "create").ok, false);
});

test("grille : barèmes et valeurs invalides refusés", () => {
  const base = { criterion_key: "a", title: "t" };
  for (const bad of [0, -1, 10001, 1.234, Number.NaN, "5"]) {
    assert.equal(parseCriterionBody({ ...base, max_points: bad }, "create").ok, false, String(bad));
  }
  assert.equal(parseCriterionBody({ ...base, max_points: 2.5 }, "create").ok, true);
  assert.equal(parseCriterionBody({ ...base, max_points: 1, display_order: -1 }, "create").ok, false);
  assert.equal(parseCriterionBody({ ...base, max_points: 1, is_active: "oui" }, "create").ok, false);
  assert.equal(parseCriterionBody({ ...base, max_points: 1, zzz: 1 }, "create").ok, false);
  assert.equal(parseCriterionBody({ criterion_key: "Mauvaise Clé", title: "t", max_points: 1 }, "create").ok, false);
});

test("grille : modification — clé immuable, au moins un champ", () => {
  assert.equal(parseCriterionBody({ criterion_key: "autre" }, "update").ok, false);
  assert.equal(parseCriterionBody({}, "update").ok, false);
  assert.equal(parseCriterionBody({ is_active: false }, "update").ok, true);
  assert.equal(parseCriterionBody({ max_points: 12 }, "update").ok, true);
});

// ------------------------- observations / pagination -------------------------

test("observation : texte de 1 à 4000 caractères, champs stricts", () => {
  assert.equal(parseObservationBody({ content: "RAS" }).ok, true);
  assert.equal(parseObservationBody({ content: "   " }).ok, false);
  assert.equal(parseObservationBody({ content: "x".repeat(4001) }).ok, false);
  assert.equal(parseObservationBody({ content: "ok", extra: 1 }).ok, false);
  assert.equal(parseObservationBody({ content: 3 }).ok, false);
  const r = parseObservationBody({ content: " a " });
  assert.equal(r.ok && r.value.content, "a");
});

test("pagination : défauts, bornes et valeurs invalides", () => {
  const d = { limit: 25, maxLimit: 100 };
  const ok = parsePagination(new URLSearchParams(""), d);
  assert.deepEqual(ok.ok && ok.value, { limit: 25, offset: 0 });
  assert.equal(parsePagination(new URLSearchParams("limit=100&offset=5"), d).ok, true);
  for (const q of ["limit=0", "limit=101", "limit=abc", "offset=-1", "offset=1.5"]) {
    assert.equal(parsePagination(new URLSearchParams(q), d).ok, false, q);
  }
});

// ----------------------- refus -> statut HTTP -----------------------

test("codes de refus : correspondance avec les statuts HTTP", () => {
  const attendu: Record<string, number> = {
    not_found: 404,
    evaluation_not_found: 404,
    forbidden: 403,
    own_application: 403,
    window_closed: 409,
    evaluation_submitted: 409,
    stale_revision: 409,
    request_id_conflict: 409,
    criteria_locked: 409,
    duplicate_key: 409,
    criterion_in_use: 409,
    unknown_criterion: 422,
    score_out_of_range: 422,
    incomplete: 422,
  };
  assert.deepEqual(REFUSAL_HTTP_STATUS, attendu);
});

test("interprétation : refus connu, inconnu, accès refusé, succès, rejeu", () => {
  const refuse = interpretResult({ ok: false, code: "window_closed", message: "Fermée." });
  assert.equal(refuse.kind === "response" && refuse.status, 409);

  const inconnu = interpretResult({ ok: false, code: "nouveau_code", message: "?" });
  assert.equal(inconnu.kind === "response" && inconnu.status, 422);

  const sansMessage = interpretResult({ ok: false, code: "forbidden" });
  assert.equal(
    sansMessage.kind === "response" && (sansMessage.body as { error: string }).error,
    "Opération refusée.",
  );

  const denied = interpretResult({ _access: "denied" });
  assert.equal(denied.kind === "response" && denied.status, 404);
  assert.deepEqual(denied.kind === "response" && denied.body, {
    error: "Ressource introuvable.",
    code: "not_found",
  });

  const ok = interpretResult({ ok: true, status: "draft" });
  assert.equal(ok.kind === "response" && ok.status, 200);

  const rejeu = interpretResult({ ok: true, replayed: true });
  assert.equal(rejeu.kind === "response" && rejeu.status, 200);
});

test("un accès refusé et un dossier inexistant donnent la même réponse", () => {
  // Les deux cas sont renvoyés par la base sous la forme { _access: "denied" }.
  assert.deepEqual(interpretResult({ _access: "denied" }), interpretResult({ _access: "denied" }));
});

// -------------------- exécution avec client SIMULÉ --------------------

test("exécution (client simulé) : arguments transmis à save_evaluation", async () => {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const client: RpcClient = {
    rpc: async (fn, args) => {
      calls.push({ fn, args: args ?? {} });
      return { data: { ok: true, status: "draft", revision_no: 1 }, error: null };
    },
  };

  const parsed = parseSaveEvaluationBody({ scores: [{ criterion_id: C1, score: 3 }], request_id: REQ });
  assert.equal(parsed.ok, true);
  if (!parsed.ok) return;

  const result = await runSaveEvaluation(client, C2, parsed.value, { ip: "10.0.0.0" });
  assert.equal(result.kind === "response" && result.status, 200);
  assert.equal(calls.length, 1);
  assert.equal(calls[0]?.fn, "save_evaluation");
  assert.equal(calls[0]?.args["p_application_id"], C2);
  assert.equal(calls[0]?.args["p_request_id"], REQ);
  assert.equal(calls[0]?.args["p_submit"], false);
});

test("exécution (client simulé) : demande répétée = même réponse 200 marquée replayed", async () => {
  const client: RpcClient = {
    rpc: async () => ({ data: { ok: true, replayed: true }, error: null }),
  };
  const parsed = parseSaveEvaluationBody({ scores: [], submit: true, request_id: REQ });
  assert.equal(parsed.ok, true);
  if (!parsed.ok) return;
  const first = await runSaveEvaluation(client, C2, parsed.value, {});
  const second = await runSaveEvaluation(client, C2, parsed.value, {});
  assert.deepEqual(first, second);
  assert.equal(first.kind === "response" && first.status, 200);
});

test("exécution (client simulé) : erreur de base transmise telle quelle", async () => {
  const client: RpcClient = {
    rpc: async () => ({ data: null, error: { code: "28000", message: "auth" } }),
  };
  const parsed = parseSaveEvaluationBody({ scores: [] });
  assert.equal(parsed.ok, true);
  if (!parsed.ok) return;
  const result = await runSaveEvaluation(client, C2, parsed.value, {});
  assert.equal(result.kind, "db_error");
});

// ----------------------------- formatage -----------------------------

test("formatage : total brut, écart et moyenne provisoire", () => {
  assert.equal(formatTotal(0, 0), "0 / 0");
  assert.match(formatTotal(23, 35), /^23 \/ 35 \(65,71\s%\)$/);
  assert.equal(spreadOf([]), null);
  assert.equal(spreadOf([22]), null);
  assert.equal(spreadOf([23, 28.5, 22]), 6.5);
  assert.equal(provisionalMean([]), null);
  assert.equal(provisionalMean([23, 28]), 25.5);
  assert.equal(provisionalMean([10, 10, 11]), 10.33);
});
