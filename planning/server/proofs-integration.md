# The three together: the app, the server and the trainer

Run on 2026-11-25 and 26 on one Mac (macOS 27, Docker Desktop), on branch
`fennec-server`: the debug Mac app, fennec-server's Docker setup and the
dev trainer `fennec-server-dev` on Modal. Nothing touched Fennec's own data
or the installed app: every run used `FENNEC_TEST_HOME` in a fresh temporary
folder and the debug app's own preferences, deleted afterwards.

## How it was run

```sh
# fennec-server/: the setup, a key, and .env naming the fake trainer (README)
docker compose up -d --wait --build
export FENNEC_SERVER_KEY=$(docker compose run --rm init key | tail -1)
# fennec-mac/
sh Scenarios/run.sh train                  # fake trainer, no Modal
# fennec-server/.env naming the dev trainer instead:
#   FENNEC_TRAINER_URL=https://WORKSPACE--fennec-server-dev-api.us-east.modal.direct
#   FENNEC_TRAINER_SECRET=$(cat ~/.config/fennec-server-dev/secret)
docker compose up -d --wait
sh Scenarios/run.sh train --real-trainer
```

The run is the app's [Train scenario](../../fennec-mac/docs/spec.md#scenarios):
XCUITest drives the debug app, Playwright (`fennec-server/scripts/scenario-web.ts`)
drives the page in the same run, and `run.sh` checks the store afterwards.
The "by hand" pass was the same steps run one at a time while the scenario
was being written: every failure below was first seen that way, in the
screenshots, the store or the backend's log.

## The dictations

`Fennec --seed-dictations <folder>` (debug builds only) records 64
dictations through the store's own calls, spoken by `say -v Samantha`: a raw
WAV at the voice's rate, the processed 16 kHz WAV, three models' transcripts,
the combined guess and the final. 48 s, 15 MB.

| Kind | Count | What the server should do |
|---|---|---|
| Agreed (a third with one model dropping a word) | 40 | sent approved, no flag |
| Names two of three models misheard | 6 | Second look |
| A wrong word in the final, the models right | 4 | sent approved |
| To check, rewritten | 3 | to review |
| To check, recovered after a crash (no processed audio yet) | 2 | to review, audio made at Send |
| No model answered | 1 | not sent |
| Bulgarian text | 4 | Other language, left out |
| Training speech | 2 | sent approved |
| Left out, cancelled | 1, 1 | not sent |

## What happened (fake trainer, the passing run)

`sh Scenarios/run.sh train`, 27 steps, about 4 minutes including the build
and the seeding (2 min of app and page).

| Step | Result |
|---|---|
| Send | 61 of 64 sent (exactly the kinds above). The file store was paused when 33 had arrived; Fennec, showing 33 of 61, was killed; launched again it carried on to 61 of 61 |
| After sending | two finals edited in Fennec; one dictation deleted in Fennec and withdrawn from the server (61 → 60) before training |
| The page | opened from the app's one-time link (Open the page); 11 left to look at (3 rewritten, 2 recovered, 6 Second look); 4 Other language left out |
| Review | 3 rewritten answered (right, fixed from the models, left out); a recovered recording typed and approved, the other left out; 3 wrong finals fixed from what the models heard (2 of them the ones edited in Fennec); 2 Second look approved; 1 take left out |
| Go | the fake trainer, about 10 s |
| Collect | the app had pulled most fixes already (every 15 s while its window is open); Which text is right? 1 of 2: ⌘1 kept Fennec's; 2 of 2: the web's taken; the model downloaded, checked and imported |
| The page after | the dictation Fennec kept shows Fennec's text; nothing left to collect |
| Finish, Done | the page shows the deletion; the app shows All collected with the model to turn on |
| The store | 63 dictations; 4 finals from the web; 7 versions marked reviewed; To check left: only the one no model answered; changes: 4 text applied, 1 text kept (declined), 6 use, 7 reviewed, all confirmed; 1 model imported and confirmed; no uploads left |

## Against the real trainer

`sh Scenarios/run.sh train --real-trainer`, on `fennec-server-dev` (Whisper
large-v3-turbo, A100 80 GB):

| Step | Result |
|---|---|
| Send | killed at 34 of 61 (the file store paused), then 61 of 61 |
| Go | 53 approved takes; pushed and frozen; the run `queued` about 70 s after Go, `running` 10 s later |
| Training | 33 of 88 steps (early stop), loss 0.26 → 0.003, packaging, `succeeded` about 3 min after Go (the page's "Done · 2 min"); held-out WER 0.0 → 0.0 on 5 takes (synthetic speech the base model already hears perfectly) |
| Collect | the model listed (1.62 GB); its download stopped at 131 MB by unticking and continued by ticking again; 1,624,555,275 bytes, SHA-256 `2da1c7a0…3ee558` equal to the manifest's; imported through the app's package validation as "whisper-large-v3-turbo v1" and confirmed. The download took 167 s in one run and 410 s in another |
| Turn on, transcribe | Done's Turn on loaded it (whisper.cpp); Dictations › To check › Run the models and review on the dictation no model answered: the imported model alone heard "Write down the code for the front door." word for word, in 1.6 s; the review shows it (GPT-6 Luna didn't answer: test runs have no OpenRouter key) |
| Whole run | 31 steps, 15 min 28 s (`sh Scenarios/run.sh train --real-trainer`) |

