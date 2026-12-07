import "server-only";

import { PDFDocument, PDFImage } from "pdf-lib";

import {
  MARGIN,
  PAGE_HEIGHT,
  PAGE_WIDTH,
  TextFlow,
  answerToText,
  formatBytes,
  formatDateTime,
  loadFonts,
  textOf,
} from "./layout";

type Obj = Record<string, unknown>;

export type DossierPiece = {
  item_no: number;
  name: string;
  is_required: boolean;
  /** null : pièce facultative non fournie. */
  file: {
    original_filename: string;
    mime_type: string;
    file_size_bytes: number;
  } | null;
};

export type DossierInput = {
  receiptReference: string | null;
  submittedAt: string;
  candidate: Obj;
  offer: Obj;
  fields: Obj[];
  answers: Map<string, unknown>;
  pieces: DossierPiece[];
  /** Télécharge le fichier d'une pièce (autorisation : RLS Storage). */
  loadFile: (piece: DossierPiece) => Promise<Uint8Array | null>;
};

type Outcome =
  | { kind: "none" }
  | { kind: "merged"; pageCount: number; add: (target: PDFDocument) => Promise<void> }
  | { kind: "separate"; reason: string };

function startsWith(bytes: Uint8Array, signature: number[]): boolean {
  return signature.every((value, index) => bytes[index] === value);
}

const PDF_SIGNATURE = [0x25, 0x50, 0x44, 0x46, 0x2d]; // %PDF-
const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const JPEG_SIGNATURE = [0xff, 0xd8, 0xff];

/**
 * Détermine si une pièce peut être intégrée de façon fiable. La
 * signature binaire est vérifiée avant toute intégration : le type MIME
 * déclaré n'est jamais cru sur parole.
 */
async function prepare(
  piece: DossierPiece,
  loadFile: DossierInput["loadFile"],
): Promise<Outcome> {
  if (!piece.file) {
    return { kind: "none" };
  }

  let bytes: Uint8Array | null;

  try {
    bytes = await loadFile(piece);
  } catch {
    bytes = null;
  }

  if (!bytes || bytes.length === 0) {
    return { kind: "separate", reason: "fichier illisible ou introuvable" };
  }

  const mime = piece.file.mime_type;

  if (mime === "application/pdf") {
    if (!startsWith(bytes, PDF_SIGNATURE)) {
      return { kind: "separate", reason: "signature PDF invalide" };
    }

    try {
      const source = await PDFDocument.load(bytes);
      const count = source.getPageCount();

      if (count === 0) {
        return { kind: "separate", reason: "PDF sans page" };
      }

      return {
        kind: "merged",
        pageCount: count,
        add: async (target) => {
          const pages = await target.copyPages(source, source.getPageIndices());
          pages.forEach((page) => target.addPage(page));
        },
      };
    } catch {
      return { kind: "separate", reason: "PDF protégé ou non intégrable" };
    }
  }

  if (mime === "image/png" || mime === "image/jpeg") {
    const signature = mime === "image/png" ? PNG_SIGNATURE : JPEG_SIGNATURE;

    if (!startsWith(bytes, signature)) {
      return { kind: "separate", reason: "signature d'image invalide" };
    }

    const imageBytes = bytes;

    return {
      kind: "merged",
      pageCount: 1,
      add: async (target) => {
        const image: PDFImage =
          mime === "image/png"
            ? await target.embedPng(imageBytes)
            : await target.embedJpg(imageBytes);

        const maxWidth = PAGE_WIDTH - MARGIN * 2;
        const maxHeight = PAGE_HEIGHT - MARGIN * 2;
        const scale = Math.min(maxWidth / image.width, maxHeight / image.height, 1);
        const width = image.width * scale;
        const height = image.height * scale;
        const page = target.addPage([PAGE_WIDTH, PAGE_HEIGHT]);

        page.drawImage(image, {
          x: (PAGE_WIDTH - width) / 2,
          y: (PAGE_HEIGHT - height) / 2,
          width,
          height,
        });
      },
    };
  }

  return { kind: "separate", reason: "format non intégrable" };
}

