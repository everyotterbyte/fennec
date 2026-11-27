# Fennec server: the first three proofs

The [PRD](prd.md)'s "Prove first" 1 to 3, run for real on 2026-11-25 on the
owner's Mac (Apple silicon, macOS, Docker Desktop 29.9.3, Node 24.21), against
[fennec-server](../../fennec-server/) as built that day: Convex backend
`cf39368` (2026-11-21), Garage v2.5.0, nginx 1.30.8. Run every command from
`fennec-server/`. Proofs 4 and 5 belong to fennec-trainer
([proofs-trainer.md](proofs-trainer.md)).

## Proof 1: Docker start

**Verdict: proven.** One command starts it from nothing; a restart, even a
full `down` and `up` while a run trains, loses nothing and deploys nothing
again; an in-place upgrade kept an uncollected fix.

### Clean start

Every Fennec image, volume and the build cache removed, then one command:

```sh
docker compose down -v --rmi local
docker rmi ghcr.io/convex/convex-backend:cf39368b85da10d95522e27960d57833c048ea56 dxflrs/garage:v2.5.0 nginx:1.30.8-alpine-slim
docker builder prune -af
time docker compose up -d --wait        # exit 0, 31 s
docker compose run --rm init key       # the user and its key, printed once
```

31 seconds, exit 0, on a fast line: it pulled the three images (about 230 MB
compressed), built the init image (`npm ci` of the functions' two
dependencies) and the web image (`npm ci`, `vite build`), started Garage and
Convex, made the secrets, set up Garage's key and bucket and deployed the
functions. Only the four named volumes exist afterwards (`backend`,
`store-meta`, `store-data`, `secrets`). On disk: the backend image 811 MB,
the init image 85 MB more on the same layers, web 30.5 MB, Garage 92 MB.

`docker compose up -d --wait` again: `init: functions and settings
unchanged; nothing to deploy`. A changed function or setting deploys in about
5 s.

### A restart during a run

The end-to-end script with a full restart while the fake trainer trains
(the fake runs on the Mac, outside Docker, as Modal does):

```sh
umask 077; printf 'FENNEC_TRAINER_URL=http://host.docker.internal:8787\nFENNEC_TRAINER_SECRET=%s\n' "$(openssl rand -hex 32)" > .env
docker compose up -d --wait
E2E_RESTART=1 FENNEC_KEY=$(docker compose run --rm init key | tail -1) npm run e2e
```

```
  16.1 s  run run_e24b108a5d97024403666dcf asked for
  46.4 s  the run trains: docker compose down, then up
  57.1 s  up again after 7.0 s
 102.1 s  ok  the run succeeded at step 20 of 20
 102.1 s  ok  one run started for 2 start requests (a lost reply was retried)
 ...
 102.8 s  PASSED in 102.8 s
```

The whole setup was down (containers removed, volumes kept) for 10.7 s while
the run trained; afterwards the server picked up polling the same run
(Convex keeps scheduled functions; `training:kick` restarts any chain a
restart cut), recorded the model and its cost, and the session finished and
was deleted. In the same run the fake trainer dropped its reply to the first
`PUT /v1/runs/{id}`: the server asked again 30 s later with the same run ID
and the trainer started one run, not two (R19). The unit tests cover the
same with an unreachable trainer and a lost poll chain.

### Upgrade with uncollected fixes

A session with a fix made on the web and not yet pulled, then the backend
image changed in place from `cf39368` (2026-11-21) to `f1fe37b`
(2026-11-25) through an override file:

```sh
printf 'services:\n  backend:\n    image: ghcr.io/convex/convex-backend:f1fe37bbbe68f75988814413720045efa6ce9e79\n' > /tmp/upgrade.yaml
docker compose -f compose.yaml -f /tmp/upgrade.yaml up -d --wait     # 10 s
docker compose -f compose.yaml -f /tmp/upgrade.yaml logs backend | grep -i migrat
#   Executing Migration 135/135. Wait for log line 'Migrated 135'
curl -s -H "Authorization: Bearer $KEY" http://127.0.0.1:3211/api/v1/session/changes
#   {"changes":[{"base_text_version":"v1","kind":"text","take_id":"up-1","text":"fixed on the web, not yet collected",…}],…}
```

The fix was still there and confirmed afterwards. **The upgrade path**: pin
the new tag in `compose.yaml` and `docker compose up -d --wait`; Convex
migrates SQLite in place on start. Convex recommends an `npx convex export`
first; that export holds the dictations' text, so it is deleted once the
upgrade works. There is no downgrade: the migrated database is not for the
older backend. Garage upgrades the same way (its own notes per release).

