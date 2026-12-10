import { parseSearchBody } from "@/lib/api/application-search";
import { requireSession } from "@/lib/api/admin-session";
import { requestContext } from "@/lib/api/audit";
import {
  databaseErrorResponse,
  errorResponse,
  isUuid,
  readJsonObject,
} from "@/lib/api/http";
import {
  buildApplicationsPdf,
  formatNiameyDateTime,
  type ExportRow,
} from "@/lib/export/applications-pdf";
import { buildXlsx } from "@/lib/export/xlsx";

/** Plafond provisoire de lignes par export (décision D28). */
const MAX_EXPORT_ROWS = 2000;
const PAGE_SIZE = 100;

type SearchRow = {
  application_id: string;
  status: string;
  submitted_at: string | null;
  candidate_first_name: string | null;
  candidate_last_name: string | null;
  matches_filter: boolean;
  total_count: number | string;
};

function fileSafe(value: string): string {
  return value.replace(/[^A-Za-z0-9_-]/g, "-").slice(0, 40) || "offre";
}

/**
 * POST /api/admin/offers/{offerId}/applications/export
 *
 * Corps : mêmes critères que la recherche (filter_id, criteria,
 * match_mode, scope, statuses, search, sort_field, sort_direction) plus
 * { "format": "xlsx" | "pdf" } ; limit et offset sont ignorés.
 *
 * Exporte les dossiers que l'appelant a le droit de consulter, rien de
 * plus. Colonnes : référence de réception, nom, prénom, statut, date de
 * soumission, correspondance. Aucune coordonnée (e-mail, téléphone).
 *
 * Droit « applications.export » vérifié en base AVANT la recherche ;
 * l'export est inscrit au journal AVANT la livraison du fichier (si
 * l'inscription échoue, rien n'est livré).
 */
export async function POST(
  request: Request,
  { params }: { params: Promise<{ offerId: string }> },
) {
  const session = await requireSession();

  if (!session.ok) {
    return session.response;
  }

  const { offerId } = await params;

  if (!isUuid(offerId)) {
    return errorResponse(400, "Identifiant d'offre invalide.");
  }

  const body = (await readJsonObject(request)) ?? {};
  const format = body.format;

  if (format !== "xlsx" && format !== "pdf") {
    return errorResponse(400, "Le champ « format » doit valoir « xlsx » ou « pdf ».");
  }

  const parsed = parseSearchBody(offerId, body, { limit: PAGE_SIZE });

  if (!parsed.ok) {
    return parsed.response;
  }

  const { supabase } = session;

  const { data: authorization, error: authorizationError } = await supabase.rpc(
    "authorize_application_export",
    { p_offer_id: offerId },
  );

  if (authorizationError) {
    return databaseErrorResponse(authorizationError);
  }

  if (authorization !== "authorized") {
    return errorResponse(
      403,
      "Vous n'êtes pas autorisé à exporter des candidatures.",
    );
  }

  // Parcours paginé : la fonction SQL borne chaque page à 100 lignes.
  const rows: SearchRow[] = [];
  let total = 0;

  for (let offset = 0; offset < MAX_EXPORT_ROWS; offset += PAGE_SIZE) {
    const { data, error } = await supabase.rpc("search_applications", {
      ...parsed.params,
      p_limit: PAGE_SIZE,
      p_offset: offset,
    });

    if (error) {
      return databaseErrorResponse(error);
    }

    const page = (data ?? []) as SearchRow[];

    if (offset === 0) {
      total = page.length > 0 ? Number(page[0].total_count) : 0;

      if (total > MAX_EXPORT_ROWS) {
        return errorResponse(
          422,
          `Le résultat dépasse ${MAX_EXPORT_ROWS} dossiers (${total}) : affinez les filtres avant d'exporter.`,
        );
      }
    }

    rows.push(...page);

    if (page.length < PAGE_SIZE || rows.length >= total) {
      break;
    }
  }

  // Références de réception (lecture soumise à la RLS).
  const references = new Map<string, string>();

  for (let index = 0; index < rows.length; index += PAGE_SIZE) {
    const ids = rows.slice(index, index + PAGE_SIZE).map((row) => row.application_id);

    const { data, error } = await supabase
      .from("application_receipts")
      .select("application_id, reference")
      .in("application_id", ids);

    if (error) {
      return databaseErrorResponse(error);
    }

    for (const receipt of data ?? []) {
      references.set(receipt.application_id, receipt.reference);
    }
  }

  const { data: offer } = await supabase
    .from("recruitment_offers")
    .select("reference, title")
    .eq("id", offerId)
    .maybeSingle();

  const offerLabel = offer
    ? `${offer.reference} - ${offer.title}`
    : `Offre ${offerId}`;

  const now = new Date();

  const exportRows: ExportRow[] = rows.map((row) => ({
    reference: references.get(row.application_id) ?? null,
    lastName: row.candidate_last_name,
    firstName: row.candidate_first_name,
    status: row.status,
    submittedAt: row.submitted_at,
    matchesFilter: row.matches_filter,
  }));

  const criteria = {
    filter_id: parsed.params.p_filter_id,
    scope: parsed.params.p_scope,
    match_mode: parsed.params.p_match_mode,
    statuses: parsed.params.p_statuses,
    criteria_count: parsed.params.p_criteria?.length ?? 0,
    search_used: parsed.params.p_search !== null && parsed.params.p_search !== "",
  };

  const filterSummary = `portée : ${parsed.params.p_scope}${
    parsed.params.p_filter_id ? ", filtre enregistré" : ""
  }${criteria.criteria_count > 0 ? `, ${criteria.criteria_count} critère(s)` : ""}${
    criteria.search_used ? ", recherche texte" : ""
  }`;

  let file: Uint8Array;
  let contentType: string;

  if (format === "pdf") {
    file = await buildApplicationsPdf({
      offerLabel,
      generatedAt: now,
      filterSummary,
      rows: exportRows,
    });
    contentType = "application/pdf";
  } else {
    file = buildXlsx(
      {
        sheetName: "Candidatures",
        columns: [
          { header: "N°", width: 6 },
          { header: "Référence de réception", width: 26 },
          { header: "Nom", width: 24 },
          { header: "Prénom", width: 24 },
          { header: "Statut", width: 18 },
          { header: "Soumise le", width: 20 },
          { header: "Correspondance", width: 16 },
        ],
        rows: exportRows.map((row, index) => [
          index + 1,
          row.reference,
          row.lastName,
          row.firstName,
          row.status,
          formatNiameyDateTime(row.submittedAt),
          row.matchesFilter ? "Oui" : "Non",
        ]),
      },
      now,
    );
    contentType =
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
  }

  // Inscription au journal AVANT la livraison : échec = rien n'est livré.
  const { error: recordError } = await supabase.rpc("record_application_export", {
    p_offer_id: offerId,
    p_format: format,
    p_row_count: exportRows.length,
    p_criteria: criteria,
    p_context: requestContext(request),
  });

  if (recordError) {
    return databaseErrorResponse(recordError);
  }

  const stamp = now.toISOString().slice(0, 10).replace(/-/g, "");
  const filename = `candidatures_${fileSafe(offer?.reference ?? offerId)}_${stamp}.${format}`;

  return new Response(Buffer.from(file), {
    status: 200,
    headers: {
      "Content-Type": contentType,
      "Content-Disposition": `attachment; filename="${filename}"`,
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
