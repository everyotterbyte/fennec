# Spec: Fine-tuning (Python)

Status: **built, for review**

## Goal

Adapt a speech model to one speaker with their own corrected dictations from
Fennec, measure the gain against the same base run the same way, and package
the result for the app.

## User stories

1. As a speaker, I want to train a model of my voice from my latest Fennec export with one command, on a rented GPU that costs only while it runs.
2. As a speaker, I want the result scored on dictations it never trained on, so I know whether it actually hears me better.
3. As a speaker, I want each adapter kept with a record of exactly what produced it, never overwritten.
4. As a speaker, I want to measure speed and memory before committing hours to a run.

## What it trains

All bases run through Hugging Face `transformers` + `peft` on a rented NVIDIA GPU ([Where it runs](#where-it-runs-modal)). Each is downloaded into the Modal volume's `models/hf/<base>/` with its revision in `REVISION`, written last so an interrupted download resumes. Every base has a Fennec runtime: Whisper through whisper.cpp, Voxtral through transcribe.cpp.

| Base (`fennec-train <base>`) | Hugging Face repo, license, size | Family | Trainable (rank 32) |
|---|---|---|---|
| `whisper-large-v3-turbo` | `openai/whisper-large-v3-turbo`, MIT, 1.6 GB | encoder-decoder | 27.9M |
| `whisper-large-v3` | `openai/whisper-large-v3`, MIT, 3.1 GB | encoder-decoder | 57.7M |
| `voxtral-mini-3b` | `mistralai/Voxtral-Mini-3B-2507`, Apache-2.0, 9.4 GB | audio encoder + language model | 77.7M |

LoRA rank 32, alpha 64, dropout 0.05, on the attention and feed-forward layers: `q_proj`, `k_proj`, `v_proj`, `out_proj`, `fc1`, `fc2` of the Whisper-style audio encoder and decoder, plus `o_proj`, `gate_proj`, `up_proj`, `down_proj` of Voxtral's language model.

## Data

- **Export:** `fennec-train <base> <export-folder>` reads a Fennec
  training export ([its format](../../fennec-mac/docs/spec.md#dictations-out))
  where it is. Each export holds every dictation approved for training, so the
  latest export is the whole dataset. The whole export is validated first:
  format, unique IDs, nonempty corrected text and safe paths to readable PCM
  WAVs. Each dictation and each say-it-again clip is a take, with its corrected
  (or inserted) text as the reference and its processed audio (the same audio
  models hear in the app), converted to 16 kHz mono. A say-it-again clip with
  nothing inserted has no text to learn from and is not a take. Digital silence
  (every sample zero: a disconnected mic) and takes without processed audio are
  skipped and counted.
- **Split:** every take goes to training, dev (10%) or held-out (10%) by a hash
  of its normalized text, so identical words always land in the same slice and
  a re-import or a new export never moves an earlier take. Dev picks the
  epoch; held-out only reports the result. A run without takes in all three
  slices is refused: import more dictations.
- **Near-duplicates:** a training take whose normalized text is 0.8 or more
  similar to any dev or held-out text is left out of training and counted
  under `skipped.near_dev_or_heldout`, so neither slice is scored on words the
  adapter learned.

## Training

- Base weights in bfloat16; LoRA weights in float32; AdamW, learning rate 1e-4.
- Whisper learns the reference text after its prefix tokens (English, transcribe, no timestamps). Voxtral sees its own transcription request (the same prompt used at inference, language forced to English) followed by the reference text and `</s>`; the loss covers the text and end token only.
- Whisper's training windows must be at most 30 seconds; longer training
  takes are split ([Long dictations](#long-dictations)). Dev and held-out takes
  are never split: scoring keeps long audio whole.
- Updates over 4 takes, computed one take at a time with gradient accumulation, with gradient checkpointing.
- Dev and held-out are scored on the base before training (greedy decoding,
  English forced; Whisper keeps audio over 30 seconds whole with native
  long-form generation). Dev is scored again after each epoch; the adapter is
  saved whenever dev WER improves on the best so far, and held-out is scored
  for that adapter. Training stops after 2 epochs without improvement or
  after 8. If no epoch beats the base, no adapter is saved and
  the manifest says so.
On a Modal A100 80 GB, Voxtral Mini takes 0.8 s per take, about 2 minutes per epoch for 159 takes, and 11.5 GB. Whisper turbo takes 0.36 s per example, about 1.3 minutes per epoch for 226 examples, and 2.4 GB.

## Long dictations

Each Whisper training take over 30 seconds is cut into pieces of at most 30
seconds in the Modal container, before the base model loads (`fennec_trainer/align.py`):

1. **Align.** The corrected text is force-aligned to the processed audio with
   `facebook/wav2vec2-base-960h` (Apache-2.0, 378 MB, pinned revision,
   downloaded once into the volume's `models/hf/`): the words are known, so the aligner
   only finds when each one was said. Words with digits or spoken symbols
   (`10:30`, `€5`, `&`) are aligned as a wildcard; punctuation alone stays with
   the word before it.
2. **Find safe cuts.** A cut may fall only between two words that are both
   aligned as letters with a mean probability of at least 0.2 and both
   contain speech, where the gap between them holds a stretch of at least 0.3
   seconds no louder than 20 dB below the take's speech level (its
   90th-percentile frame). The aligner marks letters as short spikes, so a
   word's sound can run past its last letter: that stretch, not the whole gap,
   must be quiet. The cut is its middle.
3. **Cut.** From the start, each piece ends at the latest safe cut within 30
   seconds. If there is none, the take is left out of training and counted
   under `skipped.long_unsplittable`, never guessed.

The pieces must cover the whole audio contiguously and their texts must join
back into the complete reference, word for word; otherwise the run stops.
The export is unchanged. The manifest records every piece (`pieces`, keyed by
dictation ID, with start/end seconds and text).

Checked on 44 real exported dictations over 30 seconds (37.5 minutes,
longest 161 seconds): 40 split, keeping 34.6
minutes, in 59 cuts. Whisper large-v3-turbo then transcribed every piece on its
own; at each cut, moving the boundary one or two words either way never gave
fewer errors (45 cuts clearly right, 14 where its own mistakes couldn't tell).
Looser settings (probability 0.1 or 0, silence 15 dB) split two or three
more dictations but put one or two cuts a word off.

## Command and storage

`fennec-train <base> <export-folder> --name NAME [--trial-steps N]`

trains an adapter, prints its dev and held-out scores beside the base model's, and packages it for Fennec ([Export for Fennec](#export-for-fennec)), printing the package's path. If no epoch beats the base, nothing is packaged.

`--trial-steps N` runs N updates, prints seconds per example, minutes per epoch and GPU memory, and saves and packages nothing.

Everything lives in `FENNEC_TRAINER_HOME`, default `~/fennec-trainer`. An adapter lives in `finetunes/<base>/<name>/`, e.g. `finetunes/voxtral-mini-3b/v1/`: the peft adapter files and `manifest.json` (base repo and revision; the export's path and manifest SHA256; the dictation IDs trained on (not long ones left out), dev and held-out; skips; long-dictation pieces; example counts and audio minutes; settings; dev WER per epoch; held-out WER of the base and the adapter; best epoch; times). Adapters are never overwritten.

Running the same command again resumes after any interruption: an adapter already here, trained on the same export, is not trained again, only packaged (a name trained on another export is refused: pick a new name); a run that finished on Modal is downloaded, then packaged; an existing package is refused, since packages are never overwritten. The name is checked before anything touches the disk or Modal.

## Where it runs (Modal)

Training runs only on a Modal A100 80 GB (`fennec_trainer/gpu.py`; one-time `uvx modal setup`, billed per second), so the Mac needs no GPU libraries:

1. The export is read and the takes are split on the Mac; nothing is uploaded if that fails.
2. The 16 kHz audio of the training, dev and held-out takes and a `takes.json` (the slices, the export's identity, the skips) go to `data/<base>-<name>/` on the Modal volume `fennec-trainer`. The volume also caches base models and the aligner between runs.
3. Training runs in a single-use container (it exits when the run returns, so an idle GPU is never billed) with the package versions `uv.lock` pins; its progress lines stream to the terminal. The adapter folder is committed to the volume's `models/finetunes/` and downloaded into `finetunes/` (through a `.partial` folder, so an interrupted download never looks like an adapter).

The job is detached: if the terminal closes it keeps running, and running the same command again downloads the finished result (or says it is still running).

## Export for Fennec

For `whisper-large-v3` and `whisper-large-v3-turbo`, packaging writes `fennec/<base>-<name>.fennecmodel/`, the package Fennec imports ([its format](../../fennec-mac/docs/spec.md#fine-tuned-models-in)). whisper.cpp can't load adapters, so the merge happens in the file: the full-precision whisper.cpp base the app's catalog downloads is fetched once into `whispercpp/` from `ggerganov/whisper.cpp` at the app's pinned revision and checked against its pinned SHA256 on every export, then copied, and each LoRA-trained weight becomes W + (alpha / r) · B · A in float16. The vocabulary, mel filters and every other tensor stay the base file's. Only plain LoRA is accepted (no DoRA, rsLoRA or per-layer ranks); an existing package is never overwritten; the copy is built in a `.partial` folder and renamed when complete. The manifest lists the file's size and SHA256 and the export it was trained on; `heldout_wer` is left empty, since the held-out score in the adapter's manifest is the checkpoint's, not the merged file's.

For `voxtral-mini-3b`, packaging merges the adapter on Modal into
the exact pinned Hugging Face base, including both the audio encoder and text
decoder. A CPU container with 32 GiB RAM performs the merge and converts it
with transcribe.cpp v0.4.1 (commit `4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b`),
then quantizes the complete model to Q4_K_M. This keeps full-checkpoint memory
off the Mac. Fennec runs the merged `model.gguf` natively with Metal; it needs
neither Python nor a local server. The package records adapter SHA256, base and
converter revisions and quantization; the downloaded file is size/hash checked
before the staging folder becomes a package. Finished remote exports can be
fetched again after a lost connection, but local exports are never overwritten.

## Acceptance criteria

- [x] Take selection skips silent and unprocessed takes.
- [x] The split puts identical texts in the same slice, keeps near-duplicates of dev and held-out texts out of training, and refuses a run without takes in every slice before anything loads.
- [x] A trial run on Modal reports speed and memory without saving (Whisper turbo on the 2026-11-03 export, 2026-11-24).
- [x] Packaging a Whisper adapter adds each adapter update to the matching whisper.cpp tensor and leaves the rest unchanged (synthetic file and adapter in tests), and refuses a base file that doesn't match its pinned SHA256.
- [x] Training reads and splits the export before uploading, uploads only the selected takes, and fetches a finished run again after a dropped connection (offline tests with a fake volume). The training function itself ran end to end on Whisper tiny with the Mac's GPU standing in.
- [x] The one command packages after training, but not after a trial or a run where no epoch beat the base; run again, it packages an adapter already here without training or uploading, refuses a name trained on another export, and refuses an existing package (offline tests with a fake volume).
- [x] Voxtral's training target matches its own output tokens (checked on dev takes: no leading space, ends with `</s>`).
- [x] Long dictations are cut only in pauses between well-aligned words, keep every word and every sample, and a take with no safe cut is left out (synthetic aligner output in tests).
- [ ] A full run on dictations split this way, scored on its held-out slice.