async function buildFront(
  input: DossierInput,
  outcomes: Outcome[],
  firstPieceStartPage: number,
): Promise<PDFDocument> {
  const doc = await PDFDocument.create();
  const fonts = await loadFonts(doc);
  const flow = new TextFlow(doc, fonts);

  flow.text("Dossier de candidature", { size: 18, bold: true });
  flow.gap(4);

  if (input.receiptReference) {
    flow.text(`Reçu de soumission : ${input.receiptReference}`, { bold: true });
  }

  flow.keyValue("Soumis le", `${formatDateTime(input.submittedAt)} (heure du Niger)`);

  flow.heading("Offre");
  flow.keyValue("Référence", textOf(input.offer.reference));
  flow.keyValue("Intitulé", textOf(input.offer.title));
  flow.keyValue("Lieu", textOf(input.offer.location));
  flow.keyValue("Période de candidature", `${formatDateTime(input.offer.opens_at)} → ${formatDateTime(input.offer.closes_at)}`);

  flow.heading("Candidat");
  flow.keyValue(
    "Nom",
    `${textOf(input.candidate.first_name, "")} ${textOf(input.candidate.last_name, "")}`.trim() || "—",
  );
  flow.keyValue("Adresse e-mail", textOf(input.candidate.email));
  flow.keyValue("Téléphone", textOf(input.candidate.phone));

  flow.heading("Informations de candidature");

  if (input.fields.length === 0) {
    flow.text("Aucun champ de formulaire.");
  }

  for (const field of input.fields) {
    const key = textOf(field.field_key, "");
    flow.text(textOf(field.label), { bold: true });
    flow.text(
      input.answers.has(key) ? answerToText(input.answers.get(key)) : "Non renseigné",
      { indent: 8 },
    );
    flow.gap(2);
  }

  flow.heading("Index des pièces justificatives");

  let nextPage = firstPieceStartPage;

  input.pieces.forEach((piece, index) => {
    const outcome = outcomes[index];
    const title = `${piece.item_no}. ${piece.name}${piece.is_required ? "" : " (facultative)"}`;

    flow.text(title, { bold: true });

    if (outcome.kind === "none" || !piece.file) {
      flow.text("Non fournie.", { indent: 8 });
    } else {
      flow.text(
        `Fichier : ${piece.file.original_filename} (${formatBytes(piece.file.file_size_bytes)})`,
        { indent: 8 },
      );

      if (outcome.kind === "merged") {
        const last = nextPage + outcome.pageCount - 1;
        flow.text(
          outcome.pageCount === 1
            ? `Intégrée à la page ${nextPage} du présent fichier.`
            : `Intégrée aux pages ${nextPage} à ${last} du présent fichier.`,
          { indent: 8 },
        );
        nextPage = last + 1;
      } else {
        flow.text(
          `Conservée comme fichier séparé (${outcome.reason}) : à télécharger individuellement, pièce n° ${piece.item_no}.`,
          { indent: 8 },
        );
      }
    }

    flow.gap(2);
  });

  // Numérotation des pages de synthèse uniquement.
  const front = doc.getPages();
  front.forEach((page, index) => {
    page.drawText(`Dossier — page ${index + 1}`, {
      x: MARGIN,
      y: MARGIN / 2,
      size: 8,
      font: fonts.regular,
    });
  });

  return doc;
}

/**
 * Dossier PDF consolidé : informations de candidature (données figées),
 * index des pièces, puis pièces intégrables. Aucune donnée interne
 * (observation, évaluation, décision) n'est lue ni écrite.
 */
export async function buildDossierPdf(input: DossierInput): Promise<{
  pdf: Uint8Array;
  separateCount: number;
}> {
  const outcomes: Outcome[] = [];

  for (const piece of input.pieces) {
    outcomes.push(await prepare(piece, input.loadFile));
  }

  // Le nombre de pages de synthèse dépend du texte de l'index ; on le
  // stabilise en reconstruisant jusqu'à obtenir un nombre constant.
  let frontPages = 1;
  let front = await buildFront(input, outcomes, frontPages + 1);

  for (let attempt = 0; attempt < 4; attempt += 1) {
    const count = front.getPageCount();

    if (count === frontPages) {
      break;
    }

    frontPages = count;
    front = await buildFront(input, outcomes, frontPages + 1);
  }

  front.setTitle(
    `Dossier de candidature ${input.receiptReference ?? ""}`.trim(),
  );
  front.setProducer("Plateforme de recrutement");

  for (const outcome of outcomes) {
    if (outcome.kind === "merged") {
      await outcome.add(front);
    }
  }

  return {
    pdf: await front.save(),
    separateCount: outcomes.filter((o) => o.kind === "separate").length,
  };
}
