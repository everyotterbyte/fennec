# fennec-server

A backend you run yourself with Docker, for
[Fennec](../fennec-mac/), a macOS dictation app for people existing dictation
apps serve badly ([core.md](../core.md)). The app sends it dictations; in its
web page you review and fix them and start training; the server trains on
Modal through [fennec-trainer](../fennec-trainer/), the app collects the fixes
and the models, and the server deletes the session
([PRD](../planning/server/prd.md), [spec](docs/spec.md)).

This is the backend and its web page: the API, the data, flags, the Review,
Train, Session and Settings pages, training on Modal, and deletion. Renders
of every screen are in [planning/server/screens/](../planning/server/screens/).

## Run it

Needs Docker with Compose 2.23.1 or later. In an empty folder of its own, with
the newest release's `compose.yaml`:

```sh
curl -fLO https://github.com/fennec-voice/fennec/releases/latest/download/compose.yaml
docker compose up -d --wait          # first time: pulls the images, a few minutes
docker compose run --rm init key     # once: creates your user and prints its API key, once
```

The images are built for Intel and ARM machines by the release workflow;
`gh attestation verify oci://ghcr.io/fennec-voice/fennec-server-web:<version> --repo fennec-voice/fennec`
checks one; 0.1.1 and earlier, built before the repository moved, are
`ghcr.io/everyotterbyte/...` with `--repo everyotterbyte/fennec`. To run it from this folder instead, with your own changes, add
`--build` to `up`: Compose builds the images here, as the `dev` version.

The app connects to `http://127.0.0.1:3211` with that key. Running `key`
again replaces the key; the old one stops working. Every port listens on
127.0.0.1 only:

| Port | What |
|---|---|
| 3211 | the app's API, `/api/v1` |
| 8770 | the web page (the app opens it signed in) |
| 3210 | Convex, for the page |
| 3900 | the file store, for signed audio links |

`docker compose down` stops it and keeps the data; `docker compose up -d
--wait` starts it again and deploys only if the functions or settings
changed. `docker compose down -v` deletes everything it holds.

A release checks GitHub for a newer one when it starts and every 6 hours.
While it is 0.1 or more behind (0.1.x when 0.2.0 is out), its page shows only
how to update; the app's API keeps working.

Training runs on your Modal account. Open the page from Fennec, go to
Settings and paste a Modal token (`modal token new`, or the `token_id` and
`token_secret` in `~/.modal.toml`). The `deployer` container then deploys the
training code built into it (fennec-trainer, from `../fennec-trainer` at
build time) as a Modal app named `fennec-` and 10 hex digits, in about two
minutes; Settings says when it is connected. Set a budget in Modal too
(R31). Without a token, sending, review and collecting fixes work and Go is
refused. Remove in Settings stops that app and deletes what it holds.

For development, a trainer of your own in `.env` beside `compose.yaml` wins
over the deployed one:

```sh
FENNEC_TRAINER_URL=https://…modal.direct
FENNEC_TRAINER_SECRET=…
```

Other commands:

```sh
docker compose run --rm init limit 2000                     # the monthly spending limit, in cents ($20 is the default)
docker compose run --rm init run deletion:sweep "{\"asOf\": $(( ($(date +%s) + 3*86400 + 60) * 1000 ))}"  # expire as if 3 days had passed
docker compose exec backend ./generate_admin_key.sh          # Convex's admin key, for the Convex CLI
```

### Upgrading

To move to a new release, download its `compose.yaml` over the old one (the
`curl` line above) and `docker compose up -d --wait`. The data stays in the
same volumes.

