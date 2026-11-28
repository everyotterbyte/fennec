# PRD: Fennec server, a self-hosted backend for training

Status: approved by the owner on 2026-11-25. Nothing here is built.
[core.md](../../core.md)'s "Training a custom model" allows it: training
runs through the CLI or a self-hosted server.

## Summary

A web backend the user runs with Docker. The Mac app connects to it with a
URL and an API key and sends it dictations. In the server's web interface
the user reviews them, fixes text, and starts training; the server runs the
training on Modal, shows progress and scores, and the app downloads the
models. Fixes made on the web go back to the app. When a session is over,
the server deletes its data.

The CLI (`fennec-train`) stays as a second supported way to train.

## Why

- Training today means juggling the app, a terminal and export folders, and
  remembering where files went.
- People the owner wants to share Fennec with would give up on a CLI.
- Finding dictations that were not fully corrected, among thousands, needs a
  dense table. A web page does that better than the native app.
- It is the first version of the paid hosted service core.md plans.

## Goals

1. It works flawlessly for one person running it on their own Mac. This is
   the primary goal.
2. The same code can later be hosted for other people. Users are separate in
   the data model from the first version; nothing else hosted-only is built
   yet.
3. A wrong take gets fixed, not thrown away: takes the models got wrong carry
   the most training signal.
4. The server is not a long-term home for anyone's voice.

## Not in the first version

- Hosting for other people: sign-up, billing, TLS, an admin page.
- Cloud backup of dictations.
- Special handling of Bulgarian or other languages beyond setting those
  takes aside.
- Proxying speech-to-text or the combining LLM through the server.
- Replacing the CLI.

## The flow

1. **Connect.** In the app the user enters the server's URL and key once.
2. **Send.** The user starts a session from the app. The app uploads the
   dictations a training export holds (approved, For training) and the ones
   still To check, each with its audio, text and the models' transcripts.
   Dictations no model answered are not sent.
3. **Review.** The app opens the session's web page. A table lists every
   take with its text, flags and a player. The user fixes text, leaves takes
   out, or approves them. This step can be the whole session.
4. **Train.** The user picks one or more base models and clicks Go. The page
   shows each run's progress, then its held-out scores.
5. **Collect.** The app pulls the fixes at any time, and downloads the
   models the user picks.
6. **Finish.** The user ends the session. Once the app confirms it has saved
   what it collected, the server deletes the session's data.

## Requirements

### Connection and access

- R1. The app stores the server's URL and key; the key lives in the
  Keychain.
- R2. Every record and file belongs to one user, and a key reaches only its
  own user's data. The first version creates a single user.
- R3. The app opens the web page with a short-lived link made from its key.
  There is no password.
- R4. The server listens on localhost only by default. The app refuses a
  server address that is not HTTPS unless it is localhost.

### Sessions and upload

- R5. A session holds the uploaded takes, their review state, any training
  runs and their models. A user has at most one open session.
- R6. Upload is resumable and checksummed. A session shows how many takes
  arrived of how many were sent.
- R7. Audio is stored on the machine that runs the server. It is not sent to
  Modal until training starts.
- R8. Sending, review and pulling fixes work with no Modal account. Go
  appears once a Modal token is added in the server's settings.

### Review

- R9. The table shows, per take: the corrected text, the flags, the length,
  the date and a player. It sorts and filters by each, and handles several
  thousand takes without slowing down.
- R10. A take is in one of three states: to review, approved, left out. The
  user can change the state and edit the text.
- R11. A dictation that is To check in the app arrives as to review, with
  the app's reason shown (rewritten or recovered). Approving it or leaving
  it out on the web answers it in the app too. A dictation no model
  answered is not sent: it is most likely silence or sound past recovery,
  and it stays To check in the app.
- R12. Flags come from what the app already sent, with no speech model run
  on the server:
  - **Language**: the text or the models' transcripts are not in the
    session's language. These takes start as left out.
  - **Second look**: the corrected text differs most from what the models
    heard, or was accepted unchanged while the models disagreed.
- R13. Flags are advice. They order and filter the table; they never block
  training or change text. For the voices Fennec serves, disagreeing with a
  speech model is normal.
- R14. Takes the user already reviewed in an earlier session arrive marked
  as such and are not flagged again unless their text changed since.

### Fixes back to the app

- R15. Every change (new text, left out, approved) is recorded against the
  take's ID and the version of its text the app sent.
- R16. The app pulls changes whenever it likes, in pieces, and confirms each
  one only after saving it. A new text becomes a new final in the app's
  history; left out becomes the dictation's use; approved is remembered so
  R14 can work. Either answer clears a dictation's To check flag.
- R17. Fixes made on the web apply in the app as they arrive, also when the
  app's text for a take changed after it was sent: the web's fix wins, and
  the app keeps its own text as an earlier version, so nothing is lost
  (decided 2026-11-27; before, the app asked which text was right).

### Training

- R18. Go trains on the approved takes only. The set of takes and its split
  into train, dev and held-out are frozen when the first run of a session
  starts, so every model in the session is scored on the same held-out
  takes.
- R19. Each run has an ID created before Modal is asked to start it. Asking
  twice with the same ID starts one run. After a restart the server finds
  its runs again by ID.
- R20. The page shows each run's state, step and loss while it trains, and
  the reason when it fails. A run can be cancelled.
- R21. A finished run publishes a `.fennecmodel` package with its held-out
  score. The app lists a session's models and downloads the ones the user
  picks, straight from Modal through a short-lived link, checksummed and
  resumable, then imports them as it imports a package today.

### Deletion

