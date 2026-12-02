# Fennec

Dictation that does everything it can to write down what you actually said,
for people existing dictation apps serve badly: people with speech
impairments, disabilities or heavy accents, and anyone who cares about very
accurate dictation. Fennec is developed with a speaker with muscular
dystrophy. [core.md](core.md) says what it is for and how it works.

Several speech-to-text models hear every dictation, an LLM combines what they
heard, and your corrections become the data that trains a model of your own
voice.

| Folder | What it is |
| --- | --- |
| [fennec-mac/](fennec-mac/) | The macOS menu bar app: records, transcribes with many models, combines, lets you correct, pastes |
| [fennec-trainer/](fennec-trainer/) | The command that fine-tunes Whisper or Voxtral on the dictations Fennec exports |
| [design/](design/brand/) | Ruby, the mascot |
| [marketing/](marketing/) | The explainer video and product visuals |
| [planning/](planning/roadmap.md) | What is open |

Each project's README has its build and test commands.

Fennec is open source under the [MIT License](LICENSE).
