# Fennec

A macOS menu bar dictation app that does everything it can to produce
faithful dictation, for people existing dictation apps serve badly: people
with speech impairments, disabilities or heavy accents, and anyone who cares
about very accurate dictation. Fennec is developed with a speaker with
muscular dystrophy. [core.md](../core.md) says what it is for and how it works.

- **Several models transcribe.** Each take goes to several speech-to-text
  models, cloud and local. They make different mistakes.
- **An LLM combines.** A fast, cheap LLM works out what you actually said
  from all the transcripts. You correct the suggestion and it is pasted.
- **Your voice, measured.** Setup's voice test runs your speech through every
  model and picks the ones that hear you best.
- **Your own model.** Training offers two ways: export your corrected
  dictations for [fennec-trainer](../fennec-trainer/)'s command line and
  import the model it makes, or, once Fennec Service connects your own
  [Fennec server](../fennec-server/), send them there, check them and train
  a model of your voice; Fennec brings back your fixes and the model.

Everything is built. The live checks still open are the unticked items in
the spec's [Acceptance criteria](docs/spec.md#acceptance-criteria).

## Build

Requires macOS 26 and Xcode with Swift 6.2 or later.

```sh
./build.sh
open .build/Fennec.app
```

The first build downloads checksum-pinned whisper.cpp, sherpa-onnx, ONNX
Runtime and transcribe.cpp binaries. `build.sh` signs with your first Apple Development identity
(or `FENNEC_SIGN_IDENTITY`), so macOS keeps permission grants across
rebuilds; without one it signs ad hoc and macOS asks again after every build.
Copy the app to Applications before granting permissions:
`ditto .build/Fennec.app /Applications/Fennec.app`.

You need an [OpenRouter](https://openrouter.ai) key for the cloud speech
models and the combining LLM. Keys live only in the Keychain. A
[Fennec server](../fennec-server/) is optional; to train there, enter its
address and key on Fennec Service and Connect.

## Use

Press **⌃R** to start and again to stop, fix the suggestion, then press
**Return** to paste. Fennec keeps its database, recordings and models in
`~/Library/Application Support/Fennec`; quit it before backing that folder up.

## Develop

```sh
swift test
swiftlint lint --strict
```

The tests need no keys, downloads or microphone. CI runs them, the lint and
the app build on a self-hosted Mac only for branches of this repository; a
pull request from a fork gets only the secret and link checks, so run both
commands locally before opening one. `sh Scenarios/run.sh voice-test` (or
`dictation`, `training-speech`) drives a debug build end to end for a video
and screenshots; it takes over the screen. To point a debug build
(`sh build.sh debug`) at a Fennec server, launch it with
`FENNEC_TEST_HOME=<empty folder>`, `FENNEC_SERVER_URL=http://127.0.0.1:3211`
and `FENNEC_SERVER_KEY=<key>`; `.build/FennecDebug.app/Contents/MacOS/Fennec
--seed-dictations <empty folder>` fills such a folder with synthetic
dictations first. `sh Scenarios/run.sh train` runs the app, a
[Fennec server](../fennec-server/README.md#with-the-mac-app-and-the-trainer)
in Docker and its page together, with a fake trainer, or the real one
(fennec-trainer on Modal) with `--real-trainer`.

- [Spec](docs/spec.md): what the app does, screen by screen.
- [Style guide](docs/style-guide.md): how it looks and talks.
- [AGENTS.md](AGENTS.md): the code map, optional live checks, debug builds
  and rules, for contributors and coding agents.
