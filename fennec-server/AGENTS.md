# AGENTS.md

Guidance for coding agents working on fennec-server, the self-hosted backend
the Fennec app sends dictations to for review and training.

Read [core.md](../core.md) and the repository's [AGENTS.md](../AGENTS.md)
first. core.md is the core truth and wins over this file, the spec and the
docs; where work would contradict it, stop and ask. The
[PRD](../planning/server/prd.md) says what and why; the [spec](docs/spec.md)
says what the server does and owns the app's API (contract 1). Keep the spec
in step with the code.

Run every command from this folder, `fennec-server/`. `npm run check`
(typecheck, lint, unit tests) runs offline and needs no Docker; CI runs it and
the web build on every pull request that touches this folder. The Docker setup,
the end-to-end run (`npm run e2e`) and the page's Playwright tests (`npm run
test:page`, never in CI) need Docker on a Mac: [README](README.md).

The server talks to the other projects only through formats: the app's API
it owns (the spec's [The API](docs/spec.md#the-api)), and fennec-trainer's
training interface it calls, owned by
[fennec-trainer's docs](../fennec-trainer/docs/fine-tuning.md).

## Code map

An npm project (`package.json`, `package-lock.json`, TypeScript, strict, no
`any`). Self-hosted Convex (SQLite) holds every record; Garage, an
S3-compatible store, holds the audio.

- `compose.yaml`: the Docker setup: `secrets` (makes the store's and the
  deployer's secrets once), `store` (Garage), `backend` (Convex, pinned),
  `deployer` (deploys the training code to the user's Modal account), `init`
  (sets up the store's key and bucket, deploys the functions and their
  settings when they changed, then checks the deployed trainer), `web` (nginx
  serving the built page). `docker/`: the init, web and deployer Dockerfiles,
  `init.sh` (also the `key`, `limit` and `run` commands), `deployer.py`,
  `nginx.conf`; Garage's config is inline in `compose.yaml`, so a release's
  copy runs on its own. A `server-v*` tag publishes the images and that copy
  ([README](README.md#releasing)). The deployer image is built with
  `../fennec-trainer` as a second build context; nothing there is edited.
- `convex/`: the functions.
  - `schema.ts`: users, keys, web links and sign-ins, the Modal token and its
    deployed trainer, sessions (with their counters), takes, what the models
    heard, undo steps, changes, runs, models, spend.
  - `http.ts`: the app's API (contract 1): routing, auth, the strict checks
    of each body, errors. `validate.ts`: the manifest and field checks.
  - `app.ts`: the reads and writes behind the API, each scoped to the key's
    user.
  - `auth.ts`: API keys, the one-time web link and the page's sign-in, the
    single user and its key (`setKey`) and monthly limit.
  - `flags.ts`: Second look and Other language (R12): word alignment, the
    score, the disputed words, script detection. Pure functions; tune here.
  - `review.ts`: take states, the session's counters (`updateTake`), answers
    and undo, and the changes the app pulls (`syncChanges`,
    `confirmChange`): the rules in the spec's [Changes](docs/spec.md#changes).
  - `web.ts`: what the review and Session pages read and write: the table
    (indexed sort, filters, paging), search (an action reading a page of
    takes at a time) and the rows it found, one take with its marks, audio
    links, answers, saves, undo, the saved view, Finish, Reopen, Delete now.
  - `training.ts`: Go (one run per base, one at a time), spend reservation,
    the start steps (freeze, parallel push, dataset, start), polling, cancel,
    the hard time limit, `kick` (which also reads the held-out takes
    of a session frozen without them), and the Train page's `overview`.
    `trainer.ts`: the client of contract 2, where the trainer is
    (`trainerConfig`), and the checks of its answers.
  - `settings.ts`: the Modal token, deploying and removing the trainer
    through the deployer, `ensureDeployed`, the limit, Replace key,
    preferences.
  - `deletion.ts`: Finish, Delete now, the 3-day expiry (`sweep`), the
    deletion that retries until every part is gone and outlasts the session's
    upload links, and the hourly `orphans` sweep of the file store.
    `crons.ts`: the jobs.
  - `updates.ts`: the newest server release from GitHub, and whether the
    page stops for it (0.1 or more behind).
  - `store.ts`: Garage over S3 (aws4fetch): signed links, get, delete, list.
  - `lib.ts`: constants (limits, prices, times), errors, hashing, ownership
    helpers.
  - `_generated/`: made by `npx convex codegen` (README); committed.
- `web/`: the page (Vite, React, TypeScript; [spec](docs/spec.md#the-page)),
  built from `planning/server/wireframes/` with its `REVIEW.md`.
  `src/index.css`: the style guide's Web tokens and every component's style.
  `src/App.tsx`: sign-in through the one-time link, the top bar, routing, the
  error boundary. `src/components/ui.tsx`: glyphs, key caps, buttons, ⓘ, bars,
  checkbox and dialogs on Radix primitives (what shadcn/ui wraps). `src/pages/`:
  `Review.tsx` (toolbar, the virtualised table, keys, answers, undo, editing),
  `Take.tsx` (the take beside it), `Train.tsx`, `Session.tsx`, `Settings.tsx`,
  `Gone.tsx` (no session, deleting, deleted, an expired link, What deleting
  means). `src/lib/`: `keys.ts` (which command a key is, by focus), `marks.ts`
  (the text's disputed words, each model's error marks), `rows.ts` (rows kept
  in place), `player.ts`, `format.ts`, `errors.ts`. `src/assets/ruby.svg`: Ruby.
- `tests/`: Vitest with convex-test; `helpers.ts` puts the file store, the
  deployer and the fake trainer behind `fetch`. They need no Docker or
  network. `page.test.ts` tests the page's logic in `web/src/lib/`.
- `playwright/` and `playwright.config.ts`: the real page against the running
  setup with the fake trainer: `review`, `train`, `session`, `settings` (axe
  on every screen, light and dark), `perf` (5,000 takes), and `screens`, which
  renders every screen into `planning/server/screens/`. `setup.ts` starts the
  fake trainer and makes a key; `fixtures.ts` signs in, checks the console.
- `scripts/seed.ts`: a session of the wireframes' sample takes, any size,
  sent as the app does (for the page and its tests).
- `scripts/fake-trainer.ts`: a fake of contract 2 that answers as
  fennec-trainer's `server.py` does (routes, status and error codes, bodies,
  limits, signed links, ranges); the unit tests call it in memory, the
  end-to-end run serves it over HTTP. Keep it in step with `server.py`.
  `scripts/e2e.ts`: plays the Mac app and the page against the running
  setup, with the fake or a real trainer. `scripts/scenario-web.ts`: the
  page's half of the real Mac app's Train scenario
  (`../fennec-mac/Scenarios/run.sh train`).

## Rules

- Keep it as simple and minimal as possible. Before writing code, stop at the
  first of these that works: does it need to exist at all; does this codebase
  already have it; does the platform (Convex, the standard library) do it;
  does an installed dependency do it; can it be one line. Only then write the
  smallest code that works.
- No abstractions, options or scaffolding nobody asked for. Fewest files,
  smallest diff; deleting beats adding, boring beats clever. Fix bugs at the
  root cause.
- Never simplify away: input validation, error handling that prevents data
  loss, security, or anything the spec asks for.
- Every function that reads or writes a session checks it belongs to the
  caller's user; another user's IDs answer as unknown ones do (404).
- Text and keys are never logged, never put in an error message, an index
  key, a scheduled function's arguments or a URL path. Secrets are made in
  actions (`newSecret`), never in queries or mutations, and stored as SHA-256.
- A deletion stops writes first and never reports done before every part is
  confirmed gone.
- Anything the server asks the trainer must be safe to ask again, and a
  request that cannot be taken back is recorded as maybe sent before it is
  sent.
- The Modal token and the trainer's secret never leave the server's
  functions: no query returns them.
- No secrets in the repository: they live in Docker volumes, `.env`
  (ignored) and Convex's environment.
