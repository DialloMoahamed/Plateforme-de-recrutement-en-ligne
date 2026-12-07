import "server-only";

import {
  PDFDocument,
  PDFFont,
  PDFPage,
  StandardFonts,
  rgb,
} from "pdf-lib";

export const PAGE_WIDTH = 595.28; // A4
export const PAGE_HEIGHT = 841.89;
export const MARGIN = 56;

const characterSets = new WeakMap<PDFFont, Set<number>>();

/**
 * Les polices standard PDF ne couvrent que WinAnsi. Tout caractère non
 * encodable (emoji, alphabets non latins…) est remplacé par « ? » au lieu
 * de faire échouer la génération. Les espaces spéciaux (insécable fine
 * des dates françaises) deviennent des espaces simples.
 */
export function sanitizeText(font: PDFFont, text: string): string {
  let supported = characterSets.get(font);

  if (!supported) {
    supported = new Set(font.getCharacterSet());
    characterSets.set(font, supported);
  }

  let result = "";

  for (const char of text.replace(/[\u00a0\u202f\u2009\t]/g, " ")) {
    if (char === "\n") {
      result += char;
      continue;
    }

    const code = char.codePointAt(0) ?? 63;
    result += supported.has(code) ? char : "?";
  }

  return result;
}

export function wrapText(
  font: PDFFont,
  text: string,
  size: number,
  maxWidth: number,
): string[] {
  const lines: string[] = [];

  for (const paragraph of sanitizeText(font, text).split("\n")) {
    let current = "";

    for (const rawWord of paragraph.split(" ")) {
      // Découpe les mots plus larges que la ligne.
      let word = rawWord;

      while (font.widthOfTextAtSize(word, size) > maxWidth && word.length > 1) {
        let cut = word.length - 1;

        while (cut > 1 && font.widthOfTextAtSize(word.slice(0, cut), size) > maxWidth) {
          cut -= 1;
        }

        if (current) {
          lines.push(current);
          current = "";
        }

        lines.push(word.slice(0, cut));
        word = word.slice(cut);
      }

      const candidate = current ? `${current} ${word}` : word;

      if (font.widthOfTextAtSize(candidate, size) <= maxWidth) {
        current = candidate;
      } else {
        if (current) {
          lines.push(current);
        }
        current = word;
      }
    }

    lines.push(current);
  }

  return lines;
}

/** Date et heure en fuseau du Niger (WAT), format français. */
export function formatDateTime(value: unknown): string {
  if (typeof value !== "string" || Number.isNaN(Date.parse(value))) {
    return "—";
  }

  return new Date(value)
    .toLocaleString("fr-FR", {
      timeZone: "Africa/Niamey",
      day: "2-digit",
      month: "2-digit",
      year: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    })
    .replace(/[\u00a0\u202f]/g, " ");
}

export function formatBytes(value: unknown): string {
  const bytes = typeof value === "number" ? value : Number(value);

  if (!Number.isFinite(bytes) || bytes < 0) {
    return "—";
  }

  if (bytes < 1024) {
    return `${bytes} o`;
  }

  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} Ko`;
  }

  return `${(bytes / (1024 * 1024)).toFixed(1)} Mo`;
}

export function textOf(value: unknown, fallback = "—"): string {
  if (typeof value === "string" && value.trim() !== "") {
    return value;
  }

  if (typeof value === "number" || typeof value === "boolean") {
    return String(value);
  }

  return fallback;
}

/** Texte lisible pour une réponse de formulaire (jsonb). */
export function answerToText(value: unknown): string {
  if (value === null || value === undefined) {
    return "—";
  }

  if (typeof value === "boolean") {
    return value ? "Oui" : "Non";
  }

  if (Array.isArray(value)) {
    return value.map((item) => answerToText(item)).join(", ");
  }

  if (typeof value === "object") {
    return JSON.stringify(value);
  }

  return textOf(value);
}

export type Fonts = { regular: PDFFont; bold: PDFFont };

export async function loadFonts(doc: PDFDocument): Promise<Fonts> {
  return {
    regular: await doc.embedFont(StandardFonts.Helvetica),
    bold: await doc.embedFont(StandardFonts.HelveticaBold),
  };
}

/** Écrit du texte de haut en bas, avec saut de page automatique. */
export class TextFlow {
  page: PDFPage;
  private y = 0;

  constructor(
    private readonly doc: PDFDocument,
    private readonly fonts: Fonts,
  ) {
    this.page = this.addPage();
  }

  private addPage(): PDFPage {
    const page = this.doc.addPage([PAGE_WIDTH, PAGE_HEIGHT]);
    this.y = PAGE_HEIGHT - MARGIN;
    return page;
  }

  gap(points: number) {
    this.y -= points;
  }

  private ensure(height: number) {
    if (this.y - height < MARGIN) {
      this.page = this.addPage();
    }
  }

  text(
    value: string,
    options: { size?: number; bold?: boolean; indent?: number; color?: [number, number, number] } = {},
  ) {
    const size = options.size ?? 10;
    const indent = options.indent ?? 0;
    const font = options.bold ? this.fonts.bold : this.fonts.regular;
    const color = options.color ?? [0, 0, 0];
    const lineHeight = size * 1.35;

    for (const line of wrapText(
      font,
      value,
      size,
      PAGE_WIDTH - MARGIN * 2 - indent,
    )) {
      this.ensure(lineHeight);
      this.y -= lineHeight;
      this.page.drawText(line, {
        x: MARGIN + indent,
        y: this.y,
        size,
        font,
        color: rgb(color[0], color[1], color[2]),
      });
    }
  }

  heading(value: string, size = 13) {
    this.gap(8);
    this.text(value, { size, bold: true });
    this.gap(2);
  }

  keyValue(label: string, value: string) {
    this.text(`${label} : ${value}`, { indent: 0 });
  }
}
