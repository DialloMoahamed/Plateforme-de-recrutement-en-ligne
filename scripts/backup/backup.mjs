// Sauvegarde logique : données (public, auth, private) + fichiers Storage.
//
//   npm run backup                       # base locale Supabase (Docker)
//   npm run backup -- --out ~/sauvegardes
//   npm run backup -- --remote <ref|url> # base hébergée (mot de passe : SUPABASE_DB_PASSWORD)
//
// Contenu du dossier créé : db-data.sql, storage/, info.json.
// Les sauvegardes contiennent des données personnelles : elles ne doivent
// jamais être commitées (dossier backups/ ignoré par Git) et doivent être
// chiffrées avant tout stockage hors de la machine (voir docs/EXPLOITATION.md).

import { mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import { parseArgs } from "node:util";

import {
  DEFAULT_API_URL,
  DEFAULT_DB_URL,
  DUMP_SCHEMAS,
  sha256File,
  supabase,
  timestampForFolder,
} from "./lib.mjs";
import { backupStorage } from "./storage.mjs";
import { collectState, documentHashProblems } from "./state.mjs";

const { values } = parseArgs({
  options: {
    out: { type: "string", default: "backups" },
    "db-url": { type: "string" },
    "api-url": { type: "string" },
    remote: { type: "string" },
    "skip-storage": { type: "boolean", default: false },
  },
});

const dbUrl = values["db-url"] ?? process.env.BACKUP_DB_URL ?? DEFAULT_DB_URL;
const apiUrl = values["api-url"] ?? process.env.SUPABASE_URL ?? DEFAULT_API_URL;
const secretKey = process.env.SUPABASE_SECRET_KEY;

if (!values["skip-storage"] && !secretKey) {
  console.error("SUPABASE_SECRET_KEY manquant (utilisez `npm run backup`, qui lit .env.local).");
  process.exit(1);
}

const folder = path.resolve(values.out, timestampForFolder());
mkdirSync(folder, { recursive: true, mode: 0o700 });

const dumpFile = path.join(folder, "db-data.sql");

console.log(`Sauvegarde dans ${folder}`);

// 1. Données de la base.
supabase([
  "db",
  "dump",
  "--data-only",
  "--use-copy",
  "-s",
  DUMP_SCHEMAS,
  "-f",
  dumpFile,
  ...(values.remote !== undefined
    ? [values.remote === "" ? "--remote" : `--remote=${values.remote}`]
    : []),
]);

const dumpText = readFileSync(dumpFile, "utf8");

if (statSync(dumpFile).size < 100 || !dumpText.includes("session_replication_role")) {
  console.error("Le fichier de sauvegarde est vide ou inattendu : sauvegarde abandonnée.");
  process.exit(1);
}

// 2. État de référence (comparé après restauration).
const state = collectState(dbUrl);

// 3. Fichiers Storage.
let manifest = { buckets: [], objects: [] };

if (!values["skip-storage"]) {
  manifest = await backupStorage({
    url: apiUrl,
    secretKey,
    dir: path.join(folder, "storage"),
  });
}

// 4. La source elle-même doit être cohérente.
const problems = values["skip-storage"]
  ? []
  : documentHashProblems(state.documentHashes, manifest);

const info = {
  createdAt: new Date().toISOString(),
  schemas: DUMP_SCHEMAS.split(","),
  dbDumpSha256: sha256File(dumpFile),
  migrations: state.migrations,
  checksums: state.checksums,
  sequences: state.sequences,
  rls: state.rls,
  storage: {
    skipped: values["skip-storage"],
    buckets: manifest.buckets,
    objects: manifest.objects.length,
  },
  sourceProblems: problems,
};

writeFileSync(path.join(folder, "info.json"), JSON.stringify(info, null, 2), { mode: 0o600 });

console.log("\nRésumé");
console.log(`  migrations      : ${state.migrations.length}`);
console.log(`  tables          : ${state.checksums.length}`);
console.log(`  fichiers Storage: ${manifest.objects.length}`);
console.log(`  dossier         : ${folder}`);

if (problems.length > 0) {
  console.error("\nATTENTION : la source présente des incohérences :");
  for (const problem of problems) {
    console.error(`  - ${problem}`);
  }
  process.exit(2);
}

console.log("\nSauvegarde terminée. Prochaine étape : npm run restore:test");
