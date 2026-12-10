// État mesurable d'une base : sert à comparer une source et une restauration.

import {
  CHECKSUM_SQL,
  DOCUMENT_HASH_SQL,
  MIGRATIONS_SQL,
  RLS_SQL,
  SEQUENCE_SQL,
  diffRows,
  parseTsv,
  psql,
} from "./lib.mjs";

export function collectState(dbUrl) {
  return {
    migrations: parseTsv(psql(dbUrl, MIGRATIONS_SQL)).map((row) => row[0]),
    checksums: parseTsv(psql(dbUrl, CHECKSUM_SQL)),
    sequences: parseTsv(psql(dbUrl, SEQUENCE_SQL)),
    rls: parseTsv(psql(dbUrl, RLS_SQL))[0] ?? [],
    documentHashes: parseTsv(psql(dbUrl, DOCUMENT_HASH_SQL)),
  };
}

/** Écarts entre l'état d'origine (info.json) et celui de la base restaurée. */
export function compareState(expected, actual) {
  const problems = [];

  if (JSON.stringify(expected.migrations) !== JSON.stringify(actual.migrations)) {
    problems.push("Les migrations appliquées diffèrent entre la source et la cible.");
  }

  problems.push(...diffRows("Table (lignes|empreinte)", expected.checksums, actual.checksums));
  problems.push(...diffRows("Séquence", expected.sequences, actual.sequences));

  if (JSON.stringify(expected.rls) !== JSON.stringify(actual.rls)) {
    problems.push(
      `Tables protégées par RLS : ${expected.rls.join("/")} → ${actual.rls.join("/")}`,
    );
  }

  return problems;
}

/**
 * Chaque pièce vérifiée au dépôt (module J) a une empreinte SHA-256
 * enregistrée en base : le fichier sauvegardé ou restauré doit y correspondre.
 */
export function documentHashProblems(documentHashes, manifest) {
  const hashes = new Map(
    manifest.objects.map((object) => [`${object.bucket}/${object.path}`, object.sha256]),
  );

  const problems = [];

  for (const [key, expectedHash] of documentHashes) {
    const actualHash = hashes.get(key);

    if (!actualHash) {
      problems.push(`Pièce vérifiée sans fichier : ${key}`);
    } else if (actualHash !== expectedHash) {
      problems.push(`Empreinte différente de celle du contrôle : ${key}`);
    }
  }

  return problems;
}
