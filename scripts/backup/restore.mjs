// Restauration d'une sauvegarde dans une instance FRAÎCHE (migrations déjà
// appliquées, aucun compte, aucune candidature).
//
//   npm run restore -- --backup backups/<dossier> --db-url <url> --api-url <url> --confirm-overwrite
//
// La clé secrète de la cible est lue dans SUPABASE_SECRET_KEY. Pour un
// essai sans risque, utilisez plutôt `npm run restore:test`.

import path from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

import { psql, psqlFile, readJson, sha256File } from "./lib.mjs";
import { restoreStorage, verifyStorage, loadManifest } from "./storage.mjs";
import { collectState, compareState, documentHashProblems } from "./state.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));

export async function restoreBackup({ backupDir, dbUrl, apiUrl, secretKey }) {
  const info = readJson(path.join(backupDir, "info.json"));
  const dumpFile = path.join(backupDir, "db-data.sql");

  // 1. Intégrité de la sauvegarde.
  if (sha256File(dumpFile) !== info.dbDumpSha256) {
    throw new Error("db-data.sql ne correspond plus à l'empreinte enregistrée : sauvegarde altérée.");
  }

  // 2. La cible doit avoir exactement le même schéma.
  const before = collectState(dbUrl);

  if (JSON.stringify(before.migrations) !== JSON.stringify(info.migrations)) {
    throw new Error(
      "Les migrations de la cible diffèrent de celles de la sauvegarde. " +
        "Appliquez les mêmes migrations (npx supabase migration up) avant de restaurer.",
    );
  }

  // 3. La cible doit être vide de données utilisateur.
  const users = Number(psql(dbUrl, "select count(*) from auth.users").trim());
  const applications = Number(psql(dbUrl, "select count(*) from public.applications").trim());

  if (users !== 0 || applications !== 0) {
    throw new Error(
      "La cible contient déjà des comptes ou des candidatures : restauration refusée.",
    );
  }

  // 4. Chargement des données.
  psqlFile(dbUrl, path.join(here, "db-reset.sql"), { singleTransaction: true });
  psqlFile(dbUrl, dumpFile, { singleTransaction: true });

  // 5. Fichiers.
  const problems = [];

  if (!info.storage.skipped) {
    const { restored } = await restoreStorage({
      url: apiUrl,
      secretKey,
      dir: path.join(backupDir, "storage"),
    });
    console.log(`Fichiers restaurés : ${restored}`);

    const storage = await verifyStorage({
      url: apiUrl,
      secretKey,
      dir: path.join(backupDir, "storage"),
    });
    problems.push(...storage.problems);
  }

  // 6. Comparaison avec l'état de la source.
  const after = collectState(dbUrl);
  problems.push(...compareState(info, after));

  if (!info.storage.skipped) {
    problems.push(
      ...documentHashProblems(
        after.documentHashes,
        loadManifest(path.join(backupDir, "storage")),
      ),
    );
  }

  return {
    ok: problems.length === 0,
    problems,
    tables: after.checksums.length,
    objects: info.storage.objects,
  };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { values } = parseArgs({
    options: {
      backup: { type: "string" },
      "db-url": { type: "string" },
      "api-url": { type: "string" },
      "confirm-overwrite": { type: "boolean", default: false },
    },
  });

  if (!values.backup || !values["db-url"] || !values["api-url"]) {
    console.error("Usage : npm run restore -- --backup <dossier> --db-url <url> --api-url <url> --confirm-overwrite");
    process.exit(1);
  }

  if (!values["confirm-overwrite"]) {
    console.error("Ajoutez --confirm-overwrite : les données de la cible seront remplacées.");
    process.exit(1);
  }

  const secretKey = process.env.SUPABASE_SECRET_KEY;

  if (!secretKey) {
    console.error("SUPABASE_SECRET_KEY (clé de la CIBLE) manquant.");
    process.exit(1);
  }

  const target = new URL(values["db-url"]);
  console.log(`Cible : ${target.hostname}:${target.port || "5432"}${target.pathname}`);

  const report = await restoreBackup({
    backupDir: path.resolve(values.backup),
    dbUrl: values["db-url"],
    apiUrl: values["api-url"],
    secretKey,
  });

  console.log(report.ok ? "RESTAURATION VÉRIFIÉE" : "ÉCARTS DÉTECTÉS");
  for (const problem of report.problems) {
    console.error(`  - ${problem}`);
  }
  process.exit(report.ok ? 0 : 3);
}
