// Utilitaires communs aux scripts de sauvegarde et de restauration.
// Fonctions pures et petites enveloppes autour de processus externes.

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import path from "node:path";

export const DEFAULT_DB_URL =
  "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
export const DEFAULT_API_URL = "http://127.0.0.1:54321";

/** Schémas dont les DONNÉES sont sauvegardées (auth : comptes ; private : séquences). */
export const DUMP_SCHEMAS = "public,auth,private";

/** Exécute une commande, journalise la ligne (sans secrets) et échoue si le code est non nul. */
export function run(command, args, options = {}) {
  const shown = options.shown ?? `${command} ${args.join(" ")}`;
  console.log(`$ ${shown}`);

  return execFileSync(command, args, {
    stdio: options.capture ? ["ignore", "pipe", "inherit"] : "inherit",
    encoding: "utf8",
    maxBuffer: 256 * 1024 * 1024,
    ...(options.cwd ? { cwd: options.cwd } : {}),
    ...(options.env ? { env: { ...process.env, ...options.env } } : {}),
  });
}

/** Appelle la CLI Supabase du projet (version figée par package-lock). */
export function supabase(args, { workdir, capture = false } = {}) {
  return run(
    "npx",
    ["supabase", ...(workdir ? ["--workdir", workdir] : []), ...args],
    { capture },
  );
}

/** Requête psql, résultat tabulé (colonnes séparées par une tabulation). */
export function psql(dbUrl, sql) {
  return execFileSync(
    "psql",
    [dbUrl, "-X", "-v", "ON_ERROR_STOP=1", "-At", "-F", "\t", "-c", sql],
    { encoding: "utf8", maxBuffer: 256 * 1024 * 1024 },
  );
}

/** Exécute un fichier SQL ; singleTransaction : tout ou rien (aucune donnée partielle en cas d'erreur). */
export function psqlFile(dbUrl, file, { singleTransaction = false } = {}) {
  return run(
    "psql",
    [
      dbUrl,
      "-X",
      "-v",
      "ON_ERROR_STOP=1",
      "-q",
      ...(singleTransaction ? ["--single-transaction"] : []),
      "-f",
      file,
    ],
    { shown: `psql <url> -v ON_ERROR_STOP=1 -q${singleTransaction ? " --single-transaction" : ""} -f ${file}` },
  );
}

export function sha256Buffer(buffer) {
  return createHash("sha256").update(buffer).digest("hex");
}

export function sha256File(file) {
  return sha256Buffer(readFileSync(file));
}

/**
 * Joint un chemin relatif à un dossier de base en refusant toute sortie du
 * dossier (noms d'objets Storage hostiles : « .. », chemins absolus).
 */
export function safeJoin(base, relative) {
  if (typeof relative !== "string" || relative === "" || relative.includes("\0")) {
    throw new Error("Chemin d'objet invalide.");
  }

  const root = path.resolve(base);
  const target = path.resolve(root, relative);

  if (target !== root && !target.startsWith(root + path.sep)) {
    throw new Error(`Chemin d'objet hors du dossier de sauvegarde : ${relative}`);
  }

  if (target === root) {
    throw new Error("Chemin d'objet invalide.");
  }

  return target;
}

/** Décale tous les numéros de port d'une config Supabase (jsonc) pour une seconde pile locale. */
export function shiftPorts(jsonc, delta) {
  let count = 0;

  const shifted = jsonc.replace(
    /^(\s*"[a-z_]*port"\s*:\s*)(\d+)/gm,
    (_match, prefix, value) => {
      count += 1;
      return `${prefix}${Number(value) + delta}`;
    },
  );

  return { text: shifted, count };
}

export function setProjectId(jsonc, projectId) {
  if (!/^[a-z0-9-]{3,60}$/.test(projectId)) {
    throw new Error("Identifiant de projet invalide.");
  }

  const pattern = /^(\s*"project_id"\s*:\s*)"[^"]*"/m;

  if (!pattern.test(jsonc)) {
    throw new Error("project_id introuvable dans la configuration.");
  }

  return jsonc.replace(pattern, `$1"${projectId}"`);
}

/** Lit la sortie « KEY="value" » de `supabase status -o env`. */
export function parseEnvOutput(text) {
  const values = {};

  for (const line of text.split(/\r?\n/)) {
    const match = line.match(/^([A-Z0-9_]+)=(?:"(.*)"|(.*))$/);

    if (match) {
      values[match[1]] = match[2] ?? match[3] ?? "";
    }
  }

  return values;
}

export function parseTsv(text) {
  return text
    .split("\n")
    .filter((line) => line.length > 0)
    .map((line) => line.split("\t"));
}

/** Compare deux listes de lignes ; retourne les écarts lisibles. */
export function diffRows(label, expected, actual) {
  const problems = [];
  const left = new Map(expected.map((row) => [row[0], row.slice(1).join("|")]));
  const right = new Map(actual.map((row) => [row[0], row.slice(1).join("|")]));

  for (const [key, value] of left) {
    if (!right.has(key)) {
      problems.push(`${label} : « ${key} » absent après restauration`);
    } else if (right.get(key) !== value) {
      problems.push(`${label} : « ${key} » diffère (${value} → ${right.get(key)})`);
    }
  }

  for (const key of right.keys()) {
    if (!left.has(key)) {
      problems.push(`${label} : « ${key} » inattendu après restauration`);
    }
  }

  return problems;
}

/**
 * Nombre de lignes et empreinte MD5 de chaque table de données (schéma
 * public, plus auth.users et auth.identities). Sert à prouver qu'une
 * restauration est identique à la source.
 */
export const CHECKSUM_SQL = `
select
  t.table_schema || '.' || t.table_name,
  (xpath('/row/c/text()', query_to_xml(
     format('select count(*) as c from %I.%I', t.table_schema, t.table_name),
     false, true, '')))[1]::text,
  (xpath('/row/h/text()', query_to_xml(
     format('select md5(coalesce(string_agg(x::text, ''|'' order by x::text), '''')) as h from %I.%I as x',
            t.table_schema, t.table_name),
     false, true, '')))[1]::text
from information_schema.tables t
where t.table_type = 'BASE TABLE'
  and (t.table_schema = 'public'
       or (t.table_schema = 'auth' and t.table_name in ('users', 'identities')))
order by 1`;

export const SEQUENCE_SQL = `
select schemaname || '.' || sequencename, coalesce(last_value::text, '')
from pg_sequences
where schemaname in ('public', 'private')
order by 1`;

export const MIGRATIONS_SQL = `
select version from supabase_migrations.schema_migrations order by version`;

/** Empreintes de contenu enregistrées lors de la vérification des documents (module J). */
export const DOCUMENT_HASH_SQL = `
select d.storage_bucket || '/' || d.storage_path, c.content_sha256
from public.application_documents d
join public.application_document_checks c on c.document_id = d.id
where c.status = 'verified'
order by 1`;

export const RLS_SQL = `
select count(*) filter (where rowsecurity), count(*)
from pg_tables where schemaname = 'public'`;

export function readJson(file) {
  return JSON.parse(readFileSync(file, "utf8"));
}

export function timestampForFolder(date = new Date()) {
  return date.toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z");
}
