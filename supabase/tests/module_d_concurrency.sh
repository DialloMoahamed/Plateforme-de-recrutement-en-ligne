#!/usr/bin/env bash
# ============================================================
# Module D : test de CONCURRENCE RÉELLE (deux sessions PostgreSQL).
#
#   DATABASE_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
#     bash supabase/tests/module_d_concurrency.sh
#
# ATTENTION : contrairement aux autres tests, celui-ci VALIDE (commit)
# ses données, car deux sessions ne peuvent pas partager une transaction
# annulée. L'historique étant immuable, les lignes créées (comptes
# @test.invalid, offre CONC-*, candidatures) restent en base.
# À exécuter uniquement sur une base locale jetable.
# ============================================================
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL est requis (base LOCALE jetable)}"
case "$DATABASE_URL" in
  *127.0.0.1*|*localhost*) ;;
  *) echo "Refus : DATABASE_URL doit pointer vers une base locale." >&2; exit 2 ;;
esac

PSQL=(psql -X -q -t -A "$DATABASE_URL" -v ON_ERROR_STOP=1)
RUN="$(date +%s)$RANDOM"
fail() { echo "ECHEC : $1" >&2; exit 1; }
ok() { echo "OK    : $1"; }

uuid() { "${PSQL[@]}" -c "select gen_random_uuid()"; }
ADMIN1=$(uuid); ADMIN2=$(uuid); CAND1=$(uuid); CAND2=$(uuid); OFFER=$(uuid)

"${PSQL[@]}" >/dev/null <<SQL
insert into auth.users (id,email,phone,email_confirmed_at,phone_confirmed_at,raw_user_meta_data) values
 ('$ADMIN1','conc-a1-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))1',now(),now(),'{}'),
 ('$ADMIN2','conc-a2-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))2',now(),now(),'{}'),
 ('$CAND1','conc-c1-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))3',now(),now(),'{"first_name":"C","last_name":"Un"}'),
 ('$CAND2','conc-c2-$RUN@test.invalid','+2279$(printf '%07d' $((RANDOM*30)))4',now(),now(),'{"first_name":"C","last_name":"Deux"}');
insert into public.user_roles (user_id, role_code) values
 ('$ADMIN1','recruitment_admin'), ('$ADMIN2','recruitment_admin');
insert into public.recruitment_offers (id,reference,title,description,location,opens_at,closes_at)
 values ('$OFFER','CONC-$RUN','Offre concurrence','Description','Niamey',now()-interval '1 day',now()+interval '10 days');
insert into public.evaluation_criteria (offer_id,criterion_key,title,max_points) values ('$OFFER','diplome','Diplôme',10);
alter table public.recruitment_offers disable trigger user;
update public.recruitment_offers set status='published', published_at=now() where id='$OFFER';
alter table public.recruitment_offers enable trigger user;
SQL

make_app() {  # $1 = candidat
  "${PSQL[@]}" <<SQL
select set_config('request.jwt.claims', json_build_object('sub','$1','role','authenticated')::text, false);
set role authenticated;
insert into public.applications (offer_id) values ('$OFFER');
select public.submit_application((select id from public.applications where candidate_id='$1' and offer_id='$OFFER'));
SQL
  "${PSQL[@]}" -c "select id from public.applications where candidate_id='$1' and offer_id='$OFFER'"
}
as_admin() {  # $1 = admin ; SQL sur stdin
  { echo "select set_config('request.jwt.claims', json_build_object('sub','$1','role','authenticated')::text, false); set role authenticated;"; cat; } | "${PSQL[@]}"
}

APP1=$(make_app "$CAND1" | tail -1); APP2=$(make_app "$CAND2" | tail -1)
echo "select public.change_application_status('$APP1','under_review');" | as_admin "$ADMIN1" >/dev/null
echo "select public.change_application_status('$APP2','under_review');" | as_admin "$ADMIN1" >/dev/null

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# ---- Scénario A : deux administrateurs, deux décisions contradictoires ----
# La session 1 tient le verrou 3 s ; la session 2 doit ATTENDRE puis être refusée.
( echo "begin; select public.change_application_status('$APP1','admissible','Décision administrateur 1'); select pg_sleep(3); commit;" \
  | as_admin "$ADMIN1" > "$TMP/a1.out" ) &
sleep 1
START=$(date +%s.%N)
echo "select public.change_application_status('$APP1','non_admissible','Décision administrateur 2');" \
  | as_admin "$ADMIN2" > "$TMP/a2.out"
ELAPSED=$(echo "$(date +%s.%N) - $START" | bc)
wait

grep -q '"ok": true' "$TMP/a1.out" && ok "A1 la première décision est enregistrée" || fail "A1 : $(cat "$TMP/a1.out")"
grep -q 'transition_not_allowed' "$TMP/a2.out" && ok "A2 la seconde décision est refusée (statut déjà admissible)" || fail "A2 : $(cat "$TMP/a2.out")"
[ "$(echo "$ELAPSED > 1.5" | bc)" = 1 ] && ok "A3 la seconde session a attendu le verrou (${ELAPSED}s)" || fail "A3 : pas d'attente (${ELAPSED}s)"
N=$("${PSQL[@]}" -c "select count(*) from public.application_decisions where application_id='$APP1'")
[ "$N" = 1 ] && ok "A4 une seule décision enregistrée" || fail "A4 : $N décisions"
S=$("${PSQL[@]}" -c "select status from public.applications where id='$APP1'")
[ "$S" = admissible ] && ok "A5 statut final cohérent avec l'unique décision" || fail "A5 : $S"

# ---- Scénario B : double clic (même identifiant de demande) ----
REQ=$(uuid)
for i in 1 2; do
  ( echo "select public.change_application_status('$APP2','admissible','Double clic','Dossier recevable',null,'$REQ');" \
    | as_admin "$ADMIN1" > "$TMP/b$i.out" ) &
done
wait
OKS=$(cat "$TMP"/b1.out "$TMP"/b2.out | grep -c '"ok": true' || true)
REPLAYED=$(cat "$TMP"/b1.out "$TMP"/b2.out | grep -c '"replayed": true' || true)
[ "$OKS" = 2 ] && [ "$REPLAYED" = 1 ] && ok "B1 un succès et un rejeu idempotent" || fail "B1 : ok=$OKS replayed=$REPLAYED"
N=$("${PSQL[@]}" -c "select count(*) from public.application_decisions where application_id='$APP2'")
[ "$N" = 1 ] && ok "B2 une seule décision pour le double clic" || fail "B2 : $N décisions"
N=$("${PSQL[@]}" -c "select count(*) from public.notification_jobs where application_id='$APP2' and application_status='admissible'")
D=$("${PSQL[@]}" -c "select count(distinct channel) from public.notification_jobs where application_id='$APP2' and application_status='admissible'")
[ "$N" = "$D" ] && ok "B3 aucune notification dupliquée ($N tâche(s), $D canal/canaux)" || fail "B3 : $N tâches pour $D canaux"
echo "TEST DE CONCURRENCE DU MODULE D : PASSÉ"
