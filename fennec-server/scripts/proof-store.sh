#!/usr/bin/env bash
# Proof 3 (planning/server/proofs.md): the file store deletes for real, plays with seeking and
# refuses a bad upload. Run from fennec-server/ with the setup up: FENNEC_KEY=… ./scripts/proof-store.sh
# Ends once the take's bytes are gone from the store's disk (about 10 minutes).
set -euo pipefail
SP=$(mktemp -d); trap 'rm -rf "$SP"' EXIT; K=${FENNEC_KEY:?set FENNEC_KEY}; H="Authorization: Bearer $K"; B=http://127.0.0.1:3211/api/v1
IMG=ghcr.io/convex/convex-backend:cf39368b85da10d95522e27960d57833c048ea56
MARK="FENNECAUDIO$(openssl rand -hex 6)"
# A 16 kHz mono WAV of noise, ~6 s, with the marker in it so it can be found on disk.
python3 -c "
import struct,os,sys
pcm=os.urandom(192000)+b'$MARK'*10
sys.stdout.buffer.write(b'RIFF'+struct.pack('<I',36+len(pcm))+b'WAVEfmt '+struct.pack('<IHHIIHH',16,1,1,16000,32000,2,16)+b'data'+struct.pack('<I',len(pcm))+pcm)" > $SP/p3.wav
BYTES=$(wc -c < $SP/p3.wav | tr -d " "); SHA=$(shasum -a 256 $SP/p3.wav | cut -c1-64); DONE="{\"sha256\":\"$SHA\",\"bytes\":$BYTES}"
until [ "$(curl -s -o /dev/null -w '%{http_code}' -H "$H" $B/session)" = 404 ]; do sleep 1; done
curl -sf -o /dev/null -H "$H" -X POST $B/session -d "{\"format\":1,\"language\":\"en\",\"takes\":[{\"id\":\"p3\",\"created_at\":\"2026-11-25T10:00:00Z\",\"duration_seconds\":6,\"text\":\"proof three\",\"text_version\":\"v1\",\"state\":\"approved\",\"to_check\":null,\"reviewed\":false,\"transcriptions\":[],\"audio\":{\"bytes\":$BYTES,\"sha256\":\"$SHA\"}}]}"
UP=$(curl -s -H "$H" -X POST $B/session/takes/p3/upload)
URL=$(echo "$UP" | python3 -c 'import json,sys;print(json.load(sys.stdin)["url"])')
CK=$(echo "$UP" | python3 -c 'import json,sys;print(json.load(sys.stdin)["headers"]["x-amz-checksum-sha256"])')
python3 -c "import sys;b=bytearray(open('$SP/p3.wav','rb').read());b[1000]^=255;open('$SP/p3bad.wav','wb').write(b)"
echo "upload, corrupted body:   HTTP $(curl -s -o /dev/null -w '%{http_code}' -X PUT -H "x-amz-checksum-sha256: $CK" -H 'Content-Type: audio/wav' --data-binary @$SP/p3bad.wav "$URL")"
echo "upload, no checksum:      HTTP $(curl -s -o /dev/null -w '%{http_code}' -X PUT --data-binary @$SP/p3.wav "$URL")"
echo "uploaded before upload:   $(curl -s -H "$H" -X POST $B/session/takes/p3/uploaded -d "$DONE")"
echo "upload, retried, correct: HTTP $(curl -s -o /dev/null -w '%{http_code}' -X PUT -H "x-amz-checksum-sha256: $CK" -H 'Content-Type: audio/wav' --data-binary @$SP/p3.wav "$URL")"
echo "uploaded:                 $(curl -s -H "$H" -X POST $B/session/takes/p3/uploaded -d "$DONE" | python3 -c 'import json,sys;print(json.load(sys.stdin)["takes"])')"
echo "upload link again:        $(curl -s -H "$H" -X POST $B/session/takes/p3/upload)"
# Playback through the page's own link (web:audioUrl), with seeking.
LINK=$(curl -s -H "$H" -X POST $B/session/web-link | python3 -c 'import json,sys;print(json.load(sys.stdin)["url"].split("#link=")[1])')
TOK=$(docker compose run --rm init run auth:signIn "{\"link\":\"$LINK\"}" 2>/dev/null | tail -1 | tr -d '"')
TID=$(docker compose run --rm init run web:takes "{\"token\":\"$TOK\",\"paginationOpts\":{\"numItems\":5,\"cursor\":null}}" 2>/dev/null | python3 -c 'import json,sys;print(json.loads(sys.stdin.read())["page"][0]["id"])')
PLAY=$(docker compose run --rm init run web:audioUrl "{\"token\":\"$TOK\",\"takeId\":\"$TID\"}" 2>/dev/null | tail -1 | tr -d '"')
echo "play, whole:              $(curl -s -o $SP/p3.get -w 'HTTP %{http_code}, %{size_download} bytes' "$PLAY"), same bytes: $(cmp -s $SP/p3.get $SP/p3.wav && echo yes || echo no)"
echo "play, seek 100000-100099: $(curl -s -o $SP/p3.part -D - -H 'Range: bytes=100000-100099' "$PLAY" | grep -iE '^(HTTP|content-range|accept-ranges)' | tr -d '\r' | paste -sd' ' -), same bytes: $(cmp -s $SP/p3.part <(tail -c +100001 $SP/p3.wav | head -c 100) && echo yes || echo no)"
ondisk() { docker run --rm --entrypoint sh -v fennec-server_store-data:/d:ro $IMG -c "find /d -type f | wc -l; grep -rlaF '$MARK' /d | wc -l" | paste -sd' ' -; }
read F N <<< "$(ondisk)"; echo "on the store's disk: $F block files, $N holding the take's bytes"
curl -sf -o /dev/null -H "$H" -X DELETE $B/session
T0=$(date +%s)
until [ "$(curl -s -o /dev/null -w '%{http_code}' -H "$H" $B/session)" = 404 ]; do sleep 0.5; done
echo "session deleted after $(( $(date +%s) - T0 )) s; the page's link now: HTTP $(curl -s -o /dev/null -w '%{http_code}' "$PLAY")"
while :; do
  read F N <<< "$(ondisk)"; echo "$(( $(date +%s) - T0 )) s: $F block files, $N with the take's bytes"
  [ "$N" = 0 ] && break
  sleep 30
done
