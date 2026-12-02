# Fennec server: spec

What the server does. The [PRD](../../planning/server/prd.md) says what and
why, with its requirements R1..R32; this spec cites them. It owns the app's
API ([The API](#the-api), contract 1) and is the client of fennec-trainer's
training interface (contract 2, owned by fennec-trainer).

## Parts

One Docker Compose setup (`compose.yaml`), every port on 127.0.0.1 only (R4):

| Service | Image | Holds | Port |
|---|---|---|---|
| `backend` | Convex self-hosted, pinned (`cf39368`), SQLite | every record | 3210 (Convex), 3211 (the API) |
| `store` | Garage v2.5.0, one node | the audio | 3900 (signed links) |
| `web` | nginx, the built page | nothing | 8770 |
| `deployer` | Python 3.12 with fennec-trainer built in ([Settings](#settings)) | nothing | none (the backend reaches it inside Docker) |
| `secrets`, `init` | one-shot, on the backend's image | nothing | none |

`secrets` makes Garage's RPC secret and admin token, the server's S3 key and
the deployer's secret once, in the `secrets` volume. `init` imports that key into Garage, creates
the `audio` bucket, sets the functions' settings (Convex environment
variables) and deploys the functions; it skips the deploy when a fingerprint
of the functions and settings matches the one the backend holds, so a
restart redeploys nothing. Then it asks `settings:ensureDeployed`, which
deploys the trainer to Modal again when the one deployed is not the one this
server ships. A release's `compose.yaml` pulls that release's images from
GitHub's container registry; in this folder, `docker compose up -d --wait
--build` builds them from the code as the `dev` version, and without
`--build` Compose keeps the ones it has. Volumes: `backend`, `store-meta`, `store-data`,
`secrets`.

Convex's usage beacon is off (`DISABLE_BEACON`), and its errors to clients
are redacted. The Convex CLI in `init` runs with `CI=1`, which keeps it from
reporting to Convex's Sentry. Garage logs at `warn`, so no request (and no
signed link) is logged. nginx logs nothing.

**Updates.** A release knows its version (`SERVER_VERSION`, set by `init`
from the image the release workflow built). When `init` starts the server
and every 6 hours after, `updates:check` asks GitHub's API for this
repository's latest release, with a 10 s limit. That is always the newest
server release, since the Mac app's are never marked latest; it counts only
as a `server-vX.Y.Z` with its `compose.yaml`, and anything else clears the
answer. The request carries nothing about the server, and a failed one keeps
the last answer. While this server is 0.1 or more behind (a newer major, or
the same major and a newer minor), every signed-in page shows only **Update
Fennec server**, without Settings: both versions and the command that
downloads that release's `compose.yaml` and starts it, with Copy, which says
whether it copied. This is decided when the page opens, so a check that ends
while someone is editing never takes the page away. A patch behind changes
nothing. A build from the repository (`dev`) never asks. The browser never
contacts GitHub.

**Why Garage.** It must delete for real, serve range requests, take
checksummed uploads and sign short-lived links. Garage (AGPL-3.0, maintained
by Deuxfleurs, releases monthly; v2.5.0 of 2026-10-24) does all four: it
checks `x-amz-checksum-sha256` against the body and refuses a mismatch, and a
data block nothing refers to is removed from its disk after a fixed delay.
MinIO's community edition is in maintenance mode, with no images or binaries
published since October 2025. SeaweedFS (Apache-2.0) marks deleted data and
only reclaims it when a volume is compacted, so bytes stay on disk for an
unknown time. Running Garage unmodified as its own container puts no AGPL
duty on this code.

## Users and access

- One user in this version (R2), made by `init key`, with one API key. Keys
  are 256 random bits (`fk_…`), stored as SHA-256 and looked up by that hash,
  with the last 4 characters kept for Settings. `key` again, or **Replace…**
  in Settings (`settings:replaceKey`, which shows the new key once), replaces
  the key and also ends every browser sign-in and voids every unused web
  link. Replace checks the page's sign-in in the transaction that replaces
  the key, so of two replacements at once only the first writes a key (the
  second's sign-in is gone by then: `401 signed_out`); a web link is written
  only in a transaction that finds the key it was asked for with still
  valid, so a request that overlapped a replacement makes none.
- Every record carries its user. Every function that reaches a session checks
  the session is the caller's; another user's IDs answer as unknown ones do.
- The page signs in with the app's one-time link (R3): `POST
  /session/web-link` makes a 256-bit secret valid for 60 seconds, once, put
  in the URL's fragment (`http://127.0.0.1:8770/#link=…`) so no server logs
  it. The page trades it (`auth:signIn`) for a sign-in token that lasts 12
  hours, kept in the tab's `sessionStorage` and sent with every call.
- Secrets are made in actions; Convex's queries and mutations get seeded
  randomness and never make one.

## The API

Contract 1, format 1. Base path `/api/v1` on the server's URL
(`http://127.0.0.1:3211`). `Authorization: Bearer <key>` on every request but
`/health`: `401` without a valid key, `404` for another user's IDs. All JSON
is UTF-8, field names `snake_case`, times ISO 8601 UTC. Requests and
responses carry `"format": 1` where they are objects; a request with another
`format` is refused (`400`, code `format`), never guessed at. IDs are opaque
strings. Errors are `{"error": {"code": "…", "message": "…"}}`; messages
never repeat a take's text.

| Call | Does |
|---|---|
| `GET /health` | `{format, server_version, modal: "connected" \| "missing"}`; no key needed. `connected` once a trainer is deployed from a Modal token in Settings (or set in `.env` for development) |
| `GET /session` | the user's session ([Session](#session)), or `404`. A session whose manifest is still being stored is not there yet: `404` (or the older session still being deleted), until its last take is stored |
| `POST /session` | opens a session with the [manifest](#session-manifest); `201` and the session once every take is stored; `409` `session_exists` if the user has an open or finished one (one still being deleted does not count), except that a manifest with the open session's `client_id` (a retry after a lost reply) answers that session with `200`, or, while the first attempt is still storing its takes, `409` `importing`: ask again |
| `POST /session/takes/{take_id}/upload` | `{url, method: "PUT", headers, expires_at}`: send the take's audio straight to the file store with exactly these headers; valid 5 minutes; `409` `arrived` once it has. The session's deletion outlasts every link issued for it ([Deletion](#deletion)) |
| `DELETE /session/takes/{take_id}` | withdraws a take (the dictation was deleted in the app): its record, what the models heard, its changes and its audio are deleted and the counts follow, so Go no longer waits for it; answers the session. The audio is deleted again once every upload link of the session has expired ([Deletion](#deletion)). `409` `dataset_frozen` once the first run began fixing the takes for training; `404` once withdrawn |
| `POST /session/takes/{take_id}/uploaded` | body `{sha256, bytes}`, equal to the manifest's (`409` `mismatch`); the server reads the stored file and checks both: `409` `not_uploaded`, or `422` `checksum_mismatch` (the stored file is deleted; upload again); answers the session; again after arrival answers the same |
| `POST /session/web-link` | `{url, expires_at}`: opens the page signed in, valid once, 60 s; also with no session, so Settings (the Modal token) can be reached first |
| `GET /session/changes?after=<cursor>` | `{changes: […], cursor}`: unconfirmed changes after the cursor (from the start when `after` is absent), oldest first, at most 200; ask again with the returned cursor until `changes` is empty |
| `POST /session/changes/confirm` | body `{confirmed: [{id, outcome: "applied"} \| {id, outcome: "declined", text, text_version}]}` (1 to 1000, applied in order): `applied`, the app saved the change; `declined`, the app kept its own text, which had changed since it was sent ([Changes](#changes)). Repeating is a no-op; one unknown ID confirms none (`404`) |
| `GET /session/models` | `{models: […]}` ([Model](#model)): finished models with scores |
| `POST /session/models/{model_id}/download` | `{files: [{path, bytes, sha256, url}], expires_at}`: the trainer's signed links, straight to Modal, with range requests |
| `POST /session/models/{model_id}/confirm` | the app needs nothing more of this model: it imported it, or the user chose not to |
| `POST /session/finish` | no more runs (any going or waiting are cancelled); answers the session, `finished`, and deletion follows once every change and model is confirmed and no run is going |
| `DELETE /session` | delete now (R25): `{format, state: "deleting"}` |

A manifest is stored in transactions of at most 500 takes; one the backend
refuses for its write rate (self-hosted Convex writes 4 MiB a second) wrote
nothing and is sent again after a second, so a 20,000-take session arrives
whole (about 20 s). The app uploads four takes at once: an upload link writes
the session only when the session's record of its links' end (kept a minute
ahead) doesn't cover it, and the two upload calls are tried again a few times
when Convex refuses them for a parallel change to the session (optimistic
concurrency), so parallel uploads are not refused with `500`. `take_id` is the app's ID: 1 to 40 letters, digits, `_` or `-`, starting
with a letter or digit (the trainer's rule for IDs). Sending, review and collecting work in an `open`
session; collecting (changes, models, downloads, confirmations) also in a
`finished` one; nothing in a `deleting` one (`409` `deleting`). Calls that
change something count as activity for [expiry](#deletion); reading does not.

### Session manifest

```json
{
  "format": 1,
  "language": "en",
  "client_id": "…",
  "takes": [{
    "id": "…",
    "created_at": "2026-11-20T10:00:00Z",
    "duration_seconds": 7.4,
    "text": "…",
    "text_version": "…",
    "state": "approved",
    "to_check": null,
    "reviewed": false,
    "transcriptions": [{"model": "…", "text": "…"}],
    "audio": {"bytes": 236844, "sha256": "…"}
  }]
}
```

- `id` is the dictation's ID in the app. `text_version` identifies the final
  the app sent (its newest final for that dictation): any non-empty string,
  up to 128 characters.
- `client_id` (optional) is a random string the app makes for each attempt
  to send (1 to 128 printable ASCII characters). `GET /session` returns it,
  so the app recognises its own session after a lost reply, and `POST
  /session` with the open session's `client_id` answers that session instead
  of `409`. A session is stored in several transactions; until the last one
  it is `importing` and no call sees it: `GET /session` answers `404` (or an
  older session still being deleted) and a retry with its `client_id` answers
  `409` `importing`. If the first attempt then fails, its session is deleted
  and the next retry opens a new one; one still importing after 15 minutes
  (its request was lost) is deleted by the sweep.
- `state` is `approved` (For training) or `to_review` (To check in the app),
  and `to_check` is `null` exactly when `state` is `approved`, otherwise
  `"rewrote"` or `"recovered"`. Dictations no model answered are not sent.
- `reviewed` is true when the user approved this `text_version` in an
  earlier session (R14).
- The audio is the processed WAV (16 kHz mono 16-bit), the one training
  uses; `bytes` 44 to 32 MiB, `sha256` lowercase hex.
- Limits: 1 to 20,000 takes with unique IDs; `text` and each transcription's
  `text` up to 20,000 characters (`text` may be empty); up to 16
  transcriptions; `duration_seconds` over 0 and up to 3,600; `language` an
  ISO 639 code, optionally with a region (`en`, `bg`, `pt-BR`); the whole
  body up to 20 MiB. Unknown fields are refused.

### Session

```json
{
  "format": 1, "id": "…", "state": "open", "language": "en", "client_id": "…",
  "created_at": "…", "expires_at": "…",
  "takes": {"sent": 615, "arrived": 615, "to_review": 12, "approved": 590, "left_out": 13,
            "left_to_look_at": 9},
  "changes_unconfirmed": 4,
  "runs": [{"id": "…", "base": "whisper-large-v3-turbo", "name": "…", "state": "running",
            "step": 120, "steps": 400, "loss": 0.42, "error": null}],
  "models_unconfirmed": 0
}
```

`state` is `open`, `finished` (waiting for the app to collect) or `deleting`.
`client_id` is the manifest's, or null. `takes.left_to_look_at` is the one
count of [Left to look at](#flags), the number the page shows.
`GET /session` answers the open or finished session, else the newest one
still being deleted. `expires_at` is three days after the last activity. A
run's `state` is the trainer's, `waiting` while an earlier run of the same Go
trains, or `starting` while the server prepares it; `error` is
`{code, message}` when it failed.

### Changes

```json
{"id": "…", "take_id": "…", "base_text_version": "…", "kind": "text", "text": "…", "at": "…"}
{"id": "…", "take_id": "…", "base_text_version": "…", "kind": "reviewed", "text_change_id": "…", "at": "…"}
```

`kind` is `text` (with `text`), `use` (with `use`: `training` or
`left_out`) or `reviewed`. They say what the web changed that the app does
not have yet (R15..R17):

- The server keeps, per take, what the app is known to have: the text and
  version it sent, its use (`training` for a take sent approved, none for one
  to check) and `reviewed`. After every web edit it makes the pending changes
  say exactly the difference: at most one pending change of each kind per
  take, and none when the web returns to what the app has.
- **text**: the web's text differs from the app's; never empty (the page
  refuses to save a text with no visible characters). **use**: the take is
  approved (`training`) or left out (`left_out`) on the web and the app's use
  differs; a take moved back to review has no use change. **reviewed**: the
  user approved the take on the web (approving is the review, R14).
  `text_change_id` is the ID of the text change whose text the user
  approved, or `null` when the approved text is `base_text_version` itself;
  the app marks as reviewed the final that results. Saving another text
  without approving it ends the approval. The server keeps which version the
  app last confirmed as reviewed: approving another version (a newer text)
  is a new `reviewed` change, and approving that same version again is none.
- `base_text_version` is the version the app's text came from: the
  `text_version` sent, or, once the app confirmed a `text` change, that
  change's `id`. So the app records a change's `id` as the version of the
  final it makes from it. The app applies every `text` change, also when its
  own newest final is no longer `base_text_version`: the web's fix wins, and
  the app keeps its own text as an earlier version (R17).
- Only pending changes are returned. A newer change replaces a pending one of
  the same kind; if the app confirms the replaced one anyway (it saved it
  before it saw the newer one), the server takes that as the app's state and
  records the newer change against it.
- **Declined** (R17): the app kept its own text because it had changed since
  it was sent. Current builds decline only a choice an earlier build saved
  and never sent; `declined` stays in the API for them. The server takes the app's `text` and `text_version` as what
  the app has, replaces the take's text with it, drops the change and counts
  the take as not looked at (and not approved as reviewed) again, so it is
  back in Left to look at if it was flagged. If a newer web edit had already
  replaced the declined change, that edit stays and is recorded against the
  app's version.

### Model

```json
{
  "id": "…", "run_id": "…", "name": "…", "base": "whisper-large-v3-turbo",
  "heldout_wer": {"base": 0.112, "adapter": 0.061},
  "created_at": "…", "confirmed": false,
  "heldout_takes": ["…"],
  "package": {"manifest": {…}, "files": [{"path": "ggml-model.bin", "bytes": 3095033483, "sha256": "…"}]}
}
```

`heldout_takes` are the take IDs of the session's held-out takes, which no
model of the session trained on (every model of a session is scored on the
same ones; at most 4,000): `null` while the server doesn't know them yet,
`[]` when there are none. The app runs the model on these dictations to
compare it with the cloud models, and confirms a model only once they are
known.

`package.manifest` is the `.fennecmodel` `manifest.json` as the
[app's spec](../../fennec-mac/docs/spec.md#fine-tuned-models-in) defines it,
passed on unchanged. The app writes the manifest and the downloaded files
into a `.fennecmodel` folder and imports it as it does today.

## Review

A take is `to_review`, `approved` or `left_out` (R10). The page answers takes
and edits their text (up to 20,000 characters); approving marks a take
reviewed. Edits are refused while the first run marks its dataset (seconds),
and in a finished or deleting session (read-only after Finish; **Reopen**
undoes Finish).

### Flags

Worked out once, when the manifest arrives, from what the app sent; no
speech model runs on the server (R12). The rules live in one module,
`convex/flags.ts`, with its tests (`tests/flags.test.ts`), so they can be
tuned on real data.

- **Second look.** The text is aligned word by word with each model's
  transcript (case-folded, punctuation ignored). A word of the text is
  *disputed* when at most half of the models heard it as written; a place
  between words is disputed when more than half of the models heard words
  there that the text lacks. Extra words next to a misheard word belong to it
  ("Brent a loo" for "Brintaloo"). The score is the number of disputed words
  and places. It covers a text that differs from what every model heard and
  one kept as one model had it while the others heard otherwise. A take is
  flagged from a score of 2, or for one disputed word when every model (two
  or more) heard the same other thing there; there is no quota.
- **Other language.** The text, or at least half of the transcripts with 3
  letters or more, are mostly in a script the session's language does not use
  (Cyrillic in an English session; the language's primary subtag picks the
  script, Latin by default). Such a take starts as left out and gets no second
  look (its marks would cover every word). The app hears of that leaving out
  only once the user has looked at the take.
- A take reviewed in an earlier session (the manifest's `reviewed`) gets no
  flag (R14).

Flags never block anything (R13) and never change once set, so a row never
moves under the user: the default order is To check first, then Second look
by score, then the rest newest first.

**Left to look at** is one pile and one count: every take that arrived To
check or with Second look and has not been answered in this session. Any
answer or save marks a take looked at; back to to review un-marks it.

### What the page calls

Every function takes the page's sign-in token and reaches only that user's
session; another user's IDs answer as unknown ones do. Queries are reactive.

| Function | Does |
|---|---|
| `web:session` | header and tabs: state, deadline (`expiresAt`), arrival, counts for the filters (`all`, `left`, `toReview`, `approved`, `leftOut`, `secondLook`, `otherLanguage`), Looked at N of M, the saved view, deletion progress |
| `web:takes` | the table, a page at a time (`paginationOpts`, at most 200 rows a page), sorted on an index by `flags` (default), `state`, `length` or `date`, `asc` or `desc`; filters: `filter` (`left`, the default, `all` or a state), `secondLook`, `otherLanguage`, `from`/`to` (dates, ms), `minSeconds`/`maxSeconds`. With `sessionId` it never reads the session's own record, so an answer re-runs only the page that holds the take; ownership is then checked on the takes. Text is never an index key, so there is no sort by text |
| `web:search` | an action: takes whose text contains what was typed (case-folded), within the same filters, best first, at most 200 (`{ids, more}`); it reads the session 1,000 takes at a time, which one query could not do for 20,000 |
| `web:rows` | the rows of up to 200 takes by ID, in that order (the search's), reactive |
| `web:take` | one take: its row, each model's text with `wordsWrong` (a count of words), and `disputed`: `{start, end, word, heard: [{text, models}]}`, offsets into the text for the marks (`start` = `end` for a place between words) |
| `web:audioUrl` | a 5-minute link to the take's audio, with seeking |
| `web:answer` | `approve` (also "It's right"), `leave_out` or `to_review`, for 1 to 500 takes: one undo step |
| `web:saveText` | Save, or Save and approve (`approve: true`): one undo step. `from` is the take's text the page showed when typing began; when the text changed since (Fennec kept its own, another tab saved, Undo), the save is refused with `409` `text_changed` and changes nothing: the page keeps the draft, shows the newer text above it, and saving again replaces that text |
| `web:undo` | undoes the newest step, a multi-row answer as one; answers the takes it restored, or null. The newest 100 steps are kept |
| `web:setView` | keeps the page's place (take, sort, filters, search) with the session |
| `web:collect` | the Session page: changes not in Fennec yet (by text, left out, approved), how many takes Fennec has, each model and whether it is in Fennec, the runs Finish would stop |
| `web:finish`, `web:reopen`, `web:deleteNow` | Finish (naming the models not wanted, so deletion does not wait for them), Reopen, Delete now |
| `training:overview` | the Train page: approved takes and minutes; when the takes were fixed and how many held-out takes score every model; how many takes have not arrived or not been looked at; per base the estimate and the cap (`aboutSeconds`, `aboutCents`, `maxSeconds`, `atMostCents`); this month's spend and limit; why Go is blocked (`{code, message}` or null); each run with its state, phase and when it began, takes sent of all, epoch, step, loss, error, cost and model (scores, in Fennec, best) |
| `training:go`, `training:cancelRun` | Go with one or more bases (Try again is Go with one), Cancel |
| `settings:get` | Settings: Modal's state, the token ID's last 4 characters, the deployed trainer's version and any error, the key's last 4 characters, the monthly limit and this month's spend, reading preferences |
| `settings:connectModal`, `settings:removeModal`, `settings:setMonthlyLimit`, `settings:setPrefs`, `settings:replaceKey` | Connect or Replace the Modal token, Remove it, the limit, text size, slow playback and the budget card, Replace the key |
| `auth:signIn` | trades the app's one-time link for a sign-in token |

Errors are `ConvexError`s with `{status, code, message}`; the page can show
the message. `signed_out` and `link_invalid` mean: open the session from
Fennec again.

## Training

The client of contract 2. **Go** (`training:go`) checks, in one transaction:
the trainer is configured; each base is one of `whisper-large-v3-turbo`,
`whisper-large-v3`, `voxtral-mini-3b`; the session is open and its language
English (the trainer trains English only for now: `unsupported_language`;
other sessions can still be reviewed); every take has arrived
(`not_arrived`); there are approved takes; the user has no run going or
waiting (R30); and the month's spend plus the highest cost of every chosen
run stays within the monthly limit (R29). It then reserves those costs and
stores one run per base, each with a new ID (`run_…`) and a name unique per
base in the session (`v1`, `v2`, …, so trying again after a failure is never
`name_taken`). Runs go one at a time: the first starts, the others wait and
start when the one before ends.

Starting a run:

1. **Freeze** (first run of a session, R18): every approved take that arrived
   and has text is marked into the dataset with its text as it is now; every
   other take is marked out. Edits wait for these few seconds.
2. **Push** each dataset take's audio from the file store to the trainer,
   once (`PUT /v1/sessions/{session}/takes/{take}` with `X-Sha256`), up to 20
   at once and 24 MiB of audio in memory, after checking it against its
   checksum again. `409 dataset_frozen` means the trainer froze this dataset
   already (a reply was lost) and counts as stored: the dataset request that
   follows checks every take's checksum. Any other refusal (`session_deleted`,
   …) fails the run. A push longer than five minutes goes on in a fresh
   action.
3. **Dataset**: the session's dataset becomes `sent` *before* `PUT
   /v1/sessions/{session}/dataset` (the same body every time, takes sorted by
   ID); on `200` it is `frozen`, with its split's counts and its held-out
   take IDs (the app's IDs, which no model of the session trained on). The
   answer is checked whole first: a format-1 object for this session with
   `train`, `dev` and `heldout` arrays of IDs; one that isn't (a `2xx` that
   isn't even JSON included) still counts as frozen, with no counts (the Train page shows the approved takes) and the
   IDs unknown, and the run goes on. The IDs are kept only when every one is
   a take of the dataset and in neither training nor dev; at most 4,000, the first by ID
   (a sample is enough to score on). A session frozen before those IDs were
   kept gets them from `kick`, which only reads them (`GET
   /v1/sessions/{session}/dataset`), so asking never freezes or writes
   anything, and checks them the same way. Until then they are unknown; only
   `404 not_found` (the trainer has no frozen dataset for the session) or a
   `409` leaves the session with none; anything else (no answer, another
   status, an answer that doesn't fit) is asked again every 10 minutes.
   Known IDs replace unknown or none, never the other way. Only a definitive
   refusal (`too_few_takes`, …) opens it again, so the user can fix takes and
   Go again; after a lost reply it stays `sent` and the next try sends the
   same body.
4. **Start**: the run becomes `submitted` *before* `PUT /v1/runs/{run_id}`
   with the base's `max_seconds`.

Every step is safe to repeat, and the run ID exists before the trainer is
asked (R19). A step the trainer cannot answer (network, 5xx, 429) is retried
every 30 seconds; a refusal (4xx) fails the run with the trainer's error
code, except that a refused `PUT /v1/runs/{run_id}` is checked with `GET
/v1/runs/{run_id}` first: a run the trainer has (an earlier request started
it) is recorded and polled, so the next base never starts beside it. The
dataset request may take up to 8 minutes (the trainer reads every take back)
and gets an action of its own. The server then polls `GET /v1/runs/{run_id}` every 5 seconds and
records state, phase, epoch, step, loss and GPU seconds (R20); on `succeeded`
it records the model.

**Phases**, for the Train page's steps: while it starts a run, the server
sets its own phase, `sending` (with the takes sent of all) and then
`checking` (the dataset request, while the trainer reads every take back);
then the run has the trainer's `phase` (`base`, `preparing`, `scoring`,
`training`, `evaluating`, `packaging`, null while queued), with `done` of
`total` within it (bytes of a first download of the base model, takes
prepared or scored). The server keeps
when each phase began (the poll that first saw it). Runs from before phases
were kept, or a trainer without them, show their state.

**Cancel** (R20): a waiting run ends at once. A starting run not yet
submitted stops at its next step and costs nothing. Once submitted, the
trainer may be running it: each poll sends `POST /v1/runs/{run_id}/cancel`
in place of the status request until the trainer reports the run ended
(`503 not_stopped_yet` is asked again), and until then the run keeps its
reservation and the one-run lock.

A restart loses nothing: Convex keeps scheduled functions, and a one-minute
job (`training:kick`) restarts a chain that was cut: a poll chain not seen
for two minutes, a start chain not seen for 11 minutes (longer than an
action lives, since a start step can wait minutes on the trainer). Each run
has one chain at a time: the run keeps the number of the chain that owns it,
a restart or a Cancel starts the next number, and a step of an older chain
asks the trainer nothing and changes nothing.

**Spend** (R28..R30): a run's highest cost is its base's `max_seconds`, the
hard limit sent to the trainer (2 hours for Whisper large-v3-turbo, 3 for
Whisper large-v3, 4 for Voxtral Mini 3B), at $4.00 per GPU hour, an upper
bound for the A100 80 GB fennec-trainer uses: $8, $12 and $16, reserved
before it starts. When it ends, the reservation is replaced by `gpu_seconds`
at the same rate. The page's estimate ("about") is 5 minutes plus the base's
measured seconds per take per epoch times the approved takes times 5 epochs,
never more than the cap. The month is the UTC month of Go; the default limit
is $20. The server holds the hard limit too: 30 minutes past `max_seconds` it
asks the trainer to cancel the run, every 5 seconds until the trainer says it
ended (or doesn't know it), then fails it (`time_limit`) and keeps the whole
reservation as its cost, as it does for a run the trainer no longer knows
(`run_lost`). Until then the run keeps its reservation and the one-run lock,
so the next base never trains beside it. A run never submitted ends at its
deadline at once and costs nothing; a submitted one is never started late:
the server asks whether the trainer has it, and if so stops it as above.

## Deletion

A session is deleted after Finish once the app confirmed every change and
model and no run is going (R22), on Delete now (R25), or after three days
without activity, collected or not (R23). Activity is any call that changes
something: an upload, a confirmation, a web link, Finish, an edit or Go on
the page. A one-minute job (`deletion:sweep`) finds expired sessions; it
takes an `asOf` time so expiry can be tried without waiting.

Deleting (R26):

1. The session becomes `deleting` in one transaction: every write to it is
   refused from then on, and its runs are cancelled (a submitted one on the
   trainer).
2. Every object under the session's prefix is deleted from the file store,
   then the prefix is listed again and must be empty.
3. If it ever sent the trainer anything: `DELETE /v1/sessions/{session}` must
   answer `{deleted: true}`; the trainer stops the session's runs and deletes
   its volume first. A run still being started and not yet submitted is
   waited for.
4. The records go in batches: changes, undo steps, transcripts, takes,
   models, runs. Spend rows stay (no text in them); a run that never reported
   its end keeps its whole reservation.
5. The session's own row waits until every upload link signed for it has
   expired, plus a minute for clock skew, since a link issued before Delete
   could still write after step 2. Then the prefix is emptied and checked
   once more, and the row goes. A new session can open meanwhile.

A step that fails is retried after 20 s, then doubling to 10 minutes,
forever; the sweep restarts a retry that was lost. Nothing is logged but the
attempt number and a reason without text. An hourly job
(`deletion:orphans`) deletes any stored audio whose session no longer
exists.

A withdrawn take's audio is deleted at once and recorded (`withdrawn`: its
key and when to delete it again). An upload through a link issued earlier can
still land after that delete, so the sweep deletes the object again once every
upload link of the session has expired, plus a minute, and again every 5
minutes until the file store confirms it; then the record goes.

**What remains, and for how long.** Access ends at once. Then:

- **Convex** keeps old versions of each document (a deleted take's text
  included) for `DOCUMENT_RETENTION_DELAY`, set to 120 s here (Convex's
  default is 14 days), and index entries for `INDEX_RETENTION_DELAY`, 60 s.
  Its table summaries (row counts and shapes) are brought up to date by
  reading the log since their last checkpoint, so they are checkpointed
  every 30 to 60 s (`TABLE_SUMMARY_MAX_AGE_WITH_WRITES`,
  `TABLE_SUMMARY_MAX_CHECKPOINT_AGE`), well inside those 120 s; with
  Convex's defaults the checkpoint outlived the retention and every update
  failed (`out_of_retention` every 10 s, also at every restart).
  Take text is never in an index key. The rows go within 10 minutes of the
  deletion (measured: 4 to 4.5 minutes,
  [proof 2](../../planning/server/proofs.md#proof-2-deleted-text-leaves-convexs-database)).
  Their bytes can stay in the SQLite file's free pages until new writes reuse
  them, with no bound; a `VACUUM` with the backend stopped removes them.
- **The file store**: the object answers 404 at once; Garage deletes its data
  blocks from disk after its fixed 10-minute delay (measured: 10 to 10.5
  minutes, [proof 3](../../planning/server/proofs.md#proof-3-the-file-store)),
  and keeps the object's name (IDs only) in its metadata for 24 hours.
- **The trainer** (Modal): fennec-trainer's
  [What deletion means on Modal](../../fennec-trainer/docs/fine-tuning.md#what-deletion-means-on-modal).

## Settings

**Modal** (R8, the PRD's architecture). The user pastes a Modal token (ID
`ak-…` and secret `as-…`) into Settings (`settings:connectModal`). The server
stores it in its database, makes once an app name unique to this server
(`fennec-` and 10 hex digits, so it never meets the CLI's `fennec-trainer` or
a dev instance) and a 256-bit shared secret, and asks the `deployer`
container to deploy. The deployer runs `python -m fennec_trainer.deploy --app
NAME` from the fennec-trainer code built into its image, the code this
server shipped with, with the token in `MODAL_TOKEN_ID` and
`MODAL_TOKEN_SECRET` and the secret in `FENNEC_TRAINER_SECRET` (never on a
command line), and answers the URL it prints. The server keeps that URL and
the secret as the trainer's address. A failed deploy is tried three times, a
minute apart, then shown with its error (the tool's last lines, every secret
replaced).

The token and the trainer's secret are never returned by a query, logged, or
put in an error, a URL or a scheduled function's arguments; Settings shows
only the token ID's last 4 characters. Replacing the token deploys the same
app again. **Remove** stops the app and deletes its Dict and every volume
named after it, then forgets the token. Both are refused while a run is going
or a session has takes on Modal: finish or delete it first, since its
deletion needs that trainer. One operation runs at a time: Connect, Replace
and Remove are refused (`409` `busy`) while a deploy or a removal runs, the
deployer refuses a second job for the same app (`409`), and each step the
server schedules carries its operation's number, so a step of an earlier
operation changes nothing. A failed removal is tried three times, a minute
apart, like a deploy; then it shows its error (`remove_failed`) and keeps the
token, so **Remove** can try again, or a new token (Replace) finishes the
removal with it. Nothing trains on the trainer while it is being removed.
The shipped version is fennec-trainer's version and a digest of its code; when it differs from the deployed one, `init`
deploys again on start.

Without a token, sending, review and collecting work, and Go is refused
(`trainer_missing`). For development and the end-to-end run, `.env` beside
`compose.yaml` (never committed) may set `FENNEC_TRAINER_URL` and
`FENNEC_TRAINER_SECRET`; they win over the deployed trainer.

`init` passes the functions their settings as Convex environment variables:
`S3_ENDPOINT`, `S3_PUBLIC_ENDPOINT`, `S3_BUCKET`, `S3_REGION`,
`S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `WEB_URL`, `DEPLOYER_URL`,
`DEPLOYER_SECRET`, and `TRAINER_URL` and `TRAINER_SECRET` when `.env` sets
them.

**Spending**: the monthly limit (`settings:setMonthlyLimit`, whole cents, $0
to $10,000) and this month's spend. **Reading**: text size S to XL and slow
playback (0.75×), kept per user.

## The page

The web interface in `web/` (React, TypeScript, Radix primitives styled
with the style guide's Web tokens), built from
[the wireframes](../../planning/server/wireframes/) with
[REVIEW.md](../../planning/server/wireframes/REVIEW.md) applied. Renders of
every screen and state, light and dark, are in
[planning/server/screens/](../../planning/server/screens/). It signs in
with the app's one-time link and keeps the sign-in in the tab; a used,
expired or missing link, or a sign-in that ended (Replace the key), shows
**Open this page from Fennec again**, and a server 0.1 or more behind the
newest release shows **Update Fennec server** instead of any page
([Updates](#parts)). The top bar has Review (with the
count left to look at), Train, Session, **Kept until** and Settings; without
a session, only Settings.

- **Review** (`/`): the toolbar (search on `/`; Left to look at, All,
  Approved, Left out with the session's counts; Second look and Other
  language; Date and length, one grid of date and length ranges; the Looked
  at bar), the table and the take.
  The table is one tab stop with the current row as its active descendant;
  it renders only the rows in view and loads pages of 200 as it scrolls.
  Rows never move under the user: a row answered here stays in place until
  the sort, filter or search changes, and the focus goes to the next take
  not looked at; at the end of the pile, Undo and Show all. Each row shows
  its state, its flag, Looked at (or Earlier for a take reviewed in an
  earlier session), Edited here and Not saved. The take shows its date,
  length, flags (with their ⓘ) and state on one quiet line, the To check
  question, the player (Space, ← →, S for 0.75×; a take whose recording
  hasn't arrived says Not here yet), its text and the buttons. The text is
  always editable (↩ goes to it) and keeps its disputed words marked as it
  is typed in; a click on one, or ⌥↓ ⌥↑ in the text, shows what the models
  heard there (each puts its words in place, ⌘Z takes it back; Play near
  it plays around it, placed by its position in the text). Each model's
  reading with its words wrong is behind What each model heard, closed
  until opened, remembered in the browser. A text typed and not saved is a
  draft kept with its take (its row shows Not saved; leaving the page asks
  first) until Save ⌘S, Save and approve ⌘↩ (while nothing is typed the
  same button is Approve, It's right or Yes, it's right) or Esc, which
  reverts it (⌘Z brings it back; Esc again returns to the table). In the
  text Space types; ⌥Space plays and ⌥1–⌥9 start from a model's reading.
  An answer given in the text leaves the focus in the text, on the next
  take; given in the table, in the table. ⇧↓ ⇧↑ choose several takes;
  their buttons name the count. States: arriving (a banner with the
  count), a take, a marked word, typed, several chosen, the end of the
  pile, finished (read-only, with Reopen). Under 1100 px the
  take opens over the table (↩) and Esc returns to the same row.
- **Train** (`/train`): approved takes and minutes, when the takes were
  fixed, how many have not arrived (Go waits for them) or not been looked
  at; the base models with their training time and cost (about, at most),
  At most for the choice, this month's spend and Go ⌘↩; over the limit, Go
  is off with Change the limit…; without Modal, Add a Modal token…. Runs:
  Waiting; while one goes, its time so far and its steps in order
  ([Phases](#training)): Sending takes (with the count sent), Checking
  takes, Waiting for a GPU, Getting the base model (its download, 1.2 GB
  of 3.1 GB), Preparing takes (Reading takes, Loading the aligner, Cutting
  long takes, Loading the base model, then the takes, each with its count),
  Scoring the base model (takes n of N), Training (epoch, step and loss; an
  epoch's scoring with its takes, "held-out takes" once it scores those),
  Packaging the model, done ones ticked, the current one with its time; then
  Done with the time (and "19 long takes left out", with its ⓘ, when
  training left some out), Failed with the reason, Cancelled, No better than the base
  model; words wrong of the base model and of yours on the
  held-out takes with Best, cost, and In Fennec, Cancel (Cancel… asks while
  it trains), or Try again (which shows the cost first).
- **Session** (`/session`): Kept until, or Waiting for Fennec to collect
  after Finish; what is not in Fennec yet and what is; Delete now… (always,
  Cancel is the default) and Finish… (no shortcut, Cancel has the focus;
  untick a model not to wait for it; it names models lost and runs
  stopped), or Reopen after Finish. Deleting shows each part (recordings;
  text, flags and changes; everything on Modal), with "trying again"; then
  Session deleted.
- **Settings** (`/settings`): the Modal token (form; deploying; connected
  with the token ID's ending, Replace… and Remove…, both off while a deploy
  or removal runs; failed to deploy; failed to remove), the "Set a
  budget in Modal too" card, the monthly limit and this month's spend, Text
  size and Playback (1× or 0.75×), the key's ending with Replace… (the new
  key is shown once, and this sign-in ends), and the 3-day deletion with
  What deleting means (`/deleting`, R27).

Every action has a key or a button reachable by Tab; focus is always
visible and returns where it was after a dialog, Save, Cancel and Undo;
answers and errors reach screen readers through a polite status and an
alert in the table's footer; nothing depends on colour alone; reduced
motion stops the spinners. The page logs nothing; no text, key or link
reaches the console.
