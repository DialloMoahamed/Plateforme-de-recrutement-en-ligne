// Module sans secret ni accès réseau : volontairement sans "server-only",
// afin d'être testable directement avec `npm run test:unit`.
import { createHash } from "node:crypto";
import {
  PDFArray,
  PDFDict,
  PDFDocument,
  PDFName,
  PDFStream,
  type PDFObject,
} from "pdf-lib";

export type SupportedDocumentMime =
  | "application/pdf"
  | "image/jpeg"
  | "image/png";

export type InspectionResult = {
  mimeType: SupportedDocumentMime;
  sizeBytes: number;
  sha256: string;
};

export class DocumentInspectionError extends Error {
  readonly reason: string;

  constructor(reason: string) {
    super(reason);
    this.name = "DocumentInspectionError";
    this.reason = reason;
  }
}

const MAX_IMAGE_PIXELS = 20_000_000;
// Clés de dictionnaire PDF révélant du contenu actif ou embarqué.
const PDF_DANGEROUS_KEYS = new Set([
  "JS",
  "JavaScript",
  "Launch",
  "EmbeddedFiles",
  "EF",
  "RichMedia",
  "RichMediaContent",
  "RichMediaSettings",
  "XFA",
]);

// Types d'action (/S) refusés. /URI, /GoTo et /Named restent autorisés.
const PDF_DANGEROUS_ACTIONS = new Set([
  "JavaScript",
  "Launch",
  "ImportData",
  "SubmitForm",
  "GoToR",
  "GoToE",
  "Rendition",
  "RichMediaExecute",
  "Movie",
  "Sound",
]);

const PDF_DANGEROUS_SUBTYPES = new Set([
  "RichMedia",
  "FileAttachment",
  "Movie",
  "Sound",
  "Screen",
]);

const PDF_DANGEROUS_TYPES = new Set(["EmbeddedFile", "Filespec"]);

// Contrôle secondaire sur la syntaxe brute, HORS flux binaires : un flux
// compressé (scan, image) contient des séquences aléatoires qui
// produiraient de faux positifs.
const PDF_RAW_ACTIVE_CONTENT =
  /\/(?:JavaScript|JS|Launch|EmbeddedFiles|RichMedia|XFA|ImportData|SubmitForm|GoToR|GoToE)(?![A-Za-z0-9])/;
const PDF_HEADER = "%PDF-";
const PNG_SIGNATURE = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);

function extensionOf(filename: string): string {
  const separator = filename.lastIndexOf(".");
  return separator < 0 ? "" : filename.slice(separator + 1).toLowerCase();
}

function detectMimeType(bytes: Buffer): SupportedDocumentMime | null {
  if (bytes.length >= 8 && bytes.subarray(0, 8).equals(PNG_SIGNATURE)) {
    return "image/png";
  }

  if (
    bytes.length >= 3 &&
    bytes[0] === 0xff &&
    bytes[1] === 0xd8 &&
    bytes[2] === 0xff
  ) {
    return "image/jpeg";
  }

  // L'en-tête doit se trouver au premier octet : tolérer 1 Kio de préfixe
  // permettrait des fichiers polyglottes (script ou archive suivie d'un PDF).
  if (bytes.length >= 5 && bytes.toString("latin1", 0, 5) === PDF_HEADER) {
    return "application/pdf";
  }

  return null;
}

function assertPdfEnvelope(bytes: Buffer): void {
  const trailer = bytes
    .subarray(Math.max(0, bytes.length - 4096))
    .toString("latin1");

  if (bytes.toString("latin1", 0, 5) !== PDF_HEADER || !trailer.includes("%%EOF")) {
    throw new DocumentInspectionError("invalid_pdf_signature");
  }
}

function normalizePdfNames(value: string): string {
  return value.replace(/#([0-9a-f]{2})/gi, (_match, hex: string) =>
    String.fromCharCode(Number.parseInt(hex, 16)),
  );
}

function decodedName(name: PDFName): string {
  return name.decodeText();
}