The Convex backend and Garage images are pinned in `compose.yaml`. To
upgrade them, change the tag and `docker compose up -d --wait`: Convex migrates
its database in place on start (its log says `Executing Migration N`). An
upgrade from `cf39368` to `f1fe37b` with an uncollected fix kept the fix
([proofs](../planning/server/proofs.md#proof-1-docker-start)). Collect fixes
first when you can. Convex's own advice is an `npx convex export` before
upgrading; that file holds your dictations' text, so delete it once the
upgrade works. There is no downgrade.

### Releasing

Tag the commit on `main` and push the tag:

```sh
git tag server-v0.2.0
git push origin server-v0.2.0
```

The [server's release workflow](../.github/workflows/release-server.yml)
waits for your approval in the `release` environment, as the Mac app's does,
and refuses a tag that isn't on `main` or a version already released. It
builds the `init`, `deployer` and `web` images for `linux/amd64` and
`linux/arm64`, pushes them to `ghcr.io/fennec-voice/fennec-server-*` with
that version, attests them, and publishes the release with a `compose.yaml`
that has no build sections and pins each image by the digest it pushed. The
newest version is marked latest, so the download link above gets it; the
Mac app's releases never are.

The first release stops before publishing, because GitHub makes new
packages private: on GitHub, open each of the three `fennec-server-*`
packages, Package settings › Change visibility › Public, then re-run the
failed job.

## End-to-end check

Plays the Mac app and the web page against the running setup: 53 takes made
with `say` (5 with Bulgarian text, 8 that two of three models misheard, 6 To
check), an upload link used after Delete now, upload, flags, review with
answers, undo and fixes, collecting fixes, Go, progress, the model downloaded
in two ranges with its checksum, Finish, and checks that everything was
deleted (the late audio too) and that no text, key, link or secret reached
the containers' logs. It takes about 7 minutes, most of it waiting for the
upload links to expire before the sessions' last rows go.

With the fake trainer (`scripts/fake-trainer.ts`, which answers as
fennec-trainer's `server.py` does):

```sh
umask 077; printf 'FENNEC_TRAINER_URL=http://host.docker.internal:8787\nFENNEC_TRAINER_SECRET=%s\n' "$(openssl rand -hex 32)" > .env
docker compose up -d --wait --build
npm ci --ignore-scripts
FENNEC_KEY=$(docker compose run --rm init key | tail -1) npm run e2e
E2E_RESTART=1 FENNEC_KEY=… npm run e2e     # also takes the setup down and up while the run trains
```

The fake trainer's first reply to "start this run" is dropped on purpose, so
the run waits 30 s for the server's retry.

With a real trainer, such as a dev instance of fennec-trainer on Modal (one
training run on Whisper large-v3-turbo, about $0.25 and 3 minutes on the GPU;
the model is 1.6 GB to download; it also checks with `../fennec-trainer/.venv`
and your Modal login that the session's volume is gone):

```sh
umask 077; printf 'FENNEC_TRAINER_URL=%s\nFENNEC_TRAINER_SECRET=%s\n' "https://…-api.us-east.modal.direct" "$(cat ~/.config/fennec-server-dev/secret)" > .env
docker compose up -d --wait
E2E_TRAINER=real FENNEC_KEY=… npm run e2e
```

## With the Mac app and the trainer

The three projects run together on one Mac with the debug app
([fennec-mac's AGENTS.md](../fennec-mac/AGENTS.md#data-and-isolation)), so
nothing touches Fennec's own data:

```sh
# here: the setup with the fake trainer in .env, as above, and a key
docker compose up -d --wait --build
export FENNEC_SERVER_KEY=$(docker compose run --rm init key | tail -1)
# in ../fennec-mac: the app's Train scenario, its page driven by Playwright (scripts/scenario-web.ts)
sh Scenarios/run.sh train                    # about 4 minutes, no Modal
sh Scenarios/run.sh train --real-trainer     # .env naming a real trainer (as above): one run, about $0.25
```

The scenario seeds a fresh data folder with synthetic dictations, and
Fennec sends them, the page reviews and trains, Fennec collects the fixes and
the model, and Finish deletes the session
([fennec-mac's spec](../fennec-mac/docs/spec.md#scenarios),
[the integration proof](../planning/server/proofs-integration.md)). To
look by hand instead: `../fennec-mac/.build/FennecDebug.app/Contents/MacOS/Fennec
--seed-dictations <empty folder>`, then launch the debug app with
`FENNEC_TEST_HOME` set to that folder.

## Develop

```sh
npm ci --ignore-scripts
npm run check        # typecheck, lint, unit tests; no Docker needed
npm run build:web
```

`npx vite` serves the page on 127.0.0.1:8771 against the running backend
(open a link from `npm run seed` with 8770 changed to 8771). To fill a
session to look at, without the app:

```sh
FENNEC_KEY=fk_… npm run seed -- 300 280   # 300 takes, 280 with a recording; prints a one-time link
```

## Test the page

Playwright drives the real page (`http://127.0.0.1:8770`, or `WEB_URL`)
against the running setup with the fake trainer, so `.env` must point at it
as for the end-to-end check. It starts the fake trainer itself and makes a
key (or uses `FENNEC_KEY`); it replaces the key once, so enter a new one in
Fennec afterwards. It deletes the user's session as it goes. Not in CI.

```sh
docker compose up -d --wait --build       # after any change to web/ or convex/
npx playwright install chromium           # once
npm run test:page                         # every test, about 10 minutes
npm run test:page -- review               # one file: review, train, session, settings, perf, screens
```

Each test leaves a video of the page in `test-results/`, except `perf`.

`perf` sends 5,000 takes and prints what it measured. `screens` renders every
screen and state, light and dark, into `planning/server/screens/`; for
Settings it points the server at a fake deployer for a moment (no token
reaches Modal) and puts every setting back.
After a schema or function change, regenerate `convex/_generated/` against
the running backend, then commit it:

```sh
CI=1 CONVEX_SELF_HOSTED_URL=http://127.0.0.1:3210 \
  CONVEX_SELF_HOSTED_ADMIN_KEY=$(docker compose exec -T backend ./generate_admin_key.sh | tail -1) \
  npx convex codegen
```

`CI=1` stops the Convex CLI from sending errors and traces to Convex's Sentry.
