// Tests unitaires de l'inspection de contenu des pièces (module J).
// Exécution : npm run test:unit   (Node 22.6 ou plus récent)

import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { deflateSync } from "node:zlib";
import { test } from "node:test";

import { PDFDocument, PDFName, PDFString } from "pdf-lib";

import {
  DocumentInspectionError,
  inspectApplicationDocument,
} from "./inspection.ts";

const MAX = 10 * 1024 * 1024;

// JPEG de référence (64 x 48, JFIF, baseline), généré par Pillow.
const REAL_JPEG = Buffer.from(
  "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",
  "base64",
);

async function inspect(bytes: Buffer, filename: string, mime: string) {
  return inspectApplicationDocument({
    bytes,
    originalFilename: filename,
    declaredMimeType: mime,
    maxFileSizeBytes: MAX,
  });
}

async function rejection(bytes: Buffer, filename: string, mime: string) {
  try {
    await inspect(bytes, filename, mime);
  } catch (error) {
    assert.ok(error instanceof DocumentInspectionError, String(error));
    return error.reason;
  }
  assert.fail("le fichier aurait dû être refusé");
}

async function makePdf(
  customize?: (document: PDFDocument) => void,
  useObjectStreams = false,
) {
  const document = await PDFDocument.create();
  document.addPage([200, 200]).drawText("Diplome");
  customize?.(document);
  return Buffer.from(await document.save({ useObjectStreams }));
}

function crc32(buffer: Buffer) {
  let crc = ~0;
  for (const byte of buffer) {
    crc ^= byte;
    for (let k = 0; k < 8; k += 1) {
      crc = crc & 1 ? 0xedb88320 ^ (crc >>> 1) : crc >>> 1;
    }
  }
  return ~crc >>> 0;
}

function pngChunk(type: string, data: Buffer) {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const body = Buffer.concat([Buffer.from(type), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([length, body, crc]);
}

function makePng(width = 2, height = 2) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8;
  header[9] = 2;
  const pixels = Buffer.alloc((width * 3 + 1) * Math.min(height, 4));
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    pngChunk("IHDR", header),
    pngChunk("IDAT", deflateSync(pixels)),
    pngChunk("IEND", Buffer.alloc(0)),
  ]);
}

test("PDF valide : accepté, empreinte SHA-256 calculée", async () => {
  const result = await inspect(await makePdf(), "diplome.pdf", "application/pdf");
  assert.equal(result.mimeType, "application/pdf");
  assert.match(result.sha256, /^[0-9a-f]{64}$/);
});

test("PDF de scan : 4 Mo de données binaires ne déclenchent aucun faux rejet", async () => {
  // Régression : l'ancien contrôle cherchait /AA, /JS... dans les octets bruts.
  for (let i = 0; i < 8; i += 1) {
    const pdf = await makePdf((document) => {
      const stream = document.context.stream(randomBytes(4 * 1024 * 1024));
      document.catalog.set(PDFName.of("Blob"), document.context.register(stream));
    });
    await inspect(pdf, "scan.pdf", "application/pdf");
  }
});

test("PDF avec OpenAction bénin (aller à la page) : accepté", async () => {
  const pdf = await makePdf((document) => {
    const page = document.getPage(0).ref;
    document.catalog.set(
      PDFName.of("OpenAction"),
      document.context.obj([page, PDFName.of("Fit")]),
    );
  });
  await inspect(pdf, "cv.pdf", "application/pdf");
});

test("PDF avec action JavaScript : refusé", async () => {
  const pdf = await makePdf((document) => {
    const action = document.context.obj({
      S: PDFName.of("JavaScript"),
      JS: PDFString.of("app.alert(1)"),
    });
    document.catalog.set(PDFName.of("OpenAction"), document.context.register(action));
  });
  assert.equal(await rejection(pdf, "x.pdf", "application/pdf"), "pdf_active_content_detected");
});

test("PDF avec JavaScript dans un flux d'objets compressé : refusé", async () => {
  const pdf = await makePdf((document) => {
    const action = document.context.obj({
      S: PDFName.of("JavaScript"),
      JS: PDFString.of("app.alert(1)"),
    });
    document.catalog.set(PDFName.of("OpenAction"), document.context.register(action));
  }, true);
  assert.equal(await rejection(pdf, "x.pdf", "application/pdf"), "pdf_active_content_detected");
});

test("PDF avec lancement d'un programme : refusé", async () => {
  const pdf = await makePdf((document) => {
    const action = document.context.obj({ S: PDFName.of("Launch") });
    document.catalog.set(PDFName.of("OpenAction"), document.context.register(action));
  });
  assert.equal(await rejection(pdf, "x.pdf", "application/pdf"), "pdf_active_content_detected");
});

test("PDF tronqué, faux PDF, polyglotte et fichier vide : refusés", async () => {
  const pdf = await makePdf();
  assert.equal(await rejection(pdf.subarray(0, 300), "x.pdf", "application/pdf"), "invalid_pdf_signature");
  assert.equal(await rejection(Buffer.from("<html><script>1</script></html>"), "x.pdf", "application/pdf"), "unsupported_or_invalid_file_type");
  assert.equal(
    await rejection(Buffer.concat([Buffer.from("<script>alert(1)</script>"), pdf]), "x.pdf", "application/pdf"),
    "unsupported_or_invalid_file_type",
  );
  assert.equal(await rejection(Buffer.alloc(0), "x.pdf", "application/pdf"), "empty_file");
});

test("type déclaré, extension et contenu doivent concorder", async () => {
  const pdf = await makePdf();
  assert.equal(await rejection(pdf, "x.png", "image/png"), "declared_mime_mismatch");
  assert.equal(await rejection(pdf, "x.png", "application/pdf"), "filename_extension_mismatch");
  assert.equal(await rejection(pdf, "../x.pdf", "application/pdf"), "invalid_filename");
});

test("taille maximale", async () => {
  await assert.rejects(
    inspectApplicationDocument({
      bytes: await makePdf(),
      originalFilename: "x.pdf",
      declaredMimeType: "application/pdf",
      maxFileSizeBytes: 100,
    }),
    (error) => error instanceof DocumentInspectionError && error.reason === "file_too_large",
  );
});

test("PNG : valide accepté ; CRC, octets après IEND et bombe refusés", async () => {
  await inspect(makePng(), "a.png", "image/png");

  const corrupted = makePng();
  corrupted[corrupted.length - 20] ^= 0xff;
  assert.equal(await rejection(corrupted, "a.png", "image/png"), "invalid_png_crc");

  assert.equal(
    await rejection(Buffer.concat([makePng(), Buffer.from("PKzip")]), "a.png", "image/png"),
    "invalid_png_structure",
  );
  assert.equal(await rejection(makePng(20000, 20000), "a.png", "image/png"), "image_dimensions_not_allowed");
});

test("JPEG : valide accepté (même copie issue du pool Buffer), remplissage nul toléré", async () => {
  await inspect(REAL_JPEG, "a.jpg", "image/jpeg");
  await inspect(REAL_JPEG, "a.jpeg", "image/jpeg");
  await inspect(Buffer.concat([REAL_JPEG, Buffer.alloc(16)]), "a.jpg", "image/jpeg");
});

test("JPEG : tronqué ou suivi de données non nulles : refusé", async () => {
  assert.equal(await rejection(REAL_JPEG.subarray(0, REAL_JPEG.length - 200), "a.jpg", "image/jpeg"), "invalid_jpeg_signature");
  assert.equal(await rejection(Buffer.concat([REAL_JPEG, Buffer.from("PKzip")]), "a.jpg", "image/jpeg"), "invalid_jpeg_signature");
});
