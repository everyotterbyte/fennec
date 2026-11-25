#!/usr/bin/env python3
"""Generate the voiceover: ElevenLabs Eleven v4 through OpenRouter's speech endpoint,
then word timestamps from ElevenLabs Scribe v2 (also through OpenRouter) on the
generated audio, since the speech endpoint returns audio bytes only.

Reads OPENROUTER_API_KEY from ~/voice-data/.env into memory only; the key is never
printed or written. Writes vo.mp3 and vo-alignment.json next to this script.
Usage: python3 -I vo.py [--voice george] [--model elevenlabs/eleven-v4]
"""
import argparse, base64, json, os, pathlib, sys, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
SCRIPT = HERE.parent / "script.md"


def narration():
    """The in-app version: lines 1–11 of script.md, minus the 'In the app:' label."""
    lines = SCRIPT.read_text().splitlines()[:11]
    return "\n".join(line.replace("In the app: ", "") for line in lines).strip()


def api_key():
    for line in pathlib.Path(os.path.expanduser("~/voice-data/.env")).read_text().splitlines():
        if line.strip().startswith("OPENROUTER_API_KEY"):
            return line.split("=", 1)[1].strip().strip("\"'")
    sys.exit("OPENROUTER_API_KEY is not in ~/voice-data/.env")


def post(path, body):
    request = urllib.request.Request("https://openrouter.ai/api/v1" + path, data=json.dumps(body).encode(), method="POST")
    request.add_header("Authorization", "Bearer " + api_key())
    request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, timeout=600) as response:
            return response.read(), response.headers.get("Content-Type", "")
    except urllib.error.HTTPError as error:
        sys.exit(f"OpenRouter HTTP {error.code}: {error.read().decode()[:600]}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--voice", default="george")
    parser.add_argument("--model", default="elevenlabs/eleven-v4")
    parser.add_argument("--skip-speech", action="store_true", help="reuse vo.mp3, only redo the timestamps")
    args = parser.parse_args()
    text = narration()
    if not args.skip_speech:
        audio, kind = post("/audio/speech", {"model": args.model, "input": text, "voice": args.voice, "response_format": "mp3"})
        if not kind.startswith("audio/"):
            sys.exit("Unexpected response: " + audio[:300].decode(errors="replace"))
        (HERE / "vo.mp3").write_bytes(audio)
        print(f"vo.mp3: {len(audio)} bytes from {args.model}, voice {args.voice}")
    audio = (HERE / "vo.mp3").read_bytes()
    raw, _ = post("/audio/transcriptions", {"model": "elevenlabs/scribe-v2", "input_audio": {"data": base64.b64encode(audio).decode(), "format": "mp3"},
                                            "language": "en", "response_format": "verbose_json", "timestamp_granularities": ["word"]})
    result = json.loads(raw)
    words = [w for w in result.get("words", []) if w.get("type", "word") == "word"]
    if not words:
        sys.exit("Scribe returned no word timestamps: " + raw[:300].decode(errors="replace"))
    (HERE / "vo-alignment.json").write_text(json.dumps({"text": text, "voice": args.voice, "model": args.model, "timestamps": "elevenlabs/scribe-v2 verbose_json via OpenRouter",
                                                        "transcript": result.get("text", ""), "words": [{"word": w["word"], "start": w["start"], "end": w["end"]} for w in words]}, indent=1))
    duration = words[-1]["end"]
    print(f"vo-alignment.json: {len(words)} words, last word ends at {duration:.2f} s, about {len(text.split()) / duration * 60:.0f} words per minute")


if __name__ == "__main__":
    main()