The same flow ran five times against the real trainer while the scenario's
last steps were settled (the training and download steps passed each time).

## Deletion, everywhere

After Finish (the run above, and a session checked by ID the same way,
`jx7d74y15wk5awj9c5yj7yyp098jzhas`):

- **The app**: All collected; its uploads, `client_id` and partial downloads
  forgotten (`server_takes` empty).
- **Modal**: `modal.Volume.from_name("fennec-server-dev-<session>").hydrate()`
  raised `NotFoundError` a minute after Finish; the run answered `404`;
  `modal volume list` shows only `fennec-server-dev-bases` and the CLI's
  volumes, no session volume.
- **The server**: `GET /session` `404` once the last upload link expired
  (about 7 minutes after the last upload). Convex tables `sessions`,
  `takes`, `heard`, `changes`, `undo`, `runs`, `models`: 0 rows; `spend`
  keeps its 14 rows (IDs and cents, no text). `deletion:orphans`: 0 files in
  the store without a session, so the store holds nothing.
- **Logs**: no take text (English or Bulgarian), API key, trainer secret,
  page link or signed URL in any container's log (2,067 lines).

## Everything again, from clean

After the fixes, with `docker compose down -v` and a new key, on 2026-11-26:
`uv run pytest` 63 passed and `uv run ruff check` clean (fennec-trainer);
`npm run check` 88 tests passed, `npm run e2e` PASSED in 449 s, `npm run
test:page` 20 passed in 9.4 min (fennec-server; the renders it rewrote in
`screens/` were put back, nothing in the page changed); `swift test` 154
tests passed and `swiftlint lint --strict` clean (fennec-mac); `sh
Scenarios/run.sh train` 27 steps, passed. The real-trainer run above is the
last of the five.

## Bugs found and fixed

| Where | What | Fix, and its test |
|---|---|---|
| fennec-server `convex/app.ts`, `http.ts` | The app sends 4 takes at once; each upload's two mutations wrote the session, so Convex gave up on them (optimistic concurrency) and the API answered `500` at 43 of 61; the app then waited 30 s | An upload link writes the session only when its record of the links' end (kept a minute ahead) doesn't cover the link; the two calls are asked again a few times on such a refusal. `tests/api.test.ts` "parallel uploads"; live: no `500` in any later run |
| fennec-mac `Train.swift` | A session the server is deleting was taken for Fennec's own (an earlier one, deleted on its page), and after Finish the app waited for the session's last record (up to 6 min) and then said "Session over … before it was finished" | A deleting session counts as gone; Finish notes that it finished. `ServerTests` "aSessionBeingDeletedIsOverAndNeverTakenForFennecs" |
| fennec-mac `App.swift` | With Train's window open, the hand-off card and Collect only changed every 5 minutes: a finished model or new fixes didn't show | The session is read every 15 s while the window is open |
| fennec-mac `TrainViews.swift`, `Train.swift` | Which text is right?: ⌘2 pressed right after ⌘1 reached the first question's button, and saved the first dictation's web text onto the second dictation as "edited by hand" (seen live: "We need twelve chairs …" written over "The keys are in the blue drawer") | Each choice carries the question it answers; one for a question already answered changes nothing. `ServerTests` "aChoiceAnswersOnlyTheQuestionItWasMadeOn" |
| fennec-mac `DictationsView.swift` | Save (⌘↩) in Dictations could save the text as the view was last drawn, not as typed: a fast edit was saved as "T" | Save reads the text when pressed; live: the scenario's edits saved whole in every later run |
| fennec-mac `TestDictations.swift` | `say` sometimes never returns | stopped after 30 s and asked again (debug-only seeding) |

The scenario harness itself needed: `:` typed as a key (XCUITest drops it),
the key redacted from the saved xcodebuild log, signals through files only
run.sh and the page write (a UI test can't write files), and stale helper
processes killed at start.

## Seen, not fixed (in the roadmap)

- Flags: a final with one wrong word that every model heard right scores 1
  and gets no Second look.
- The Convex backend logs `out_of_retention` every 10 s from 10 minutes
  after start; nothing failed because of it.
- Turning on the imported model right after Done: until it has loaded
  (seconds), a dictation says no model is ready.

## Cost

Five real runs of Whisper large-v3-turbo on the dev trainer (each about 2
minutes of GPU): $0.75 billed for `fennec-server-dev` on 2026-11-26
(`modal billing report --for today`), about $0.15 a run. Each run's model is
1.6 GB, downloaded into the run's temporary data folder and deleted with it.