- R22. A session ends when the user clicks Finish. The server then waits
  until the app has confirmed the changes and the chosen models, and deletes
  the session: audio, text, flags, and on Modal the session's own volume,
  adapters and checkpoints included.
- R23. A session with no activity for 3 days is deleted the same way,
  collected or not. The page and the app show the deadline and what is still
  uncollected, and the app warns before it passes.
- R24. A session's Modal volume is its own, apart from the CLI's, and
  nothing but the downloaded model package outlives the session: its
  adapter goes with it, so the model cannot be exported again or trained
  further without training anew. fennec-trainer's rule that exports and
  adapters are never deleted covers what the CLI writes, and stays.
- R25. **Delete now** is always available.
- R26. Deletion stops new writes first and retries until every part is
  confirmed gone. Text is never written to logs.
- R27. The docs say plainly what deletion means: access ends at once; what a
  provider may keep for a while afterwards is stated per provider.

### Spend

- R28. Before Go, the page shows an estimate of the run's cost.
- R29. Each user has a monthly limit. A run's highest possible cost is
  reserved against it before the run starts, and corrected to the real cost
  when it ends. A run that would pass the limit does not start.
- R30. Every run has a hard time limit, and a user has one run at a time.
- R31. Setup asks for provider-side caps as well (a Modal budget, a capped
  OpenRouter key), because only those hold if the server itself is broken
  into.
- R32. The first version makes no OpenRouter calls, so its limits cover
  Modal. The same reserve-then-correct rule applies to OpenRouter as soon as
  the server calls it.

## Architecture

Decided by the owner on 2026-11-25.

- **Convex, self-hosted, with SQLite.** It holds sessions, each take's
  text, flags, review state, runs, progress and spend. Chosen for typed API
  shapes, writes that run as transactions, and little code per feature.
- **A ready-made S3-compatible file store** beside it in Docker holds the
  audio, which the browser plays from it through short-lived links. Convex's
  own file storage is not used: a trial showed it cannot carry large files
  through its functions and that self-hosted Convex leaves deleted files on
  disk.
- **The web interface** is React and TypeScript on Convex, with shadcn/ui
  components restyled to Fennec's look. The app's
  [style guide](../../fennec-mac/docs/style-guide.md) gains a web section:
  the same principles and tokens, with one stated exception, the review
  table's density. Wireframes for this project go to Opus and Sol; once
  they and the author agree, the prototype is built without waiting for
  the owner's approval of the wireframes.
- **All Python stays in fennec-trainer**, deployed as a Modal app. The
  server calls it over HTTPS with a shared secret and never imports its
  source.
- **The server deploys the Modal app.** The user adds a Modal token in the
  server's settings, and a small Python container in the Docker setup
  deploys the training code the server shipped with, so the two versions
  always match. The token is stored on the server and never shown again.
- **The server asks, Modal never calls back.** Modal cannot reach a server
  on localhost, so the server starts work and then polls for progress.
- **Models never pass through the server.** The app downloads them from
  Modal directly.

### Where the code lives (proposed)

- `fennec-server/`: a new project folder with the Convex functions, the web
  interface and the Docker setup.
- `fennec-trainer/`: gains the Modal app's HTTPS interface. The CLI keeps
  working and shares the training code with it.
- `fennec-mac/`: the Train your own model wizard is built for the server
  only: Connect (the URL and key, once), Send, and Collect (fixes and
  models), with review and Go on the web page it opens. The CLI keeps the
  app's existing **Export for training…** and **Import a trained model…**,
  with its instructions in fennec-trainer's docs. The wizard's earlier
  design, with a terminal command, is dropped.

### Contracts between the projects

Each is versioned and owned by one project's docs, as the repository's
AGENTS.md requires.

| Contract | Direction | Status |
|---|---|---|
| Training export, format 1 | app → trainer (CLI) | exists, unchanged |
| Session upload | app → server | new: the export's fields per dictation, plus To check and its reason |
| Model package, `.fennecmodel` | trainer → app | exists, unchanged |
| Changes | server → app | new: text, use and reviewed state per take |
| Training interface | server → trainer on Modal | new: start, status, cancel, delete, download link |

## Prove first

These are unproven and can each sink a part of the design. They are the
first work, before any feature.

1. **Docker start.** Self-hosted Convex comes up with one command, with its
   key generated and our functions deployed, on a clean Mac. Then: a restart
   during a run, and an upgrade with uncollected fixes.
2. **Text deletion in Convex.** Deleted records leave the database within a
   known time. Convex keeps old versions for 14 days by default; with the
   window shortened, a trial saw one record go after about seven minutes,
   and its bytes were still in the database file.
3. **The file store.** Pick one; show real deletion, playback with seeking,
   and resumable upload.
4. **Training in a container.** The steps the CLI runs on the Mac today
   (reading the export, splitting takes, the whisper.cpp merge) run inside
   the Modal app.
5. **Deleting on Modal.** One volume per session, deleted whole; find what
   Modal documents about how long deleted data is kept.

Already shown in the trial: starting, polling, failing and cancelling a
Modal run from a local Convex backend, and a 2 GB download straight from
Modal through a signed link.

## Milestones

1. The five proofs above.
2. Connect, send, list and play: the app uploads a session and the page
   lists its takes. Delete now works.
3. Review: flags, editing, states, and the app pulling changes back.
4. Train: Go, limits, progress, scores, and the app downloading a model.
5. Finish and expiry, with the deadline shown in the page and the app.

Each milestone is one or more pull requests reviewed as the repository's
AGENTS.md says, with `/security-review`, since every one touches keys or the
network.