function dictionaryIsDangerous(dict: PDFDict, depth: number): boolean {
  for (const [key, value] of dict.entries()) {
    const keyName = decodedName(key);

    if (PDF_DANGEROUS_KEYS.has(keyName)) {
      return true;
    }

    if (value instanceof PDFName) {
      const valueName = decodedName(value);

      if (
        (keyName === "S" && PDF_DANGEROUS_ACTIONS.has(valueName)) ||
        (keyName === "Subtype" && PDF_DANGEROUS_SUBTYPES.has(valueName)) ||
        (keyName === "Type" && PDF_DANGEROUS_TYPES.has(valueName))
      ) {
        return true;
      }
    }

    if (objectIsDangerous(value, depth + 1)) {
      return true;
    }
  }

  return false;
}

// Parcourt les dictionnaires et tableaux (jamais les octets d'un flux).
function objectIsDangerous(object: PDFObject, depth = 0): boolean {
  if (depth > 40) {
    // Imbrication anormale : refus par prudence.
    return true;
  }

  if (object instanceof PDFStream) {
    return dictionaryIsDangerous(object.dict, depth);
  }

  if (object instanceof PDFDict) {
    return dictionaryIsDangerous(object, depth);
  }

  if (object instanceof PDFArray) {
    return object.asArray().some((item) => objectIsDangerous(item, depth + 1));
  }

  return false;
}

// Supprime les corps de flux avant le contrôle de syntaxe brute.
function stripStreamBodies(raw: string): string {
  return raw.replace(/stream\r?\n[\s\S]*?endstream/g, "stream endstream");
}

async function inspectPdf(bytes: Buffer): Promise<void> {
  assertPdfEnvelope(bytes);

  let pdf: PDFDocument;
  try {
    pdf = await PDFDocument.load(bytes, {
      ignoreEncryption: false,
      throwOnInvalidObject: true,
      updateMetadata: false,
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : "";
    throw new DocumentInspectionError(
      /encrypt/i.test(message) ? "pdf_encrypted" : "invalid_pdf_structure",
    );
  }

  if (pdf.getPageCount() < 1) {
    throw new DocumentInspectionError("empty_pdf");
  }

  // Liste noire structurelle : ce n'est ni un antivirus ni un assainisseur.
  try {
    for (const [, object] of pdf.context.enumerateIndirectObjects()) {
      if (objectIsDangerous(object)) {
        throw new DocumentInspectionError("pdf_active_content_detected");
      }
    }
  } catch (error) {
    if (error instanceof DocumentInspectionError) {
      throw error;
    }
    throw new DocumentInspectionError("pdf_structure_inspection_failed");
  }

  // Contrôle secondaire sur la syntaxe brute hors flux (noms encodés
  // normalisés), pour ce qui ne serait pas référencé par la table xref.
  const syntax = normalizePdfNames(stripStreamBodies(bytes.toString("latin1")));
  if (PDF_RAW_ACTIVE_CONTENT.test(syntax)) {
    throw new DocumentInspectionError("pdf_active_content_detected");
  }
}

function assertImageDimensions(width: number, height: number): void {
  if (
    !Number.isSafeInteger(width) ||
    !Number.isSafeInteger(height) ||
    width < 1 ||
    height < 1 ||
    width * height > MAX_IMAGE_PIXELS
  ) {
    throw new DocumentInspectionError("image_dimensions_not_allowed");
  }
}

function validateJpegEnvelope(input: Buffer): void {
  // Certains appareils ajoutent des octets nuls après l'EOI : tolérés,
  // dans la limite de 1 Kio.
  let end = input.length;
  while (end > 0 && input.length - end < 1024 && input[end - 1] === 0x00) {
    end -= 1;
  }
  const bytes = input.subarray(0, end);

  if (
    bytes.length < 12 ||
    bytes[0] !== 0xff ||
    bytes[1] !== 0xd8 ||
    bytes[bytes.length - 2] !== 0xff ||
    bytes[bytes.length - 1] !== 0xd9
  ) {
    throw new DocumentInspectionError("invalid_jpeg_signature");
  }

  const startOfFrame = new Set([
    0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce,
    0xcf,
  ]);

  let offset = 2;
  let dimensionsFound = false;
  let scanFound = false;

  while (offset < bytes.length - 2 && !scanFound) {
    if (bytes[offset] !== 0xff) {
      throw new DocumentInspectionError("invalid_jpeg_structure");
    }

    while (offset < bytes.length && bytes[offset] === 0xff) offset += 1;
    if (offset >= bytes.length) break;

    const marker = bytes[offset];
    offset += 1;

    // TEM and restart markers do not carry a length.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    if (marker === 0xd9 || marker === 0xd8) break;

    if (offset + 2 > bytes.length) {
      throw new DocumentInspectionError("invalid_jpeg_structure");
    }

    const segmentLength = bytes.readUInt16BE(offset);
    if (segmentLength < 2 || offset + segmentLength > bytes.length) {
      throw new DocumentInspectionError("invalid_jpeg_structure");
    }

    if (startOfFrame.has(marker)) {
      if (segmentLength < 8) {
        throw new DocumentInspectionError("invalid_jpeg_structure");
      }
      const height = bytes.readUInt16BE(offset + 3);
      const width = bytes.readUInt16BE(offset + 5);
      assertImageDimensions(width, height);
      dimensionsFound = true;
    }

    if (marker === 0xda) {
      scanFound = true;
    }

    offset += segmentLength;
  }

  if (!dimensionsFound || !scanFound) {
    throw new DocumentInspectionError("invalid_jpeg_structure");
  }
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n += 1) {
    let value = n;
    for (let k = 0; k < 8; k += 1) {
      value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
    }
    table[n] = value >>> 0;
  }
  return table;
})();