## Proof 2: deleted text leaves Convex's database

**Verdict: proven for the records, with a stated remainder.** With
`DOCUMENT_RETENTION_DELAY=120` and `INDEX_RETENTION_DELAY=60` (Convex's
default is 14 days), every row holding a deleted session's text was gone
from the SQLite database 4 to 4.5 minutes after Delete now. The bytes stay in
the file's free pages until SQLite reuses them; a `VACUUM` removes them.

```sh
FENNEC_KEY=… ./scripts/proof-retention.sh
```

It opens a session of 5 takes whose text and transcriptions carry unique
markers (two Latin, one Cyrillic), changes one take's text on the web (so an
older version and a pending change exist too), deletes the session, then
every 20 s copies `/convex/data/db.sqlite3` out of the backend and counts
the markers: rows in `documents` (`json_value`), index keys in `indexes`, and
raw byte matches in the file.

```
markers: FENNECPROOFA7f2a9335 FENNECPROOFB68545aa4 ДОКАЗАТЕЛСТВО30a91964 (5 takes, 1 web edit)
before s  rows   7  index keys 0  raw byte matches   19  file 602112 bytes
session deleted (API 404) after 0 s
     0 s  rows   7  index keys 0  raw byte matches   19  file 622592 bytes
   ...
   243 s  rows   7  index keys 0  raw byte matches   19  file 679936 bytes
   263 s  rows   0  index keys 0  raw byte matches   10  file 679936 bytes
   ...
  1192 s  rows   0  index keys 0  raw byte matches   10  file 679936 bytes
```

- **Rows**: 7 versions held the markers (the takes, the edited take's older
  version and the change); all went between 243 and 263 s. That is the
  120 s retention plus Convex's retention worker, which advances its cutoff
  every 30 s and deletes in batches every 60 s: about 4.5 minutes in all.
  The docs promise "within 10 minutes" to leave room.
- **Index keys**: none at any time. Take text is never part of an index key
  (the dataset is indexed by a flag, not its text).
- **Raw bytes**: 10 matches stayed in pages SQLite had freed, unchanged to the end of the
  20 minutes, although two more sessions were written and deleted meanwhile.
  SQLite reuses free pages for new writes, so they are overwritten as the
  server is used, but nothing guarantees when. A `VACUUM` of a copy of the
  same file removed every match (8 Latin before, 0 after); it rewrites the
  file and needs the backend stopped.
  Not built: a `docker compose run --rm init vacuum` that stops the backend,
  vacuums and starts it, run after each deletion or nightly. The owner
  decides.
- Other copies: the database file's blocks on the Docker VM's disk are not
  wiped by either; Convex keeps no other copy of documents (no WAL: the
  journal mode is `delete`). The functions never put text in logs, scheduled
  functions' arguments or index keys.

## Proof 3: the file store

**Verdict: proven.** Garage deletes for real (the take's bytes left its disk
about 10 minutes after deletion), plays with seeking, and takes checksummed,
retryable uploads. Resumable within a take is not offered: a take is one
`PUT` of a few hundred kilobytes, retried whole, and a session resumes take
by take.

```sh
FENNEC_KEY=… ./scripts/proof-store.sh
```

It uploads a 6-second take of noise carrying a marker through the API's
signed link, plays it through the page's own link, deletes the session and
watches Garage's data volume until no file holds the marker.

```
upload, corrupted body:   HTTP 400
upload, no checksum:      HTTP 400
uploaded before upload:   {"error":{"code":"not_uploaded","message":"the file store has no audio for this take; upload it again"}}
upload, retried, correct: HTTP 200
uploaded:                 {'approved': 1, 'arrived': 1, 'left_out': 0, 'sent': 1, 'to_review': 0}
upload link again:        {"error":{"code":"arrived","message":"this take's audio has arrived already"}}
play, whole:              HTTP 200, 192274 bytes, same bytes: yes
play, seek 100000-100099: HTTP/1.1 206 Partial Content accept-ranges: bytes content-range: bytes 100000-100099/192274, same bytes: yes
on the store's disk: 7 block files, 2 holding the take's bytes
session deleted after 0 s; the page's link now: HTTP 404
0 s: 7 block files, 2 with the take's bytes
...
605 s: 6 block files, 2 with the take's bytes
635 s: 4 block files, 0 with the take's bytes
```

- **Checksums**: the signed link signs `x-amz-checksum-sha256`; Garage
  refuses a body that does not match (`400 InvalidDigest`) and a request
  without the header. The server reads the stored file back and checks its
  length and SHA-256 again before marking the take arrived.
