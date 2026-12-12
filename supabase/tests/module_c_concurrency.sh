#!/usr/bin/env bash
# ============================================================
# Module C : test de CONCURRENCE RÉELLE (sessions PostgreSQL simultanées).
#
#   DATABASE_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
#     bash supabase/tests/module_c_concurrency.sh
#
# ATTENTION : ce script VALIDE (commit) ses données, car plusieurs sessions
# ne peuvent pas partager une transaction annulée. Les lignes créées
# (comptes @test.invalid, offre CONC-C-*, candidatures, évaluations,
# historique immuable, journal d'audit) restent en base.
# À exécuter UNIQUEMENT sur une base locale jetable.
#
# Scénarios :
#   1. deux évaluateurs notent le même dossier en même temps ;
#   2. double clic : deux demandes identiques (même request_id) en même temps ;
#   3. double clic sans request_id : une seule soumission aboutit ;
#   4. saisie pendant un changement de statut : la saisie attend le verrou,
#      voit le nouveau statut (shortlisted) et est refusée.
# ============================================================
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL est requis (base LOCALE jetable)}"
case "$DATABASE_URL" in
  *127.0.0.1*|*localhost*) ;;
  *) echo "Refus : DATABASE_URL doit pointer vers une base locale." >&2; exit 2 ;;
esac

PSQL=(psql -X -q -t -A "$DATABASE_URL" -v ON_ERROR_STOP=1)
RUN="$(date +%s)$RANDOM"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "ECHEC : $1" >&2; exit 1; }
ok() { echo "OK    : $1"; }

uuid() { "${PSQL[@]}" -c "select gen_random_uuid()"; }
ADMIN1=$(uuid); ADMIN2=$(uuid); CAND1=$(uuid); CAND2=$(uuid); CAND3=$(uuid); OFFER=$(uuid)

"${PSQL[@]}" >/dev/null <<SQL
insert into auth.users (id,email,phone,email_confirmed_at,phone_confirmed_at,raw_user_meta_data) values
 ('$ADMIN1','cc-a1-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))1',now(),now(),'{}'),
 ('$ADMIN2','cc-a2-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))2',now(),now(),'{}'),
 ('$CAND1','cc-c1-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))3',now(),now(),'{"first_name":"C","last_name":"Un"}'),
 ('$CAND2','cc-c2-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))4',now(),now(),'{"first_name":"C","last_name":"Deux"}'),
 ('$CAND3','cc-c3-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))5',now(),now(),'{"first_name":"C","last_name":"Trois"}');
insert into public.user_roles (user_id, role_code) values
 ('$ADMIN1','recruitment_admin'), ('$ADMIN2','recruitment_admin');
insert into public.recruitment_offers (id,reference,title,description,location,opens_at,closes_at)
 values ('$OFFER','CONC-C-$RUN','Offre concurrence C','Description','Niamey',now()-interval '1 day',now()+interval '10 days');
insert into public.evaluation_criteria (offer_id,criterion_key,title,max_points) values ('$OFFER','diplome','Diplôme',10);
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers set status='published', published_at=now() where id='$OFFER';
alter table public.recruitment_offers enable trigger user;
SQL

CRIT=$("${PSQL[@]}" -c "select id from public.evaluation_criteria where offer_id='$OFFER'")

make_app() {  # $1 = candidat
  "${PSQL[@]}" >/dev/null <<SQL
select set_config('request.jwt.claims', json_build_object('sub','$1','role','authenticated')::text, false);
set role authenticated;
insert into public.applications (offer_id) values ('$OFFER');
select public.submit_application((select id from public.applications where candidate_id='$1' and offer_id='$OFFER'));
SQL
  "${PSQL[@]}" -c "select id from public.applications where candidate_id='$1' and offer_id='$OFFER'"
}

# SQL lu sur stdin, exécuté en tant que l'utilisateur $1.
as_user() {
  { echo "select set_config('request.jwt.claims', json_build_object('sub','$1','role','authenticated')::text, false); set role authenticated;"; cat; } | "${PSQL[@]}"
}

APP1=$(make_app "$CAND1"); APP2=$(make_app "$CAND2"); APP3=$(make_app "$CAND3")
for A in "$APP1" "$APP2" "$APP3"; do
  echo "select public.change_application_status('$A','under_review');" | as_user "$ADMIN1" >/dev/null
done

SAVE() {  # $1 = user ; $2 = app ; $3 = note ; $4 = submit ; $5 = request_id|null
  local req="null"; [ "$5" != "null" ] && req="'$5'"
  echo "select public.save_evaluation('$2', '[{\"criterion_id\":\"$CRIT\",\"score\":$3}]'::jsonb, null, $4, null, $req)::text;" | as_user "$1" | tail -1
}

# ---- 1. Deux évaluateurs simultanés sur le même dossier ----
SAVE "$ADMIN1" "$APP1" 7 true null >"$TMP/e1" &
P1=$!
SAVE "$ADMIN2" "$APP1" 9 true null >"$TMP/e2" &
P2=$!
wait $P1 || fail "évaluateur 1 : erreur"
wait $P2 || fail "évaluateur 2 : erreur"
grep -q '"ok": true' "$TMP/e1" || fail "évaluateur 1 refusé : $(cat "$TMP/e1")"
grep -q '"ok": true' "$TMP/e2" || fail "évaluateur 2 refusé : $(cat "$TMP/e2")"
N=$("${PSQL[@]}" -c "select count(*) from public.evaluations where application_id='$APP1' and status='submitted'")
[ "$N" = "2" ] || fail "attendu 2 évaluations soumises, obtenu $N"
ok "1. deux évaluateurs simultanés : 2 évaluations indépendantes soumises"

