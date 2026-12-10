import assert from "node:assert/strict";
import path from "node:path";
import test from "node:test";

import {
  diffRows,
  parseEnvOutput,
  parseTsv,
  safeJoin,
  setProjectId,
  shiftPorts,
  timestampForFolder,
} from "./lib.mjs";
import { documentHashProblems } from "./state.mjs";

const CONFIG = `{
  "project_id": "plateforme-recrutement",
  "api": {
    "port": 54321,
    // "port": 587,
    "x": 1
  },
  "db": {
    "port": 54322,
    "shadow_port": 54320
  },
  "edge_runtime": {
    "inspector_port": 8083
  },
  "other": { "ports_not_a_key": 5 }
}`;

test("ports : tous les numéros de port actifs sont décalés, pas les commentaires", () => {
  const { text, count } = shiftPorts(CONFIG, 100);

  assert.equal(count, 4);
  assert.match(text, /"port": 54421/);
  assert.match(text, /"shadow_port": 54420/);
  assert.match(text, /"inspector_port": 8183/);
  assert.match(text, /\/\/ "port": 587,/);
  assert.match(text, /"ports_not_a_key": 5/);
});

test("project_id : remplacé, valeur invalide refusée", () => {
  assert.match(setProjectId(CONFIG, "plateforme-restore-test"), /"project_id": "plateforme-restore-test"/);
  assert.throws(() => setProjectId(CONFIG, "Mauvais Nom!"));
  assert.throws(() => setProjectId("{}", "valide-id"));
});

test("chemins d'objets : sortie du dossier refusée", () => {
  const base = path.resolve("/tmp/sauvegarde");

  assert.equal(safeJoin(base, "offers/a/b.pdf"), path.join(base, "offers/a/b.pdf"));
  assert.throws(() => safeJoin(base, "../secret"));
  assert.throws(() => safeJoin(base, "a/../../secret"));
  assert.throws(() => safeJoin(base, "/etc/passwd"));
  assert.throws(() => safeJoin(base, ""));
  assert.throws(() => safeJoin(base, "a\0b"));
});

test("sortie « supabase status -o env »", () => {
  const values = parseEnvOutput('API_URL="http://127.0.0.1:54421"\nDB_URL="postgresql://postgres:postgres@127.0.0.1:54422/postgres"\nSECRET_KEY=abc\n# commentaire\n');

  assert.equal(values.API_URL, "http://127.0.0.1:54421");
  assert.equal(values.SECRET_KEY, "abc");
  assert.ok(values.DB_URL.endsWith("/postgres"));
});

test("comparaison : écarts, absents et inattendus", () => {
  const expected = parseTsv("a\t1\th1\nb\t2\th2\n");

  assert.deepEqual(diffRows("t", expected, parseTsv("a\t1\th1\nb\t2\th2\n")), []);
  assert.equal(diffRows("t", expected, parseTsv("a\t1\th1\nb\t2\tXX\n")).length, 1);
  assert.equal(diffRows("t", expected, parseTsv("a\t1\th1\n")).length, 1);
  assert.equal(diffRows("t", expected, parseTsv("a\t1\th1\nb\t2\th2\nc\t1\th3\n")).length, 1);
});

test("empreintes des pièces : fichier absent ou différent détecté", () => {
  const manifest = { objects: [{ bucket: "b", path: "p.pdf", sha256: "aa" }] };

  assert.deepEqual(documentHashProblems([["b/p.pdf", "aa"]], manifest), []);
  assert.equal(documentHashProblems([["b/p.pdf", "bb"]], manifest).length, 1);
  assert.equal(documentHashProblems([["b/autre.pdf", "aa"]], manifest).length, 1);
});

test("nom de dossier horodaté", () => {
  assert.equal(timestampForFolder(new Date("2026-12-09T10:05:07.123Z")), "20261209T100507Z");
});