- **Retry**: the same link works again within its 5 minutes; a new one can
  be asked for until the take arrived. An expired link is refused (`400`),
  as is a link changed to another key (`403`).
- **Seeking**: ranges answer `206` with the exact bytes. In a browser the
  scaffold page signed in through the one-time link, played a take to its end
  (2.70 s) and seeked back to 2.0 s with no error.
- **Deletion**: the object answers 404 at once. Its data blocks stay on disk
  for Garage's fixed 10-minute block GC delay (here 605 to 635 s); the
  rejected corrupted upload had left a block too, and it went with them.
  Garage's metadata keeps the deleted object's name (the user, session and
  take IDs, no audio or text) as a tombstone, which its docs say goes after
  24 hours. Blocks are stored uncompressed (`compression_level = "none"`),
  so this search is meaningful.

## Also run

- `npm run check`: typecheck, ESLint (strict, type-checked) and 29 unit
  tests: ownership, validation, idempotency, spend, expiry, change rules,
  deletion retries.
- `npm run e2e` (no restart): 30 takes (5 with Bulgarian text) uploaded,
  reviewed and collected, a run with a lost reply, the model downloaded with
  a range, Finish, and deletion verified in Convex, the store and the
  trainer, with no text, key or link in any container's log. PASSED in 47 s,
  30 s of it the deliberate retry.

## Against the real trainer, and deploying it from the server

Run on 2026-11-25 against fennec-server with the review fixes, flags, the
page's functions and the Modal deployer, from `fennec-server/`.

### End to end with the real trainer

`E2E_TRAINER=real npm run e2e` ([README](../../fennec-server/README.md#end-to-end-check))
against the dev instance `fennec-server-dev` (a Modal Server,
`…-api.us-east.modal.direct`), with 53 takes made with `say`: 48 English
sentences with invented names (each said twice), 5 with Bulgarian text.
Passed in 390 s:

| Step | Result |
|---|---|
| Upload link used after Delete now | wrote 200 after the folder was emptied; removed by the last look once the link expired (`deletion:orphans` then found 0) |
| Flags | 5 Other language, left out; 8 Second look (two of three models misheard both names), with the two names marked as disputed, "heard by 2 models"; words wrong 0, 5, 5; Left to look at 14 (6 To check, 8 Second look) |
| Review | answers, one undo step, two text fixes; 13 changes pulled in pieces and confirmed; the Bulgarian take's leaving out reached the app only once looked at |
| Go | blocked while takes were arriving (`not_arrived`); 47 takes pushed in parallel in about 40 s; frozen 47, 2 held out |
| Run | queued at +40 s, running at +50 s, packaging at step 33 of 88, succeeded after 140 s, 92 GPU seconds; held-out WER 0.6 → 0 |
| Download | the 1,624,555,275-byte `ggml-model.bin` in two ranges (the second resumed at byte 812,277,637) in 203 s; SHA-256 matched the link list and the manifest; a wrong signature 403 |
| Finish, delete | read-only after Finish; the app's model confirmation started deletion; audio and the trainer's copy gone 3.6 s later; the run 404, the download link 404, Modal no longer finds `fennec-server-dev-<session>`; no take text, key, link or secret in any container's log |

A first try had failed only at the script's own check (a player link it
tested had expired by then); that run also trained (97 GPU seconds).

### Deploying the trainer from a Modal token

`FENNEC_KEY=… node scripts/proof-modal.ts`, with no trainer in `.env` and the
Mac's Modal login read from `~/.modal.toml` (never printed). Passed:

| Step | Result |
|---|---|
| Settings without a session | the app's web link opens the page with no session |
| Token pasted | deployed as `fennec-09bed06b75`, trainer `0.1.0+bc8e819ba071`, in 12 s (images cached in the workspace); Settings shows only the token ID's last 4 characters; health `connected`; Modal lists the app as deployed |
| Train through it | 48 takes pushed and frozen (2 held out); the run reached `queued` and was cancelled through the trainer at 0 GPU seconds; the session's deletion removed its volume |
| Remove | health `missing`, no token stored; Modal shows the app `stopped`, and no Dict or volume named after it |

The first try was refused by the trainer with `too_few_takes` (its
synthetic sentences were near-duplicates, so no training take was left): the
server failed the run at no cost and opened the dataset again, as designed.

### Cost

Two real training runs on Whisper large-v3-turbo (97 and 92 GPU seconds) and
one run cancelled while queued, plus the deploy: about $0.21 of A100 time at
the server's $4/hour, and $0.007 billed for the proof's app
(`modal billing report --for today`). The dev app's day total includes other
agents' runs.