# ---- 2. Double clic : même request_id en parallèle ----
REQ=$(uuid)
SAVE "$ADMIN1" "$APP2" 6 true "$REQ" >"$TMP/d1" &
P1=$!
SAVE "$ADMIN1" "$APP2" 6 true "$REQ" >"$TMP/d2" &
P2=$!
wait $P1 || fail "double clic 1 : erreur"
wait $P2 || fail "double clic 2 : erreur"
grep -q '"ok": true' "$TMP/d1" || fail "double clic 1 refusé : $(cat "$TMP/d1")"
grep -q '"ok": true' "$TMP/d2" || fail "double clic 2 refusé : $(cat "$TMP/d2")"
REPLAYS=$(cat "$TMP/d1" "$TMP/d2" | grep -c '"replayed": true' || true)
[ "$REPLAYS" = "1" ] || fail "attendu exactement 1 rejeu, obtenu $REPLAYS"
N=$("${PSQL[@]}" -c "select count(*) from public.evaluation_revisions where application_id='$APP2'")
[ "$N" = "1" ] || fail "attendu 1 révision, obtenu $N"
ok "2. double clic (même request_id) : un traitement, un rejeu, une seule révision"

# ---- 3. Double clic sans request_id : une seule soumission aboutit ----
SAVE "$ADMIN2" "$APP3" 5 true null >"$TMP/s1" &
P1=$!
SAVE "$ADMIN2" "$APP3" 5 true null >"$TMP/s2" &
P2=$!
wait $P1 || fail "soumission 1 : erreur"
wait $P2 || fail "soumission 2 : erreur"
GOOD=$(cat "$TMP/s1" "$TMP/s2" | grep -c '"ok": true' || true)
BAD=$(cat "$TMP/s1" "$TMP/s2" | grep -c 'evaluation_submitted' || true)
[ "$GOOD" = "1" ] && [ "$BAD" = "1" ] || fail "attendu 1 succès + 1 refus evaluation_submitted ($GOOD/$BAD)"
N=$("${PSQL[@]}" -c "select count(*) from public.evaluations where application_id='$APP3'")
[ "$N" = "1" ] || fail "attendu 1 évaluation, obtenu $N"
ok "3. double soumission sans request_id : 1 succès, 1 refus explicite, 1 évaluation"

# ---- 4. Saisie pendant un changement de statut ----
CAND4=$(uuid)
"${PSQL[@]}" >/dev/null <<SQL
insert into auth.users (id,email,phone,email_confirmed_at,phone_confirmed_at,raw_user_meta_data) values
 ('$CAND4','cc-c4-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))6',now(),now(),'{"first_name":"C","last_name":"Quatre"}');
SQL
APP4=$(make_app "$CAND4")
echo "select public.change_application_status('$APP4','under_review');" | as_user "$ADMIN1" >/dev/null
echo "select public.change_application_status('$APP4','admissible','conforme');" | as_user "$ADMIN1" >/dev/null

# Session A : passe en shortlisted et garde sa transaction ouverte 4 secondes.
{
  echo "select set_config('request.jwt.claims', json_build_object('sub','$ADMIN1','role','authenticated')::text, false); set role authenticated;"
  echo "begin;"
  echo "select public.change_application_status('$APP4','shortlisted','présélection')::text;"
  echo "select pg_sleep(4);"
  echo "commit;"
} | "${PSQL[@]}" >"$TMP/a.out" &
PA=$!
sleep 1.5
T0=$(date +%s)
SAVE "$ADMIN2" "$APP4" 8 false null >"$TMP/b.out"
T1=$(date +%s)
wait $PA || fail "session de changement de statut : erreur"
grep -q '"ok": true' "$TMP/a.out" || fail "changement de statut refusé : $(cat "$TMP/a.out")"
grep -q 'window_closed' "$TMP/b.out" || fail "la saisie concurrente aurait dû être refusée (window_closed) : $(cat "$TMP/b.out")"
WAIT=$((T1 - T0))
[ "$WAIT" -ge 2 ] || fail "la saisie n'a pas attendu le verrou (attente de ${WAIT}s seulement)"
N=$("${PSQL[@]}" -c "select count(*) from public.evaluation_scores es join public.evaluations e on e.id=es.evaluation_id where e.application_id='$APP4'")
[ "$N" = "0" ] || fail "aucune note ne devait être écrite, obtenu $N"
ST=$("${PSQL[@]}" -c "select status from public.applications where id='$APP4'")
[ "$ST" = "shortlisted" ] || fail "statut attendu shortlisted, obtenu $ST"
ok "4. saisie pendant le passage en shortlisted : attente du verrou (${WAIT}s), puis refus window_closed, aucune note écrite"

echo "TOUS LES TESTS DE CONCURRENCE DU MODULE C SONT PASSÉS"
