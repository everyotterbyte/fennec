# Roadmap

What is open, by project. Not in priority order.

## Publishing

- Choose a license, then create the public GitHub repository and push.

## fennec-mac

- The live acceptance checks still unchecked in the spec's Acceptance criteria.
  Train's still need: Connect refusing an address and the key in the real
  Keychain (test runs keep keys in memory), Open the page in the default
  browser (the scenario hands the link to Playwright), closing the window
  mid-send, the expiry warning on Home, the menu and the badge, and a
  session that expires or is deleted on its page mid-send.
- Which text is right?: right after a choice, ⌘1 or ⌘2 can still reach the
  question just answered for a moment (SwiftUI keeps the old key
  equivalents); since 2026-11-26 such a press changes nothing, but it is
  lost. The Train scenario clicks the second choice for that reason.
- Scenario videos end after the app quits, so their last frames can show
  what was behind Fennec's window; crop the end too.
- Known issues:
  - A provider's 200 answer that carries an error shows as "returned no words"
    instead of the error.
  - Home's "Dictations pasted" bar counts copied dictations too. The spec says
    that is intended; decide whether it is.
  - The review's marks have no scenario yet: the dictation scenario's three
    takes leave no marks.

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
