# Roadmap

What is open, by project. Not in priority order.

## Publishing

- Choose a license, then create the public GitHub repository and push.

## fennec-mac

- The Train your own model wizard: specified in the spec as three steps (the
  export, the command, the import) and not built; today its buttons open the
  export or Record training speech. Its approved design is in
  [train-wizard/](train-wizard/): stills of the prototype, which had five
  steps and an older command; the spec wins on both. Delete the folder when
  the wizard ships.
- The live acceptance checks still unchecked in the spec's Acceptance criteria.
- Known issues:
  - A provider's 200 answer that carries an error shows as "returned no words"
    instead of the error.
  - Home's "Dictations pasted" bar counts copied dictations too. The spec says
    that is intended; decide whether it is.
  - The review's marks have no scenario yet: the dictation scenario's three
    takes leave no marks.

## fennec-trainer

- The first full training run on real dictations, scored on its held-out
  slice, and the first Voxtral export.
- How much speech is enough: a learning curve over growing exports.

## Later

- A local-only pipeline for when the network is down: fine-tuned local
  models combined by consensus.
- The paid hosted service from core.md: models reached and training run for
  people who don't want keys or a CLI.
