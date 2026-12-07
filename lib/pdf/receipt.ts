import "server-only";

import { PDFDocument } from "pdf-lib";

import {
  TextFlow,
  formatBytes,
  formatDateTime,
  loadFonts,
  textOf,
} from "./layout";

export type ReceiptRecord = {
  reference: string;
  issued_at: string;
  content_hash: string;
  payload: Record<string, unknown>;
};

type Obj = Record<string, unknown>;

function asObject(value: unknown): Obj {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Obj)
    : {};
}

/**
 * Génère le PDF du reçu à partir du contenu FIGÉ stocké en base
 * (application_receipts.payload). Aucune autre table n'est lue : le
 * document ne peut donc contenir aucune donnée interne.
 */
export async function buildReceiptPdf(
  receipt: ReceiptRecord,
): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  doc.setTitle(`Reçu de soumission ${receipt.reference}`);
  doc.setProducer("Plateforme de recrutement");

  const fonts = await loadFonts(doc);
  const flow = new TextFlow(doc, fonts);

  const candidate = asObject(receipt.payload.candidate);
  const offer = asObject(receipt.payload.offer);
  const documents = Array.isArray(receipt.payload.documents)
    ? receipt.payload.documents.map(asObject)
    : [];

  flow.text("Reçu de soumission de candidature", { size: 18, bold: true });
  flow.gap(6);
  flow.text(`Référence du reçu : ${receipt.reference}`, { size: 12, bold: true });
  flow.text(`Date et heure de soumission : ${formatDateTime(receipt.issued_at)} (heure du Niger)`);

  flow.heading("Offre de recrutement");
  flow.keyValue("Référence", textOf(offer.reference));
  flow.keyValue("Intitulé", textOf(offer.title));
  flow.keyValue("Lieu", textOf(offer.location));
  flow.keyValue("Ouverture des candidatures", formatDateTime(offer.opens_at));
  flow.keyValue("Clôture des candidatures", formatDateTime(offer.closes_at));

  flow.heading("Candidat");
  flow.keyValue(
    "Nom",
    `${textOf(candidate.first_name, "")} ${textOf(candidate.last_name, "")}`.trim() || "—",
  );
  flow.keyValue("Adresse e-mail", textOf(candidate.email));

  flow.heading("Pièces déposées");

  if (documents.length === 0) {
    flow.text("Aucune pièce déposée.");
  }

  documents.forEach((item, index) => {
    flow.text(
      `${index + 1}. ${textOf(item.name)} — ${textOf(item.original_filename)} (${formatBytes(item.file_size_bytes)})`,
      { indent: 8 },
    );
  });

  flow.heading("Informations");
  flow.text(
    "Ce reçu atteste du dépôt de la candidature à la date indiquée. Il ne préjuge d'aucune décision relative à la recevabilité ou à la sélection.",
    { size: 9 },
  );
  flow.gap(6);
  flow.text(`Empreinte du contenu (SHA-256) : ${receipt.content_hash}`, {
    size: 7,
    color: [0.4, 0.4, 0.4],
  });

  return doc.save();
}