function pngCrc32(bytes: Buffer): number {
  let crc = 0xffffffff;
  for (const byte of bytes) {
    crc = CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function validatePngEnvelope(bytes: Buffer): void {
  if (bytes.length < 45 || !bytes.subarray(0, 8).equals(PNG_SIGNATURE)) {
    throw new DocumentInspectionError("invalid_png_signature");
  }

  let offset = 8;
  let chunkIndex = 0;
  let idatStarted = false;
  let idatEnded = false;
  let iendFound = false;
  let idatFound = false;

  while (offset < bytes.length) {
    if (offset + 12 > bytes.length) {
      throw new DocumentInspectionError("invalid_png_structure");
    }

    const length = bytes.readUInt32BE(offset);
    const type = bytes.toString("ascii", offset + 4, offset + 8);
    const dataStart = offset + 8;
    const dataEnd = dataStart + length;
    const crcOffset = dataEnd;

    if (dataEnd + 4 > bytes.length) {
      throw new DocumentInspectionError("invalid_png_structure");
    }

    if (chunkIndex === 0 && (type !== "IHDR" || length !== 13)) {
      throw new DocumentInspectionError("invalid_png_header");
    }

    if (type === "IHDR") {
      if (chunkIndex !== 0 || length !== 13) {
        throw new DocumentInspectionError("invalid_png_header");
      }

      const width = bytes.readUInt32BE(dataStart);
      const height = bytes.readUInt32BE(dataStart + 4);
      const bitDepth = bytes[dataStart + 8];
      const colorType = bytes[dataStart + 9];
      const compression = bytes[dataStart + 10];
      const filter = bytes[dataStart + 11];
      const interlace = bytes[dataStart + 12];
      assertImageDimensions(width, height);

      const validDepths: Record<number, number[]> = {
        0: [1, 2, 4, 8, 16],
        2: [8, 16],
        3: [1, 2, 4, 8],
        4: [8, 16],
        6: [8, 16],
      };

      if (
        !validDepths[colorType]?.includes(bitDepth) ||
        compression !== 0 ||
        filter !== 0 ||
        (interlace !== 0 && interlace !== 1)
      ) {
        throw new DocumentInspectionError("invalid_png_header");
      }
    }

    if (type === "IDAT") {
      if (idatEnded) {
        throw new DocumentInspectionError("invalid_png_structure");
      }
      idatStarted = true;
      idatFound = true;
    } else if (idatStarted && type !== "IEND") {
      idatEnded = true;
    }

    if (type === "IEND") {
      if (length !== 0 || !idatFound || dataEnd + 4 !== bytes.length) {
        throw new DocumentInspectionError("invalid_png_structure");
      }
      iendFound = true;
    }

    // Verify each chunk CRC before allowing the image parser to consume it.
    const crcInput = bytes.subarray(offset + 4, dataEnd);
    if (pngCrc32(crcInput) !== bytes.readUInt32BE(crcOffset)) {
      throw new DocumentInspectionError("invalid_png_crc");
    }

    // Unknown critical chunks are not accepted. Ancillary chunks can be skipped.
    const isCritical = type.charCodeAt(0) >= 65 && type.charCodeAt(0) <= 90;
    if (isCritical && !["IHDR", "PLTE", "IDAT", "IEND"].includes(type)) {
      throw new DocumentInspectionError("unsupported_png_critical_chunk");
    }

    offset = dataEnd + 4;
    chunkIndex += 1;

    if (iendFound) break;
  }

  if (!iendFound || offset !== bytes.length) {
    throw new DocumentInspectionError("invalid_png_structure");
  }
}

async function inspectImage(bytes: Buffer, mimeType: "image/jpeg" | "image/png") {
  const validator = await PDFDocument.create();

  // pdf-lib lit `data.buffer` sans tenir compte de byteOffset : un Buffer
  // Node issu du pool partagé serait lu à une mauvaise position. On lui
  // fournit donc une copie dont le tampon démarre à l'octet 0.
  const data = Uint8Array.from(bytes);

  try {
    if (mimeType === "image/jpeg") {
      validateJpegEnvelope(bytes);
      await validator.embedJpg(data);
    } else {
      validatePngEnvelope(bytes);
      await validator.embedPng(data);
    }
  } catch (error) {
    if (error instanceof DocumentInspectionError) throw error;
    throw new DocumentInspectionError(
      mimeType === "image/jpeg" ? "invalid_jpeg_structure" : "invalid_png_structure",
    );
  }
}

export async function inspectApplicationDocument(input: {
  bytes: Buffer;
  originalFilename: string;
  declaredMimeType: string;
  maxFileSizeBytes: number;
}): Promise<InspectionResult> {
  const { bytes, originalFilename, declaredMimeType, maxFileSizeBytes } = input;

  if (!Buffer.isBuffer(bytes) || bytes.length === 0) {
    throw new DocumentInspectionError("empty_file");
  }

  const maxSize = Math.min(
    Number.isFinite(maxFileSizeBytes) && maxFileSizeBytes > 0
      ? Math.trunc(maxFileSizeBytes)
      : 10 * 1024 * 1024,
    10 * 1024 * 1024,
  );

  if (bytes.length > maxSize) {
    throw new DocumentInspectionError("file_too_large");
  }

  if (
    originalFilename.length === 0 ||
    originalFilename.length > 255 ||
    /[\u0000-\u001f\u007f/\\]/.test(originalFilename)
  ) {
    throw new DocumentInspectionError("invalid_filename");
  }

  const actualMimeType = detectMimeType(bytes);
  if (!actualMimeType) {
    throw new DocumentInspectionError("unsupported_or_invalid_file_type");
  }

  const normalizedDeclaredMime = declaredMimeType.trim().toLowerCase();
  if (normalizedDeclaredMime !== actualMimeType) {
    throw new DocumentInspectionError("declared_mime_mismatch");
  }

  const extension = extensionOf(originalFilename);
  const validExtension =
    (actualMimeType === "application/pdf" && extension === "pdf") ||
    (actualMimeType === "image/jpeg" && ["jpg", "jpeg"].includes(extension)) ||
    (actualMimeType === "image/png" && extension === "png");

  if (!validExtension) {
    throw new DocumentInspectionError("filename_extension_mismatch");
  }

  if (actualMimeType === "application/pdf") {
    await inspectPdf(bytes);
  } else {
    await inspectImage(bytes, actualMimeType);
  }

  return {
    mimeType: actualMimeType,
    sizeBytes: bytes.length,
    sha256: createHash("sha256").update(bytes).digest("hex"),
  };
}
