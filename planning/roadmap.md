# Roadmap

What is open, by project. Not in priority order.

## Publishing

- The first Mac release: the one-time setup in
  [Releasing](../fennec-mac/docs/releasing.md), then tag `mac-v0.1.0`. Still
  unchecked live: installing with Open Anyway, and an update from one release
  to the next keeping the microphone and Accessibility permissions.
- The first server release: tag `server-v0.1.0`, then make its images
  public if GitHub left them private.

## fennec-mac

- The live acceptance checks still unchecked in the spec's Acceptance criteria.
  Training's still need: Connect refusing an address and the key in the real
  Keychain (test runs keep keys in memory), Open the page in the default
  browser (the scenario hands the link to Playwright), leaving Training
  mid-send, the expiry warning on Home, the menu and the badge, and a
  session that expires or is deleted on its page mid-send.
- The Tuning page and tunes as kept records (spec: Fennec window › Tuning,
  Wizards › Tune): the `tunes` table, the page and its cards, New tune…,
  English's voice test as a tune, and Settings' Voice test… folded into it;
  the README, AGENTS.md and gallery follow the code.
- Scenario videos end after the app quits, so their last frames can show
  what was behind Fennec's window; crop the end too.
- Known issues:
  - A provider's 200 answer that carries an error shows as "returned no words"
    instead of the error.
  - Home's "Dictations pasted" bar counts copied dictations too. The spec says
    that is intended; decide whether it is.
  - Hearing a dictation again in another language, stopped with Esc, keeps
    the answers that came back; hearing it again later in that language
    successfully can mix them with the new answers in its scores, detail and
    export. Answers need to know which run they belong to.
  - The review's marks have no scenario yet: the dictation scenario's three
    takes leave no marks.
  - `ServerTests.aSentDictationDeletedInFennecIsWithdrawn` sometimes fails on
    GitHub's runner: its last check finds a withdrawal still pending. A re-run
    passes.

## fennec-server

- Flags: tune `flags.ts` on real sessions. The app does not yet tell the
  server whether the speaker changed the text themselves, which would tell
  a deliberate correction from a guess nobody checked.
- Not yet run together with the app: deploying the trainer from a Modal
  token in Settings (proved on its own, [proofs](server/proofs.md)), Voxtral
  Mini 3B through the server, a restart of the Docker setup mid-run with the
  app connected, the 3-day expiry, and hosting for other people.
- A deleted session's last record stays until its upload links expire (up
  to 6 minutes, 7 with the minute it is kept ahead); the page shows it as
  deleting meanwhile.
- The first full run on real dictations of the speaker's voice.

## fennec-trainer

- The first full training run on real dictations, scored on its held-out
  slice, and the first Voxtral export.
- How much speech is enough: a learning curve over growing exports.

## Later

- A local-only pipeline for when the network is down: fine-tuned local
  models combined by consensus.
- The paid hosted service from core.md: models reached and training run for
  people who don't want keys or a CLI.
