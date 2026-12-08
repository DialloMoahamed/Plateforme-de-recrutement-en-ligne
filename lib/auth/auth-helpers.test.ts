import assert from "node:assert/strict";
import { test } from "node:test";

import { normalizeEmail, normalizePhone } from "./identifiers.ts";
import { validatePassword } from "./password-policy.ts";

test("normalizeEmail met en minuscules et refuse les formats invalides", () => {
  assert.equal(normalizeEmail("  Aissa@Example.NE "), "aissa@example.ne");
  assert.equal(normalizeEmail("sans-arobase"), null);
  assert.equal(normalizeEmail("a b@c.d"), null);
  assert.equal(normalizeEmail(42), null);
  assert.equal(normalizeEmail(`${"a".repeat(320)}@x.ne`), null);
});

test("normalizePhone accepte les séparateurs et ajoute le +", () => {
  assert.equal(normalizePhone("+227 70 00 00 00"), "+22770000000");
  assert.equal(normalizePhone("22770000000"), "+22770000000");
  assert.equal(normalizePhone("(227) 70-00-00-00"), "+22770000000");
  assert.equal(normalizePhone("0700"), null);
  assert.equal(normalizePhone("+0227700000"), null);
  assert.equal(normalizePhone("abc"), null);
  assert.equal(normalizePhone(null), null);
});

test("validatePassword applique la règle provisoire D24", () => {
  assert.deepEqual(validatePassword("Abcdefghi1"), []);
  assert.ok(validatePassword("Abc1").length > 0);
  assert.ok(validatePassword("abcdefghij1").some((p) => p.includes("majuscule")));
  assert.ok(validatePassword("ABCDEFGHIJ1").some((p) => p.includes("minuscule")));
  assert.ok(validatePassword("Abcdefghijk").some((p) => p.includes("chiffre")));
  assert.ok(validatePassword(`Aa1${"x".repeat(80)}`).some((p) => p.includes("octets")));
  assert.ok(validatePassword(undefined).length > 0);
});
