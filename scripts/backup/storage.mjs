// Sauvegarde, restauration et vérification des fichiers Supabase Storage via
// l'API (fonctionne en local comme sur un projet hébergé). La clé secrète
// reste dans l'environnement ; elle n'est jamais écrite dans la sauvegarde.

import { createClient } from "@supabase/supabase-js";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";

import { safeJoin, sha256Buffer } from "./lib.mjs";

export function storageClient(url, secretKey) {
  if (!url || !secretKey) {
    throw new Error("URL de l'API et clé secrète Supabase requises.");
  }

  return createClient(url, secretKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
}

const PAGE = 100;

async function listAll(client, bucket, prefix = "") {
  const files = [];

  for (let offset = 0; ; offset += PAGE) {
    const { data, error } = await client.storage
      .from(bucket)
      .list(prefix, { limit: PAGE, offset, sortBy: { column: "name", order: "asc" } });

    if (error) {
      throw new Error(`Liste impossible (${bucket}/${prefix}) : ${error.message}`);
    }

    for (const entry of data ?? []) {
      const full = prefix ? `${prefix}/${entry.name}` : entry.name;

      if (entry.id === null) {
        files.push(...(await listAll(client, bucket, full)));
      } else {
        files.push({ path: full, contentType: entry.metadata?.mimetype ?? null });
      }
    }

    if ((data ?? []).length < PAGE) {
      break;
    }
  }

  return files;
}

/** Télécharge tous les objets et écrit un manifeste (taille + SHA-256). */
export async function backupStorage({ url, secretKey, dir }) {
  const client = storageClient(url, secretKey);
  const { data: buckets, error } = await client.storage.listBuckets();

  if (error) {
    throw new Error(`Liste des buckets impossible : ${error.message}`);
  }

  mkdirSync(dir, { recursive: true });

  const objects = [];

  for (const bucket of buckets ?? []) {
    for (const file of await listAll(client, bucket.name)) {
      const { data, error: downloadError } = await client.storage
        .from(bucket.name)
        .download(file.path);

      if (downloadError || !data) {
        throw new Error(`Téléchargement impossible : ${bucket.name}/${file.path}`);
      }

      const bytes = Buffer.from(await data.arrayBuffer());
      const target = safeJoin(path.join(dir, bucket.name), file.path);

      mkdirSync(path.dirname(target), { recursive: true });
      writeFileSync(target, bytes);

      objects.push({
        bucket: bucket.name,
        path: file.path,
        size: bytes.length,
        sha256: sha256Buffer(bytes),
        contentType: file.contentType ?? data.type ?? "application/octet-stream",
      });
    }
  }

  const manifest = {
    createdAt: new Date().toISOString(),
    buckets: (buckets ?? []).map((bucket) => bucket.name).sort(),
    objects: objects.sort((a, b) =>
      `${a.bucket}/${a.path}`.localeCompare(`${b.bucket}/${b.path}`),
    ),
  };

  writeFileSync(path.join(dir, "manifest.json"), JSON.stringify(manifest, null, 2));

  return manifest;
}

function readManifest(dir) {
  return JSON.parse(readFileSync(path.join(dir, "manifest.json"), "utf8"));
}

/** Envoie les fichiers dans une instance FRAÎCHE ; vérifie d'abord l'intégrité locale. */
export async function restoreStorage({ url, secretKey, dir }) {
  const client = storageClient(url, secretKey);
  const manifest = readManifest(dir);

  const { data: targetBuckets, error } = await client.storage.listBuckets();

  if (error) {
    throw new Error(`Liste des buckets impossible : ${error.message}`);
  }

  const existing = new Set((targetBuckets ?? []).map((bucket) => bucket.name));

  for (const bucket of manifest.buckets) {
    if (!existing.has(bucket)) {
      throw new Error(
        `Le bucket « ${bucket} » n'existe pas dans la cible : appliquez d'abord les migrations.`,
      );
    }
  }

  let restored = 0;

  for (const object of manifest.objects) {
    const source = safeJoin(path.join(dir, object.bucket), object.path);
    const bytes = readFileSync(source);

    if (sha256Buffer(bytes) !== object.sha256) {
      throw new Error(`Fichier de sauvegarde altéré : ${object.bucket}/${object.path}`);
    }

    const { error: uploadError } = await client.storage
      .from(object.bucket)
      .upload(object.path, bytes, { contentType: object.contentType, upsert: false });

    if (uploadError) {
      throw new Error(`Envoi impossible : ${object.bucket}/${object.path} (${uploadError.message})`);
    }

    restored += 1;
  }

  return { restored };
}

/** Relit chaque objet de la cible et compare son SHA-256 au manifeste. */
export async function verifyStorage({ url, secretKey, dir }) {
  const client = storageClient(url, secretKey);
  const manifest = readManifest(dir);
  const problems = [];

  for (const object of manifest.objects) {
    const { data, error } = await client.storage.from(object.bucket).download(object.path);

    if (error || !data) {
      problems.push(`Objet absent : ${object.bucket}/${object.path}`);
      continue;
    }

    const hash = sha256Buffer(Buffer.from(await data.arrayBuffer()));

    if (hash !== object.sha256) {
      problems.push(`Contenu différent : ${object.bucket}/${object.path}`);
    }
  }

  // Aucun objet supplémentaire dans la cible.
  const expected = new Set(manifest.objects.map((object) => `${object.bucket}/${object.path}`));
  const { data: buckets } = await client.storage.listBuckets();

  for (const bucket of buckets ?? []) {
    for (const file of await listAll(client, bucket.name)) {
      if (!expected.has(`${bucket.name}/${file.path}`)) {
        problems.push(`Objet inattendu : ${bucket.name}/${file.path}`);
      }
    }
  }

  return { checked: manifest.objects.length, problems };
}

export function loadManifest(dir) {
  return readManifest(dir);
}
