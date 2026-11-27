#!/usr/bin/env bash
# Proof 2 (planning/server/proofs.md): how long deleted text stays in Convex's SQLite file.
# Run from fennec-server/ with the setup up and no session open: FENNEC_KEY=… ./scripts/proof-retention.sh
# Needs sqlite3. Prints a line every 20 s for 20 minutes.
set -euo pipefail
SP=$(mktemp -d); trap 'rm -rf "$SP"' EXIT; K=${FENNEC_KEY:?set FENNEC_KEY}; H="Authorization: Bearer $K"; B=http://127.0.0.1:3211/api/v1
M1="FENNECPROOFA$(openssl rand -hex 4)"; M2="FENNECPROOFB$(openssl rand -hex 4)"; M3="ДОКАЗАТЕЛСТВО$(openssl rand -hex 4)"
SHA=$(printf 'x%.0s' {1..100} | shasum -a 256 | cut -c1-64)
take() { echo "{\"id\":\"p$1\",\"created_at\":\"2026-11-25T10:00:00Z\",\"duration_seconds\":3,\"text\":\"$2 take $1\",\"text_version\":\"v1\",\"state\":\"approved\",\"to_check\":null,\"reviewed\":false,\"transcriptions\":[{\"model\":\"m\",\"text\":\"$2 heard $1\"}],\"audio\":{\"bytes\":100,\"sha256\":\"$SHA\"}}"; }
curl -sf -o /dev/null -H "$H" -X POST $B/session -d "{\"format\":1,\"language\":\"bg\",\"takes\":[$(take 1 $M1),$(take 2 $M1),$(take 3 $M3),$(take 4 $M3),$(take 5 $M1)]}"
LINK=$(curl -s -H "$H" -X POST $B/session/web-link | python3 -c 'import json,sys;print(json.load(sys.stdin)["url"].split("#link=")[1])')
TOK=$(docker compose run --rm init run auth:signIn "{\"link\":\"$LINK\"}" 2>/dev/null | tail -1 | tr -d '"')
TID=$(docker compose run --rm init run web:takes "{\"token\":\"$TOK\",\"paginationOpts\":{\"numItems\":5,\"cursor\":null}}" 2>/dev/null | python3 -c 'import json,sys;print(json.loads(sys.stdin.read())["page"][0]["id"])')
docker compose run --rm init run web:edit "{\"token\":\"$TOK\",\"takeId\":\"$TID\",\"text\":\"$M2 edited\"}" >/dev/null 2>&1
measure() {
  docker compose cp backend:/convex/data/db.sqlite3 $SP/p2.sqlite3 >/dev/null 2>&1
  local rows idx raw
  rows=$(sqlite3 $SP/p2.sqlite3 "SELECT count(*) FROM documents WHERE json_value LIKE '%FENNECPROOF%' OR instr(json_value, '$M3') > 0")
  idx=$(sqlite3 $SP/p2.sqlite3 "SELECT count(*) FROM indexes WHERE instr(key, CAST('FENNECPROOF' AS BLOB)) > 0")
  raw=$(for m in $M1 $M2 $M3; do LC_ALL=C grep -a -o "$m" $SP/p2.sqlite3 | wc -l; done | paste -sd+ - | bc)
  printf '%6s s  rows %3s  index keys %s  raw byte matches %4s  file %s bytes\n' "$1" "$rows" "$idx" "$raw" "$(wc -c < $SP/p2.sqlite3 | tr -d ' ')"
}
echo "markers: $M1 $M2 $M3 (5 takes, 1 web edit)"
measure before
curl -sf -o /dev/null -H "$H" -X DELETE $B/session
T0=$(date +%s)
until [ "$(curl -s -o /dev/null -w '%{http_code}' -H "$H" $B/session)" = 404 ]; do sleep 0.5; done
echo "session deleted (API 404) after $(( $(date +%s) - T0 )) s"
for _ in $(seq 1 60); do
  measure $(( $(date +%s) - T0 ))
  sleep 20
done
