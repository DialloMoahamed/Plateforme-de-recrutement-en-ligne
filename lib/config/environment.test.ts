import assert from "node:assert/strict";
import test from "node:test";

import { getAppEnvironment, isSimulationAllowed } from "./environment.ts";

test("APP_ENV explicite", () => {
  assert.equal(getAppEnvironment({ APP_ENV: "local" }), "local");
  assert.equal(getAppEnvironment({ APP_ENV: " Demo " }), "demo");
  assert.equal(getAppEnvironment({ APP_ENV: "production" }), "production");
});

test("absent : déduit de NODE_ENV (hébergement = production)", () => {
  assert.equal(getAppEnvironment({ NODE_ENV: "production" }), "production");
  assert.equal(getAppEnvironment({ NODE_ENV: "development" }), "local");
  assert.equal(getAppEnvironment({}), "local");
});

test("valeur inconnue : traitée comme production", () => {
  assert.equal(getAppEnvironment({ APP_ENV: "staging" }), "production");
  assert.equal(getAppEnvironment({ APP_ENV: "prod", NODE_ENV: "development" }), "production");
});

test("simulation : autorisée en local et démonstration, jamais en production", () => {
  assert.equal(isSimulationAllowed({ APP_ENV: "local" }), true);
  assert.equal(isSimulationAllowed({ APP_ENV: "demo", NODE_ENV: "production" }), true);
  assert.equal(isSimulationAllowed({ APP_ENV: "production" }), false);
  assert.equal(isSimulationAllowed({ NODE_ENV: "production" }), false);
  assert.equal(isSimulationAllowed({ APP_ENV: "n'importe quoi" }), false);
});
