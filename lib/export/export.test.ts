// Tests unitaires des exports de listes (module G).
// Exécution : npm run test:unit   (Node 22.6 ou plus récent)

import assert from "node:assert/strict";
import { inflateRawSync } from "node:zlib";
import { test } from "node:test";

import { PDFDocument } from "pdf-lib";

import { buildApplicationsPdf, type ExportRow } from "./applications-pdf.ts";
import { buildXlsx, columnLetter, crc32, neutralizeFormula } from "./xlsx.ts";

// Lecteur ZIP minimal pour vérifier le conteneur produit.
function unzip(buffer: Buffer): Map<string, string> {
  const files = new Map<string, string>();
  const endOffset = buffer.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]));
  assert.ok(endOffset >= 0, "fin de répertoire central introuvable");

  const count = buffer.readUInt16LE(endOffset + 10);
  let offset = buffer.readUInt32LE(endOffset + 16);

  for (let i = 0; i < count; i += 1) {
    assert.equal(buffer.readUInt32LE(offset), 0x02014b50);
    const method = buffer.readUInt16LE(offset + 10);
    const crc = buffer.readUInt32LE(offset + 16);
    const compressedSize = buffer.readUInt32LE(offset + 20);
    const size = buffer.readUInt32LE(offset + 24);
    const nameLength = buffer.readUInt16LE(offset + 28);
    const localOffset = buffer.readUInt32LE(offset + 42);
    const name = buffer.toString("utf8", offset + 46, offset + 46 + nameLength);

    const localNameLength = buffer.readUInt16LE(localOffset + 26);
    const dataStart = localOffset + 30 + localNameLength;
    const payload = buffer.subarray(dataStart, dataStart + compressedSize);
    const data = method === 8 ? inflateRawSync(payload) : payload;

    assert.equal(data.length, size, `taille de ${name}`);
    assert.equal(crc32(data), crc, `CRC de ${name}`);
    files.set(name, data.toString("utf8"));
    offset += 46 + nameLength;
  }

  return files;
}

test("lettres de colonnes", () => {
  assert.equal(columnLetter(0), "A");
  assert.equal(columnLetter(25), "Z");
  assert.equal(columnLetter(26), "AA");
  assert.equal(columnLetter(701), "ZZ");
});

test("XLSX : conteneur valide, six parties, CRC corrects", () => {
  const file = buildXlsx({
    sheetName: "Candidatures",
    columns: [{ header: "Nom" }, { header: "Statut" }],
    rows: [["Diallo", "submitted"], ["Moussa", "under_review"]],
  });

  const files = unzip(file);
  assert.deepEqual([...files.keys()].sort(), [
    "[Content_Types].xml",
    "_rels/.rels",
    "xl/_rels/workbook.xml.rels",
    "xl/styles.xml",
    "xl/workbook.xml",
    "xl/worksheets/sheet1.xml",
  ]);

  const sheet = files.get("xl/worksheets/sheet1.xml") ?? "";
  assert.match(sheet, /<dimension ref="A1:B3"\/>/);
  assert.match(sheet, /<t xml:space="preserve">Diallo<\/t>/);
  assert.match(files.get("xl/workbook.xml") ?? "", /name="Candidatures"/);
});

test("XLSX : injection de formule neutralisée, jamais de cellule formule", () => {
  assert.equal(neutralizeFormula("=1+1"), "'=1+1");
  assert.equal(neutralizeFormula("+33"), "'+33");
  assert.equal(neutralizeFormula("-5"), "'-5");
  assert.equal(neutralizeFormula("@SUM(A1)"), "'@SUM(A1)");
  assert.equal(neutralizeFormula("Nom normal"), "Nom normal");

  const file = buildXlsx({
    sheetName: "T",
    columns: [{ header: "Nom" }],
    rows: [['=HYPERLINK("http://evil","x")'], ["@cmd"]],
  });
  const sheet = unzip(file).get("xl/worksheets/sheet1.xml") ?? "";

  assert.ok(!sheet.includes("<f>"), "aucune formule");
  assert.match(sheet, /'=HYPERLINK\("http:\/\/evil","x"\)/);
  assert.match(sheet, /'@cmd/);
});

test("XLSX : XML échappé, caractères interdits retirés, nom de feuille nettoyé", () => {
  const file = buildXlsx({
    sheetName: "A/B:C?*[x]",
    columns: [{ header: "<b>&" }],
    rows: [["a\u0000b\u0007c</t><script>"], ["emoji \uD83D"]],
  });
  const files = unzip(file);
  const sheet = files.get("xl/worksheets/sheet1.xml") ?? "";

  assert.ok(!/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/.test(sheet));
  assert.ok(!sheet.includes("</t><script>"));
  assert.match(sheet, /abc&lt;\/t&gt;&lt;script&gt;/);
  assert.match(sheet, /&lt;b&gt;&amp;/);
  const sheetName = (files.get("xl/workbook.xml") ?? "").match(/<sheet name="([^"]*)"/)?.[1] ?? "";
  assert.ok(sheetName.length > 0 && !/[[\]:*?/\\]/.test(sheetName), sheetName);
});

test("XLSX : cellule tronquée à 32 767 caractères, valeurs vides ignorées", () => {
  const file = buildXlsx({
    sheetName: "T",
    columns: [{ header: "A" }, { header: "B" }],
    rows: [["x".repeat(40000), null]],
  });
  const sheet = unzip(file).get("xl/worksheets/sheet1.xml") ?? "";
  const match = sheet.match(/<t xml:space="preserve">(x+)<\/t>/);

  assert.equal(match?.[1].length, 32767);
  assert.ok(!sheet.includes('r="B2"'));
});

function rows(count: number): ExportRow[] {
  return Array.from({ length: count }, (_, index) => ({
    reference: `REC-2026-${String(index + 1).padStart(6, "0")}`,
    lastName: index === 3 ? "Ünïcode 😀 Nom" : `Nom${index}`,
    firstName: `Prenom${index}`,
    status: "submitted",
    submittedAt: "2026-12-08T10:00:00Z",
    matchesFilter: index % 2 === 0,
  }));
}

test("PDF : liste paginée valide, caractères non encodables acceptés", async () => {
  const bytes = await buildApplicationsPdf({
    offerLabel: "OFF-001 - Offre d'essai",
    generatedAt: new Date("2026-12-09T08:00:00Z"),
    filterSummary: "portée : matching",
    rows: rows(120),
  });

  const document = await PDFDocument.load(bytes);
  assert.ok(document.getPageCount() >= 3, "120 lignes sur plusieurs pages");
  assert.equal(Buffer.from(bytes).toString("latin1", 0, 5), "%PDF-");
});

test("PDF : liste vide produit un document d'une page", async () => {
  const bytes = await buildApplicationsPdf({
    offerLabel: "OFF-001",
    generatedAt: new Date(),
    filterSummary: "aucun",
    rows: [],
  });

  assert.equal((await PDFDocument.load(bytes)).getPageCount(), 1);
});
