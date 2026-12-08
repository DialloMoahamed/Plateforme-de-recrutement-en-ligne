import "server-only";

import { createHash } from "node:crypto";
import { PDFDocument } from "pdf-lib";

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
const PDF_ACTIVE_CONTENT =
  /\/(?:JavaScript|JS|OpenAction|AA|Launch|EmbeddedFiles|RichMedia|XFA|SubmitForm|ImportData|GoToR)\b/i;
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

  const header = bytes.subarray(0, Math.min(bytes.length, 1024)).toString("latin1");
  if (header.includes(PDF_HEADER)) {
    return "application/pdf";
  }

  return null;
}

function assertPdfEnvelope(bytes: Buffer): void {
  const header = bytes
    .subarray(0, Math.min(bytes.length, 1024))
    .toString("latin1");
  const trailer = bytes
    .subarray(Math.max(0, bytes.length - 4096))
    .toString("latin1");

  if (!header.includes(PDF_HEADER) || !trailer.includes("%%EOF")) {
    throw new DocumentInspectionError("invalid_pdf_signature");
  }
}

function normalizePdfNames(value: string): string {
  return value.replace(/#([0-9a-f]{2})/gi, (_match, hex: string) =>
    String.fromCharCode(Number.parseInt(hex, 16)),
  );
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
  } catch {
    throw new DocumentInspectionError("invalid_pdf_structure");
  }

  if (pdf.getPageCount() < 1) {
    throw new DocumentInspectionError("empty_pdf");
  }

  // Inspect the raw syntax and parsed indirect objects. This is a conservative
  // structural deny-list, not an antivirus engine or a PDF sanitizer.
  const rawSyntax = bytes.toString("latin1");
  if (PDF_ACTIVE_CONTENT.test(normalizePdfNames(rawSyntax))) {
    throw new DocumentInspectionError("pdf_active_content_detected");
  }

  try {
    for (const [, object] of pdf.context.enumerateIndirectObjects()) {
      const serialized = normalizePdfNames(object.toString());
      if (PDF_ACTIVE_CONTENT.test(serialized)) {
        throw new DocumentInspectionError("pdf_active_content_detected");
      }
    }

    if (PDF_ACTIVE_CONTENT.test(normalizePdfNames(pdf.catalog.toString()))) {
      throw new DocumentInspectionError("pdf_active_content_detected");
    }
  } catch (error) {
    if (error instanceof DocumentInspectionError) {
      throw error;
    }
    throw new DocumentInspectionError("pdf_structure_inspection_failed");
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

function validateJpegEnvelope(bytes: Buffer): void {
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

  try {
    if (mimeType === "image/jpeg") {
      validateJpegEnvelope(bytes);
      await validator.embedJpg(bytes);
    } else {
      validatePngEnvelope(bytes);
      await validator.embedPng(bytes);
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
