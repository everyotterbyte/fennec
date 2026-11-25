#!/bin/sh
# Runs a scenario against the debug app; see Scenarios in docs/spec.md.
set -eu
cd "$(dirname "$0")"
scenario=${1:-} audio="" phrases="" speed=1 faults="" mode=replay
[ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
    case $1 in
        --audio) audio=$2; shift 2 ;; --phrases) phrases=$2; shift 2 ;; --speed) speed=$2; shift 2 ;;
        --fault) faults=$2; shift 2 ;; --record) mode=record; shift ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
case $scenario in
    voice-test) test=VoiceTestScenario/testVoiceTest ;;
    dictation) test=DictationScenario/testDictation ;;
    training-speech) test=TrainingSpeechScenario/testTrainingSpeech ;;
    *) echo "Usage: sh Scenarios/run.sh voice-test|dictation|training-speech --audio <folder> [--phrases N] [--speed S] [--fault STATUS=MATCH] [--record]" >&2; exit 2 ;;
esac
[ -n "$audio" ] && [ -d "$audio" ] || { echo "Give the folder of recorded test phrases with --audio: one WAV per phrase, named in test-set order (01-p01.wav …); each recording plays the next." >&2; exit 2; }
key=""
if [ $mode = record ]; then
    key=${OPENROUTER_API_KEY:-}
    [ -n "$key" ] || { echo "Recording calls OpenRouter: set OPENROUTER_API_KEY in the environment." >&2; exit 2; }
fi
run="$PWD/../.build/scenarios/$(date +%Y%m%d-%H%M%S)-$scenario"
mkdir -p "$run"
# Only the newest 10 runs are kept, and any with comments still to act on.
ls -dr "$PWD"/../.build/scenarios/*/ | tail -n +11 | while read -r old; do [ -f "$old/comments.json" ] || rm -rf "$old"; done
sh ../build.sh debug >"$run/build.log" 2>&1 || { echo "The debug build failed; see $run/build.log." >&2; exit 1; }
# The test home holds takes of the speaker's voice and the result bundle a full-screen video: neither is kept.
work=$(mktemp -d)
mkdir -p "$work/home"
trap 'rm -rf "$work"; defaults delete app.fennec.dictation.debug >/dev/null 2>&1 || true' EXIT
# A debug app left by an interrupted run would stop XCUITest launching a fresh one; the installed Fennec is never touched.
pkill -f 'FennecDebug.app/Contents/MacOS/Fennec' || true
defaults delete app.fennec.dictation.debug >/dev/null 2>&1 || true
status=0
TEST_RUNNER_FENNEC_APP="$PWD/../.build/FennecDebug.app" TEST_RUNNER_FENNEC_TEST_HOME="$work/home" TEST_RUNNER_FENNEC_TEST_AUDIO="$audio" \
TEST_RUNNER_FENNEC_PHRASES=$phrases TEST_RUNNER_FENNEC_KEY="$key" TEST_RUNNER_FENNEC_CASSETTE="$PWD/cassettes/$scenario" \
TEST_RUNNER_FENNEC_CASSETTE_MODE=$mode TEST_RUNNER_FENNEC_CASSETTE_SPEED=$speed TEST_RUNNER_FENNEC_CASSETTE_FAULTS="$faults" \
    xcodebuild test -project Scenarios.xcodeproj -scheme Scenarios -destination platform=macOS -only-testing:ScenarioTests/$test \
    -resultBundlePath "$work/result.xcresult" >"$work/xcodebuild.log" 2>&1 || status=$?
# XCUITest logs the start of typed text: no part of a key is kept.
sed -E 's/sk-or-v1-[A-Za-z0-9.]*/sk-or-v1-…/g' "$work/xcodebuild.log" >"$run/xcodebuild.log"
xcrun xcresulttool export attachments --path "$work/result.xcresult" --output-path "$work/attachments" >/dev/null
cp "$work/home/cassette.log" "$run/" 2>/dev/null || true
python3 - "$work/attachments" "$run" "$scenario" "$mode" "$phrases" "$speed" "$faults" <<'EOF'
import json, os, shutil, subprocess, sys
attachments, run, scenario, mode, phrases, speed, faults = sys.argv[1:]
found = [a for test in json.load(open(f"{attachments}/manifest.json")) for a in test["attachments"]]
named = {a["suggestedHumanReadableName"].rsplit("_", 2)[0]: a for a in found}
header, *steps = json.load(open(f"{attachments}/{named['steps']['exportedFileName']}"))
for step in steps:
    shutil.copy(f"{attachments}/{named[step['screenshot'][:-4]]['exportedFileName']}", f"{run}/{step['screenshot']}")
# The recording's attachment time is when it started; crop it to the largest window screenshotted at the screen's pixels per point.
video = next((a for a in found if a["exportedFileName"].endswith(".mp4")), None)
x, y, w, h = header["window"]
# Without a window (no step was screenshotted) there is no video: the whole screen is never kept.
if video and w and h:
    source = f"{attachments}/{video['exportedFileName']}"
    width = int(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width", "-of", "csv=p=0", source]))
    scale = width / header["screen"][0]
    x, y, w, h = (int(v * scale) // 2 * 2 for v in header["window"])
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", source, "-vf", f"crop={w}:{h}:{x}:{y},fps=30", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "23", f"{run}/video.mp4"], check=True)
for step in steps:
    step["offset"] = round(step.pop("time") - video["timestamp"], 2) if video else None
log = open(f"{run}/cassette.log").read().split("\n") if os.path.exists(f"{run}/cassette.log") else []
calls = {kind: sum(line.split(" ")[0].split("-")[0] == kind for line in log) for kind in ["replayed", "recorded", "unmatched", "fault"]}
json.dump({"scenario": scenario, "mode": mode, "phrases": int(phrases) if phrases else None, "speed": float(speed), "faults": faults, "calls": calls,
           "chosen": header.get("chosen"), "steps": steps}, open(f"{run}/steps.json", "w"), indent=2)
print(f"{run}\n{len(steps)} steps, calls {calls}" + (f", chosen: {', '.join(header['chosen']) or 'none'}" if "chosen" in header else ""))
if video and w and h: print(f"Review it: python3 Scenarios/review.py {run}")
if mode == "replay" and calls["unmatched"]: sys.exit(1)
EOF
[ $status -eq 0 ] || { echo "The scenario failed; see $run/xcodebuild.log." >&2; exit $status; }
