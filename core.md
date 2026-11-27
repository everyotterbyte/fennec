# Core

Fennec is a dictation app that does everything it can to produce faithful
dictation. It does things that are overkill and unnecessary for most users.
But for the small share of users whom existing apps don't serve well, Fennec
tries to solve their problem.An expanded audience are people who really care about very accurate dictation.

## Who it is for

People with disabilities, speech impairments or heavy accents, for example.
The app is developed in close collaboration with a patient with muscular
dystrophy, which affects the way he speaks. General-purpose dictation apps do
a really bad job for him. Fennec does far better.

## How it gets faithful dictation

1. **Several models transcribe.** Instead of relying on a single model that
   does relatively well, the recorded speech is transcribed by several
   models. They all make different mistakes. Together, they have a better
   chance of capturing what was actually said.
2. **An LLM combines.** Instead of combining the transcriptions
   deterministically, the outputs are fed to an LLM. The reasonable choice is
   a fast, cheap LLM, today Luna or Haiku. The LLM brings the combining
   intelligence: it works out which pieces of the transcriptions fit
   together, are coherent and make sense. Faithful means what the user said,
   not what reads well. The LLM may change a word that every model got wrong,
   but only when it judges the user said it: if all the models heard "fry
   up" and the sentence makes clear the user said "Friday", it writes
   "Friday".
3. **Fine-tuned models learn the voice.** As the user records dictations and
   corrects them, this becomes a dataset for training LoRA adapters for
   open-weight, open-source models. Over time, those fine-tuned models get better and
   better at recognizing the specific characteristics of the user's voice.
   The user's corrected text is the ground truth: it is what gets pasted and
   what the models learn from.

## Setup

1. **OpenRouter key.** The user provides an OpenRouter key with access to the
   speech-to-text models and to the combining LLM.
2. **Test set.** The user records a test set, which is run on all
   speech-to-text models so that the best set of models is chosen for
   transcription. Which models hear which users is very surprising; the best
   way to ensure success is to test. Recording and testing is the default,
   and the user is discouraged from opting out.
3. **Training data (optional).** Users who want to try fine-tuned local
   models are offered to record more data, enough for a first version. This
   is not the default: the best way to train custom models is with
   real-world data.

Later, a paid hosted service will reach the models and train for users who
don't want to manage keys or a CLI.

## Training a custom model

Training never happens in the app. The app hands over dictation data and
receives a trained model. The training itself runs outside the app, in one
of two ways:

- **The CLI.** The app exports dictation data; the CLI trains the adapter
  and merges it, then exports the model to a file that is imported into
  Fennec.
- **A self-hosted server.** The app sends dictation data to a server the
  user runs. In its web interface the user reviews the data and starts
  training, and the app downloads the models it makes. Text corrected there
  goes back to the app, which stays the home of the user's dictations. The
  server keeps the data only for as long as a session takes.
