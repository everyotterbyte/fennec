# AGENTS.md

Guidance for coding agents working on Fennec, the macOS dictation app.

Read [core.md](../core.md) and the repository's [AGENTS.md](../AGENTS.md)
first. core.md is the core truth and wins over this file, the spec and the
docs; where work would contradict it, stop and ask.

The [spec](docs/spec.md) and [style guide](docs/style-guide.md) are the
contracts: read the spec section before changing a screen or flow, and tick
its [Acceptance criteria](docs/spec.md#acceptance-criteria) after a live
check. The [README](README.md) has the build and test commands.

Fine-tuned models come from [fennec-trainer](../fennec-trainer/):
the app exports dictations for training and imports the `.fennecmodel`
package it makes, or sends them to the speaker's
[Fennec server](../fennec-server/), which trains with it, and collects the
fixes and models from there. The formats are in the spec's
[Exchange with fennec-trainer](docs/spec.md#exchange-with-fennec-trainer);
the server's API is in [its spec](../fennec-server/docs/spec.md#the-api).

## Code map

A SwiftPM package (`Package.swift`, macOS 26) with whisper.cpp, sherpa-onnx,
ONNX Runtime and transcribe.cpp as checksummed binary targets, Sparkle for
updates, and macOS's own SQLite and libarchive. `build.sh` produces `.build/Fennec.app`, signed
with a stable identity so macOS keeps its permission grants across rebuilds
(`FENNEC_SIGN_IDENTITY=-` signs ad hoc). `release.sh` makes a release from
it: version, update feed, DMG and appcast ([Releasing](docs/releasing.md)).

- `Sources/FennecKit/`: the library the tests exercise.
  - `Store.swift`: opening SQLite, the schema and its migrations, the query
    helpers and crash recovery. Its extensions: `Store+Recordings.swift`,
    recordings (with their use, To check flag and language), transcripts, finals and
    older corrections; `Store+Scoring.swift`, results, scores, words you had
    to fix, the test sets (each in its language) and the speaker's models' held-out dictations; `Store+Export.swift`, the export, deletion and
    its journal; `Store+Server.swift`, a Fennec server session's takes and
    their versions, its uploads and the takes to withdraw, applying its
    changes (the web's fix wins) and their confirmations, the models
    collected and the ones the speaker chose to download, the sessions'
    cards, and the migration of an earlier build's questions.
    `Store+Tunes.swift`, the tunes (spec › Tuning): each one's language,
    source, models, what it compared and, once finished, its Results.
  - `Server.swift`: Fennec server's API client (`ServerClient`), the
    HTTPS-or-this-Mac rule (`ServerAddress`), the session's manifest
    (`SessionManifest`) and resumable, checksummed model downloads
    (`RangeDownload`).
  - `Suggestions.swift`: what is worth doing next (Dictate, Download, Turn
    on, Train, Tune) and its thresholds.
  - `Audio.swift`: WAV writing, resampling and processed audio.
  - `Catalog.swift`, `TestSets.swift`: the bundled model catalog (with the
    languages each model hears), `Language` (a dictation's language, the
    choices and what a model is asked), `.fennecmodel` packages, and the
    voice test's recorded sets, with the phrases the combining LLM writes for
    another language checked (`TestPhrase.written`).
  - `Keys.swift`: provider keys in the Keychain.
  - `LocalModels.swift`, `AppleTranscriber.swift`: the whisper.cpp,
    sherpa-onnx, transcribe.cpp and Apple Speech runtimes.
  - `Network.swift`, `Downloads.swift`: cloud speech providers and LLMs with
    bounded retries, the app's one OpenRouter limit (`OpenRouterLimit`), a
    take sent to several models as one batch (`Fanout`), key checks (Setup's
    `OpenRouterKey`), and checksummed model downloads.
  - `TestMode.swift` (debug builds only): the test-run switches (a Fennec
    server among them), in-memory keys and `Cassette`, the provider calls
    recorded once and replayed. `TestDictations.swift` (debug builds only):
    the synthetic dictations of `--seed-dictations <folder>`, spoken by `say`
    and recorded through the store, for Train's scenario and by-hand runs.
  - `TrainerSplit.swift`, `TrainerSpellings.swift`: fennec-trainer's split of
    a take by its text, with Whisper's English normalizer and spelling list
    ported, so Fennec can tell a model's held-out dictations without a
    server; change it only together with the trainer.
  - `ScreenContext.swift`: the context around the cursor that Try again
    with context sends: its fields, limits and the fixed instructions.
  - `Scoring.swift`, `Combiner.swift`: strict and normalized WER, word
    alignment and word-level consensus (`Words`), `TestResults` (each
    model's results on a take), `VoiceRanking` (Setup's and Tune's live
    ranking: the top 4, one per family and lab, resampling, bands and the bar), cloud
    combining through a maker's key or OpenRouter, and `Mark` (the review's
    marked words and their readings, stored in `finals.edits`).
- `Sources/Fennec/`: the app.
  - `App.swift`: the menu bar and its menu, the panel, `Navigate` (where
    screens send the person: a window or a section of the Fennec window),
    `DefaultsKey` (every preference key), and `--check-installation`. `FoxIcon.swift`: the menu
    bar's fox. `Feedback.swift`: Report a Problem… and Suggest an Idea…, GitHub's
    issue forms with the diagnostics.
  - `Dictation.swift`: the dictation flow: states, problems, the speaker's
    languages and the dictation language, hearing a dictation again, combining,
    walking, picking and undoing the review's marks, batches of past
    dictations, and the speaker's models run on their held-out dictations.
  - `DesignSystem.swift`: the style guide's colour (`Palette`), spacing,
    radius and type tokens, `FennecTheme`, the shared components every
    screen is built from and the number formats; colours come from
    `Palette` or the system, never literals.
  - `Gallery.swift` (debug builds only): `--gallery <dir>` renders every
    component and Setup's, the voice test in another language's, Tune's and Tuning's, the panel's and the window's (the session
    card in each state among them)
    screens to PNGs in light, dark and Increase Contrast: `sh build.sh debug`, then
    `.build/debug/Fennec --gallery <dir>`.
  - `Wizard.swift`: `WizardWindow`, the frame Setup and the wizards share,
    `WizardPoint`, the microphone row and picker, and `RecordingColumn`.
  - `Recorder.swift`: capture behind the `AudioCapture` protocol, and in
    debug builds `FileCapture`, the test runs' microphone fed from WAVs.
  - `Models.swift`: enabled models, each language's (another's cloud models
    as its voice test chose them), and the local queue (a dictation first).
  - `Setup.swift`, `SetupViews.swift`: Setup's steps, the voice test's
    introduction, session and Results (`VoiceTestStep`, also the window of a
    tune with a voice test), and the key check.
    `ExplainerView.swift`: the explainer's locked-down web view.
  - `Explainer/`: the explainer web page, bundled as a folder.
  - `VoiceTest.swift`: the voice test and training speech engine, in English,
    another language or a mix, whose phrases it has the combining LLM write
    once; a voice test is a tune, on earlier takes or new ones.
  - `Ranking.swift`: what Setup and Tune share: `LiveRanking`, the live
    ranking, its panel and rows, Recorded enough?, `ResultsTable` and
    `ModelPicker`.
  - `RecordTrainingViews.swift`: Record training speech: introduction,
    session, Finished and the speech card.
  - `Tune.swift`, `TuneViews.swift`: Tune: Start, Models to compare,
    Comparing and Results, a finished tune's Results opened from its card
    (`StoredResults`), and `KeyStatus`, the key's lines it shares with a tune
    with a voice test.
  - `PanelView.swift`: the dictation panel: `PanelView` in every state, the
    language control (Listening's segmented control, Review's pop-up button),
    `ModelChip` and the waveform. `SuggestionEditor.swift`: the review's
    text, `SuggestionEditor` with its `ReviewTextView`, `MarkLayoutManager`
    for the marks' underlines and `LineClipView` for whole-line scrolling.
  - `LibraryView.swift`: the Fennec window: its sidebar and routing.
    `HomeView.swift`: Home. `TuningView.swift`: Tuning: the tunes' cards and
    New tune…. `TrainingView.swift`: Training: the speech card,
    the server's card and the command line's, the active session's card with
    its model rows, and the past sessions' lines. `ServiceView.swift`: Fennec Service,
    connecting to a Fennec server and disconnecting.
  - `Need.swift`: `Need`, the problems Home, the menu and the badge show
    (a server session about to expire among them); what each suggestion says
    and does; and Export for training and Import a trained model.
  - `Train.swift`: Fennec server, for as long as Fennec runs: the connection
    (Fennec Service's check, Connect and Disconnect) and, while connected,
    the session: Start, sending, reading it, pulling fixes, the speaker's
    downloads, Finish, Delete now, and the cards.
  - `DictationsView.swift`: Dictations: list, detail, To check, player,
    error marks, Delete sheet.
  - `ModelsView.swift`: Models: the table, row details, the Swift Charts
    chart and the combining prompt editor.
  - `SettingsViews.swift`: Settings' one page, key fields and the shortcut
    recorder.
  - `SystemIntegration.swift`: the global shortcut, paste, and the
    Accessibility and microphone permissions.
  - `RubyPortrait.swift`: Ruby, the vector parts in `Resources/Ruby/` drawn
    as native paths and animated.
  - `Prompts.swift`: the bundled and saved combining prompts.
  - `Resources/`: the catalog, the combining prompt and the one that writes
    another language's or a mix's voice test phrases (`prompts/`), the test and training
    sets, Ruby's rig and artwork, and the runtimes' and Whisper normalizer's licences.
- `Scenarios/`: end-to-end visual runs of the debug app with XCUITest
  (an Xcode project with only a UI test target, `run.sh` and the
  cassettes); on demand only, never in CI ([spec](docs/spec.md#scenarios)).
  `TrainScenario.swift` runs against fennec-server's Docker setup, with
  `fennec-server/scripts/scenario-web.ts` driving the page in the same run.
  `review.py` opens a run for a person to comment on; the spec says how to
  act on its `comments.json`.
- `Tests/FennecKitTests/`: Swift Testing suites with fake capture, fake
  models and mocked URL loading. They need no keys, downloads or microphone.
  `ServerTests.swift` answers the server's API and file store from
  memory. `Fixtures.swift` has what they share: a store in a temporary folder
  (`DataFixture`), the app on it (`AppFixture`), the voice test's fake
  models (`SetupFixture`), `FakeCapture` and `wait`.

## Optional live checks

Off by default, each switched on by an environment variable for
`swift test`:

- `FENNEC_PASTE_QA=1` and `FENNEC_CHROME_PASTE_QA=1`: paste into a
  disposable native app or a local Chrome page; run from a host that already
  has Accessibility access.
- `FENNEC_RUNTIME_QA` and `FENNEC_CATALOG_RUNTIME_QA` (each a folder to
  work in): real local runtimes on real weights. `FENNEC_VOXTRAL_QA` checks a Voxtral package
  ([spec](docs/spec.md#fine-tuned-models-in)).
- `FENNEC_NETWORK_QA=1`: a real HTTPS download and its cancellation.
- `FENNEC_OPENROUTER_QA=1`: every cloud model on a sample made with `say`, with
  the OpenRouter key in the Keychain; it costs a little.
- `FENNEC_KEYCHAIN_QA=1`: a dummy Keychain item, created and removed.

## Data and isolation

The app keeps its database, recordings and models in its own data folder
([spec](docs/spec.md#data)) and never reads fennec-trainer's data. A debug
build honours `FENNEC_TEST_HOME` (an absolute path) as an isolated data
root, with keys in memory and no global shortcut, so parallel checks never
touch real dictations, keys or the installed app; with it,
`FENNEC_SERVER_URL` and `FENNEC_SERVER_KEY` connect it to a Fennec server, and `FENNEC_TEST_CONTEXT` (`screen_context`'s JSON) stands in for the context around the cursor; `sh build.sh debug` gives
the debug app its own bundle identifier and so its own preferences. Tests
use temporary roots. Scenario runs add a file-fed microphone and the
provider cassette ([spec](docs/spec.md#scenarios)).

## Rules

- Provider keys live in the Keychain, never in files, logs or the repo.
- UI follows the style guide: native controls, readable first, calm, one
  accent, never colour alone.
- Keep it as simple and minimal as possible. Before writing code, stop at the
  first of these that works: does it need to exist at all; does this codebase
  already have it; does the standard library do it; does macOS do it; does an
  installed dependency do it; can it be one line. Only then write the
  smallest code that works.
- No abstractions, options or scaffolding nobody asked for. Fewest files,
  smallest diff; deleting beats adding, boring beats clever. Fix bugs at the
  root cause.
- Never simplify away: input validation, error handling that prevents data
  loss, security, accessibility, or anything the spec asks for.

## Definition of Done

A pull request is done when:

1. Every check is green.
2. The spec, README and AGENTS.md say what the code does.
3. A change to the microphone, paste or accessibility has been checked live
   on a real Mac, and the pull request says how.
4. Recordings and past results are preserved.
