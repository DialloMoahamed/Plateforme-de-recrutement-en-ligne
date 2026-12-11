import { readRoute } from "@/lib/applications/status-routes";

/**
 * GET /api/admin/application-status/transitions
 * Nomenclature des statuts et matrice des transitions (source de vérité :
 * base de données), avec le droit de l'appelant pour chaque transition.
 */
export const GET = readRoute("transitions");
