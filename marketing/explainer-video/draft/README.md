# Fennec explainer: draft render

First draft of the in-app explainer, built from `../storyboard.md` and the in-app
voiceover in `../script.md`. Light mode only, 1920 × 1080, 60 fps, H.264 + AAC,
captions as a selectable `mov_text` track plus `captions.vtt`.

## Files

- `film.html`, `film.js`: the animation. `seek(t)` draws the frame at `t` seconds
  from the cue table, so rendering is deterministic.
- `data.js`: the real content: the two models Setup recommended from the owner's
  voice test, their transcripts of one voice-test phrase, History rows (voice-test
  phrases only) and 50 ms waveform envelopes of two voice-test takes.
- `vo.py`: generates the voiceover with ElevenLabs (text to speech with timestamps)
  and writes `vo.mp3` and `vo-alignment.json`. The key comes from
  `ELEVENLABS_API_KEY` in `~/voice-data/.env` and is never printed or written.
- `conform.py`: turns the alignment into `cues.json` (scene anchors by word) and
  `captions.vtt`. Without an alignment it writes provisional times.
- `sfx.py`: Fennec's own start/stop cues, key clicks, ticks and a soft paste.
- `render.mjs`: headless Chrome frame-by-frame render, muxed by ffmpeg.

## Build

Dependencies stay out of the repo, in `/tmp/fennec-video-build`:

```
mkdir -p /tmp/fennec-video-build && cd /tmp/fennec-video-build && npm init -y && npm install puppeteer-core
cd "Marketing/Explainer Video/draft"
python3 -I vo.py            # once; needs a valid ElevenLabs key
python3 -I conform.py       # cues.json + captions.vtt from vo-alignment.json
python3 -I sfx.py           # /tmp/fennec-video-build/sfx.wav
node render.mjs stills 2,13,27   # PNG stills for checking
node render.mjs movie            # fennec-explainer-draft.mp4
```
