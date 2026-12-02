<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/title-dark.png">
    <img src="design/brand/title-light.png" alt="Fennec" width="560">
  </picture>
</h1>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="marketing/visuals/fennec-home-dark.png">
  <img src="marketing/visuals/fennec-home-light.png" alt="How Fennec works: you speak, several models listen, one best guess, you check it and paste. Every fix teaches Fennec your voice.">
</picture>

A macOS dictation app that does everything it can to write down what you
actually said. It is for people existing dictation apps serve badly, such as
those with speech impairments, disabilities or heavy accents, and for anyone
who cares about very accurate dictation. Fennec is developed with a speaker
with muscular dystrophy. [core.md](core.md) says what it is for and how it
works.

By default, a voice test at setup compares cloud speech-to-text models and
picks the ones that between them hear you best. Each dictation goes to the
models in use, in the cloud or on your Mac, and usually a language model
combines what they heard. You fix the text until it is what you said, and
Return pastes it: pasting accepts it as correct.

If you want, the text you accepted can train a model of your own voice,
which then runs on your Mac alongside the others. You start training from the
command line or from a server you run; either way it runs on a GPU you rent
from Modal.

## The voice test

<img src="marketing/visuals/fennec-voice-test.gif" alt="Fennec's voice test: phrases read aloud, a live ranking of speech models, and the four models chosen at the end." width="880">

Which models hear a voice well is hard to guess, so Fennec tests them on
yours. You read short phrases aloud, one at a time. Each phrase you keep goes
to every cloud speech model your key can use, and once they have all
answered, the ranking on the right takes it in: each model's words heard
right (100% minus its word error rate) and, from 10 phrases, a band where it
could still land.

The top 4 are not simply the four best scores. Models that make the same
mistakes add nothing, so Fennec looks for models that between them hear the
most words: the most accurate first, then each time the one that gets right
the most words every model chosen so far missed, one per maker's family.
"Recorded enough?" fills as that top 4 settles, checked by resampling the
phrases. You can stop once 10 phrases are scored, and Fennec tells you when
the top 4 is settled. Results shows every model with its accuracy, speed and
price, the top 4 ticked; the models you keep ticked are the ones your
dictations go to.

The recording is a [scenario](fennec-mac/docs/spec.md#scenarios) run of the
real app: the first phrase at its own pace, the rest six times faster
([full quality](marketing/visuals/fennec-voice-test.mp4)).

## Get it

Fennec is a preview. It needs macOS 26 on Apple silicon and an
[OpenRouter](https://openrouter.ai) key with credit: the cloud speech models
run through it, and so does the language model unless you add a key from its
maker, OpenAI or Anthropic. Fennec is not yet notarized by Apple, so you allow
it once in System Settings › Privacy & Security.
[Install it](fennec-mac/README.md#install) or
[build it](fennec-mac/README.md#build).

The optional server, for reviewing dictations and training from a web page,
needs Docker with Compose 2.23.1 or later:
[run it](fennec-server/README.md#run-it). Training needs a
[Modal](https://modal.com) account with a payment method;
[train from the command line](fennec-trainer/README.md#train-a-model-of-your-voice).

## The repository

| Path | What it is |
| --- | --- |
| [fennec-mac/](fennec-mac/) | The menu bar app: records, transcribes with several models, combines, lets you correct, pastes |
| [fennec-trainer/](fennec-trainer/) | The command-line tool that fine-tunes Whisper or Voxtral with LoRA on Modal, on the dictations Fennec exports |
| [fennec-server/](fennec-server/) | An optional server you run with Docker: review your dictations on its web page and start training on Modal |
| [design/brand/](design/brand/) | Ruby, the mascot |
| [marketing/](marketing/) | The explainer video (draft) and product visuals |
| [planning/roadmap.md](planning/roadmap.md) | What is left to do and known issues, by project |

Each project's README says how to run and test it.
[AGENTS.md](AGENTS.md) says how the projects connect.

Fennec is open source under the [MIT License](LICENSE).
