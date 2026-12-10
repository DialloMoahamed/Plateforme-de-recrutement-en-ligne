// Test réel de restauration dans un environnement local DISTINCT.
//
//   npm run restore:test                      # dernière sauvegarde de backups/
//   npm run restore:test -- --backup backups/<dossier> [--keep]
//
// Démarre une seconde pile Supabase (autre identifiant de projet, ports
// décalés de +100, volumes séparés), y applique les migrations du dépôt,
// restaure la sauvegarde puis compare la restauration à la source (lignes et
// empreintes de chaque table, séquences, RLS, fichiers Storage, empreintes
// des pièces). La pile de test est supprimée à la fin (sauf --keep).
// La base de développement n'est jamais modifiée.

import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { parseArgs } from "node:util";

import { parseEnvOutput, readJson, setProjectId, shiftPorts, supabase } from "./lib.mjs";
import { restoreBackup } from "./restore.mjs";

const SCRATCH_PROJECT_ID = "plateforme-restore-test";
const PORT_SHIFT = 100;

const { values } = parseArgs({
  options: {
    backup: { type: "string" },
    scratch: { type: "string" },
    keep: { type: "boolean", default: false },
  },
});

function latestBackup() {
  const root = path.resolve("backups");

  if (!existsSync(root)) {
    return null;
  }

  const folders = readdirSync(root)
    .filter((name) => existsSync(path.join(root, name, "info.json")))
    .sort();

  return folders.length ? path.join(root, folders[folders.length - 1]) : null;
}

const backupDir = path.resolve(values.backup ?? latestBackup() ?? "");

if (!existsSync(path.join(backupDir, "info.json"))) {
  console.error("Aucune sauvegarde trouvée. Lancez d'abord : npm run backup");
  process.exit(1);
}

const sourceConfig = readFileSync(path.resolve("supabase/config.jsonc"), "utf8");

if (sourceConfig.includes(`"project_id": "${SCRATCH_PROJECT_ID}"`)) {
  console.error("Exécutez ce script depuis le dépôt du projet, pas depuis le dossier de test.");
  process.exit(1);
}

const scratch = path.resolve(values.scratch ?? path.join(os.tmpdir(), "plateforme-restore-test"));

// 1. Dossier de test : mêmes migrations, autre projet, autres ports.
rmSync(scratch, { recursive: true, force: true });
mkdirSync(path.join(scratch, "supabase"), { recursive: true });
cpSync(path.resolve("supabase/migrations"), path.join(scratch, "supabase/migrations"), {
  recursive: true,
});

const shifted = shiftPorts(setProjectId(sourceConfig, SCRATCH_PROJECT_ID), PORT_SHIFT);

if (shifted.count < 6) {
  console.error(`Décalage des ports incomplet (${shifted.count} trouvés) : arrêt par sécurité.`);
  process.exit(1);
}

writeFileSync(path.join(scratch, "supabase/config.jsonc"), shifted.text);

const sourcePorts = [...sourceConfig.matchAll(/"[a-z_]*port"\s*:\s*(\d+)/g)].map((m) => Number(m[1]));
console.log(`Pile de test : projet « ${SCRATCH_PROJECT_ID} », ports ${sourcePorts.map((p) => p + PORT_SHIFT).join(", ")}`);

let exitCode = 1;

try {
  // 2. Démarrage (applique les migrations sur une base neuve).
  supabase(["start", "--exclude", "vector"], { workdir: scratch });

  const status = parseEnvOutput(supabase(["status", "-o", "env"], { workdir: scratch, capture: true }));
  const secretKey = status.SECRET_KEY ?? status.SERVICE_ROLE_KEY;
  const dbUrl = status.DB_URL;
  const apiUrl = status.API_URL;

  if (!secretKey || !dbUrl || !apiUrl) {
    throw new Error(
      `Informations de connexion introuvables dans « supabase status » (clés lues : ${Object.keys(status).join(", ")}).`,
    );
  }

  // 3. Restauration + comparaison.
  const info = readJson(path.join(backupDir, "info.json"));
  const report = await restoreBackup({ backupDir, dbUrl, apiUrl, secretKey });

  const summary = {
    testedAt: new Date().toISOString(),
    backupCreatedAt: info.createdAt,
    ok: report.ok,
    tablesCompared: report.tables,
    storageObjects: report.objects,
    problems: report.problems,
  };

  writeFileSync(path.join(backupDir, "restore-report.json"), JSON.stringify(summary, null, 2));

  console.log("\n=== Résultat du test de restauration ===");
  console.log(`  tables comparées : ${report.tables}`);
  console.log(`  fichiers         : ${report.objects}`);

  if (report.ok) {
    console.log("  RESTAURATION IDENTIQUE À LA SOURCE");
    exitCode = 0;
  } else {
    console.error("  ÉCARTS DÉTECTÉS :");
    for (const problem of report.problems) {
      console.error(`   - ${problem}`);
    }
    exitCode = 3;
  }
} catch (error) {
  console.error(`\nÉchec du test : ${error instanceof Error ? error.message : error}`);
} finally {
  if (values.keep) {
    console.log(`\nPile conservée (${scratch}). Arrêt : npx supabase --workdir "${scratch}" stop --no-backup`);
  } else {
    try {
      supabase(["stop", "--no-backup"], { workdir: scratch });
    } catch {
      console.error("Arrêt de la pile de test impossible : arrêtez-la manuellement (docker ps).");
    }
    rmSync(scratch, { recursive: true, force: true });
  }
}

process.exit(exitCode);
