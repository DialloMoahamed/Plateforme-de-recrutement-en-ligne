// Export PDF d'une liste de candidatures (paysage A4, tableau paginé).
//
// Module autonome (sans import de lib/pdf/layout.ts, qui contient une
// classe incompatible avec l'exécution directe des tests Node).

import { PDFDocument, PDFFont, PDFPage, StandardFonts, rgb } from "pdf-lib";

export type ExportRow = {
  reference: string | null;
  lastName: string | null;
  firstName: string | null;
  status: string;
  submittedAt: string | null;
  matchesFilter: boolean;
};

export type ExportPdfInput = {
  offerLabel: string;
  generatedAt: Date;
  filterSummary: string;
  rows: ExportRow[];
};

const PAGE_WIDTH = 841.89; // A4 paysage
const PAGE_HEIGHT = 595.28;
const MARGIN = 36;
const ROW_HEIGHT = 17;
const HEADER_HEIGHT = 74;
const FOOTER_HEIGHT = 30;
const FONT_SIZE = 9;

const COLUMNS = [
  { title: "N°", width: 30 },
  { title: "Référence de réception", width: 132 },
  { title: "Nom", width: 132 },
  { title: "Prénom", width: 132 },
  { title: "Statut", width: 100 },
  { title: "Soumise le", width: 116 },
  { title: "Correspondance", width: 118 },
];

const TABLE_WIDTH = COLUMNS.reduce((total, column) => total + column.width, 0);
const AVAILABLE_TABLE_WIDTH = PAGE_WIDTH - 2 * MARGIN;

if (TABLE_WIDTH > AVAILABLE_TABLE_WIDTH) {
  throw new Error(
    `Le tableau PDF (${TABLE_WIDTH} pt) dépasse la largeur utile (${AVAILABLE_TABLE_WIDTH} pt).`,
  );
}

const INK = rgb(0.1, 0.12, 0.16);
const GREY = rgb(0.4, 0.43, 0.48);

/** Date et heure en fuseau du Niger (WAT), format français. */
export function formatNiameyDateTime(value: Date | string | null): string {
  if (value === null) {
    return "—";
  }

  const date = value instanceof Date ? value : new Date(value);

  if (Number.isNaN(date.getTime())) {
    return "—";
  }

  return date
    .toLocaleString("fr-FR", {
      timeZone: "Africa/Niamey",
      day: "2-digit",
      month: "2-digit",
      year: "numeric",
      hour: "2-digit",
      minute: "2-digit",
    })
    .replace(/[\u00a0\u202f]/g, " ");
}

function safe(font: PDFFont, text: string): string {
  const supported = new Set(font.getCharacterSet());
  let result = "";

  for (const char of text.replace(/[\u00a0\u202f\u2009\t\r\n]/g, " ")) {
    const code = char.codePointAt(0) ?? 63;
    result += supported.has(code) ? char : "?";
  }

  return result;
}

function fit(font: PDFFont, text: string, maxWidth: number): string {
  const clean = safe(font, text);

  if (font.widthOfTextAtSize(clean, FONT_SIZE) <= maxWidth) {
    return clean;
  }

  let end = clean.length;

  while (end > 0 && font.widthOfTextAtSize(`${clean.slice(0, end)}...`, FONT_SIZE) > maxWidth) {
    end -= 1;
  }

  return `${clean.slice(0, end)}...`;
}

export async function buildApplicationsPdf(input: ExportPdfInput): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  doc.setTitle("Liste de candidatures");
  doc.setProducer("Plateforme de recrutement");
  doc.setCreator("Plateforme de recrutement");

  const regular = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);

  const rowsPerPage = Math.floor(
    (PAGE_HEIGHT - MARGIN - HEADER_HEIGHT - FOOTER_HEIGHT - ROW_HEIGHT) / ROW_HEIGHT,
  );

  const pages: PDFPage[] = [];

  function newPage(): { page: PDFPage; y: number } {
    const page = doc.addPage([PAGE_WIDTH, PAGE_HEIGHT]);
    pages.push(page);

    const first = pages.length === 1;
    let y = PAGE_HEIGHT - MARGIN;

    page.drawText(safe(bold, "Liste de candidatures"), {
      x: MARGIN,
      y: y - 12,
      size: 14,
      font: bold,
      color: INK,
    });

    page.drawText(safe(regular, input.offerLabel), {
      x: MARGIN,
      y: y - 28,
      size: 10,
      font: regular,
      color: INK,
    });

    if (first) {
      page.drawText(
        safe(
          regular,
          `Généré le ${formatNiameyDateTime(input.generatedAt)} (Niamey) - ${input.rows.length} dossier(s) - ${input.filterSummary}`,
        ),
        { x: MARGIN, y: y - 42, size: 8, font: regular, color: GREY },
      );
    }

    y -= HEADER_HEIGHT;

    let x = MARGIN;
    for (const column of COLUMNS) {
      page.drawRectangle({
        x,
        y: y - 4,
        width: column.width,
        height: ROW_HEIGHT,
        color: rgb(0.87, 0.9, 0.94),
      });
      page.drawText(safe(bold, column.title), {
        x: x + 3,
        y,
        size: FONT_SIZE,
        font: bold,
        color: INK,
      });
      x += column.width;
    }

    return { page, y: y - ROW_HEIGHT };
  }

  let { page, y } = newPage();

  input.rows.forEach((row, index) => {
    if (index > 0 && index % rowsPerPage === 0) {
      ({ page, y } = newPage());
    }

    const cells = [
      String(index + 1),
      row.reference ?? "—",
      row.lastName ?? "—",
      row.firstName ?? "—",
      row.status,
      formatNiameyDateTime(row.submittedAt),
      row.matchesFilter ? "Oui" : "Non",
    ];

    let x = MARGIN;
    cells.forEach((cell, cellIndex) => {
      page.drawText(fit(regular, cell, COLUMNS[cellIndex].width - 6), {
        x: x + 3,
        y,
        size: FONT_SIZE,
        font: regular,
        color: INK,
      });
      x += COLUMNS[cellIndex].width;
    });

    page.drawLine({
      start: { x: MARGIN, y: y - 4 },
      end: { x: MARGIN + COLUMNS.reduce((sum, c) => sum + c.width, 0), y: y - 4 },
      thickness: 0.3,
      color: rgb(0.8, 0.82, 0.86),
    });

    y -= ROW_HEIGHT;
  });

  if (input.rows.length === 0) {
    page.drawText(safe(regular, "Aucun dossier ne correspond aux critères."), {
      x: MARGIN,
      y,
      size: FONT_SIZE,
      font: regular,
      color: GREY,
    });
  }

  pages.forEach((current, index) => {
    current.drawText(
      safe(
        regular,
        `Document confidentiel : données personnelles. Aide à l'instruction, ce n'est pas une décision. Page ${index + 1} / ${pages.length}`,
      ),
      { x: MARGIN, y: MARGIN - 10, size: 7, font: regular, color: GREY },
    );
  });

  return doc.save();
}
