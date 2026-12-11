#!/bin/sh
# Runs a scenario against the debug app; see Scenarios in docs/spec.md.
set -eu
cd "$(dirname "$0")"
scenario=${1:-} audio="" phrases="" speed=1 faults="" mode=replay trainer=fake
[ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
    case $1 in
        --audio) audio=$2; shift 2 ;; --phrases) phrases=$2; shift 2 ;; --speed) speed=$2; shift 2 ;;
        --fault) faults=$2; shift 2 ;; --record) mode=record; shift ;; --real-trainer) trainer=real; shift ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
case $scenario in
    voice-test) test=VoiceTestScenario/testVoiceTest ;;
    dictation) test=DictationScenario/testDictation ;;
    training-speech) test=TrainingSpeechScenario/testTrainingSpeech ;;
    train) test=TrainScenario/testTrain ;;
    languages) test=LanguagesScenario/testLanguages ;;
    *) echo "Usage: sh Scenarios/run.sh voice-test|dictation|training-speech|languages --audio <folder> [--phrases N] [--speed S] [--fault STATUS=MATCH] [--record]
       sh Scenarios/run.sh train [--real-trainer]   (FENNEC_SERVER_KEY set; fennec-server's Docker setup running)" >&2; exit 2 ;;
esac
server=${FENNEC_SERVER_URL:-http://127.0.0.1:3211} serverkey=${FENNEC_SERVER_KEY:-}
if [ "$scenario" = train ]; then
    # The server's own setup: its Docker containers, its key, and .env naming the fake trainer (or a real one).
    [ -n "$serverkey" ] || { echo "Set FENNEC_SERVER_KEY to the key of fennec-server's running setup (docker compose run --rm init key)." >&2; exit 2; }
    curl -sf "$server/api/v1/health" >/dev/null || { echo "No Fennec server at $server: start fennec-server's Docker setup (its README)." >&2; exit 2; }
    trainer_url=$(sed -n 's/^FENNEC_TRAINER_URL=//p' ../../fennec-server/.env 2>/dev/null)
    case "$trainer,$trainer_url" in
        fake,http://host.docker.internal:8787|real,https://*) ;;
        *) echo "fennec-server/.env must name the fake trainer (http://host.docker.internal:8787), or with --real-trainer a real one (https://…); see its README." >&2; exit 2 ;;
    esac
    # A session left by an earlier run is deleted first: a server holds one session at a time.
    curl -sf -X DELETE -H "Authorization: Bearer $serverkey" "$server/api/v1/session" >/dev/null || true
elif [ -z "$audio" ] || [ ! -d "$audio" ]; then
    echo "Give the folder of recorded test phrases with --audio: one WAV per phrase, named in test-set order (01-p01.wav …); each recording plays the next." >&2; exit 2
fi
# The dictation scenario's synthetic context; its marker must reach one request and nothing stored.
marker=scenario-context-7q4 context=""
[ "$scenario" = dictation ] && context='{"app":"Mail","window":"Re: Thursday ('$marker')","before_cursor":"Hello Dr. Okafor,\n\n"}'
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
pids=""
trap 'for pid in $pids; do kill $pid 2>/dev/null || true; done; pkill -f "fennec-server/scripts/(scenario-web|fake-trainer).ts" || true; [ "$scenario" = train ] && { docker compose --project-directory ../../fennec-server unpause store >/dev/null 2>&1 || true; }; rm -rf "$work"; defaults delete app.fennec.dictation.debug >/dev/null 2>&1 || true' EXIT
# A debug app left by an interrupted run would stop XCUITest launching a fresh one; the installed Fennec is never touched.
pkill -f 'FennecDebug.app/Contents/MacOS/Fennec' || true
pkill -f 'fennec-server/scripts/(scenario-web|fake-trainer).ts' || true
defaults delete app.fennec.dictation.debug >/dev/null 2>&1 || true
sync="" webpid=""
if [ "$scenario" = train ]; then
    # The synthetic dictations, recorded as the app records them.
    ../.build/FennecDebug.app/Contents/MacOS/Fennec --seed-dictations "$work/home" >"$run/seed.log" 2>&1 || { echo "Seeding the dictations failed; see $run/seed.log." >&2; exit 1; }
    sync="$work/sync"; mkdir -p "$sync"
    if [ $trainer = fake ]; then
        secret=$(sed -n 's/^FENNEC_TRAINER_SECRET=//p' ../../fennec-server/.env)
        FAKE_TRAINER_SECRET=$secret node ../../fennec-server/scripts/fake-trainer.ts >"$run/fake-trainer.log" 2>&1 & pids="$pids $!"
        until curl -sf -H "Authorization: Bearer $secret" http://127.0.0.1:8787/v1/health >/dev/null; do sleep 0.2; done
        # Its download links must name this Mac: Fennec refuses any other http address.
        curl -sf -X POST -H "Authorization: Bearer $secret" http://127.0.0.1:8787/v1/_control -d '{"stepMs": 250, "steps": 24, "publicUrl": "http://127.0.0.1:8787/"}' >/dev/null
    fi
    # Part-way through sending, the server's file store stops (paused) until Fennec has been killed: Fennec must
    # carry on where it stopped when it is launched again.
    (
        for _ in $(seq 1200); do
            arrived=$(curl -s -H "Authorization: Bearer $serverkey" "$server/api/v1/session" | python3 -c 'import json, sys; s = json.load(sys.stdin); print(s["takes"]["arrived"] if s.get("state") == "open" else 0)' 2>/dev/null || echo 0)
            [ "${arrived:-0}" -ge 10 ] && break; sleep 0.1
        done
        docker compose --project-directory ../../fennec-server pause store >/dev/null 2>&1 && touch "$sync/store-stopped"
        for _ in $(seq 600); do pgrep -f FennecDebug.app/Contents/MacOS/Fennec >/dev/null || break; sleep 0.5; done
        docker compose --project-directory ../../fennec-server unpause store >/dev/null 2>&1; rm -f "$sync/store-stopped"
    ) & pids="$pids $!"
    (cd ../../fennec-server && FENNEC_TRAINER=$trainer FENNEC_KEY=$serverkey exec node scripts/scenario-web.ts "$sync" "$run") >"$run/web.log" 2>&1 & webpid=$!; pids="$pids $!"
fi
status=0
TEST_RUNNER_FENNEC_SERVER_URL=$server TEST_RUNNER_FENNEC_SERVER_KEY=$serverkey TEST_RUNNER_FENNEC_SYNC=$sync TEST_RUNNER_FENNEC_TRAINER=$trainer \
TEST_RUNNER_FENNEC_PAGE_LINKS=${sync:+$sync/page-link} TEST_RUNNER_FENNEC_APP="$PWD/../.build/FennecDebug.app" TEST_RUNNER_FENNEC_TEST_HOME="$work/home" TEST_RUNNER_FENNEC_TEST_AUDIO="$audio" \
TEST_RUNNER_FENNEC_PHRASES=$phrases TEST_RUNNER_FENNEC_KEY="$key" TEST_RUNNER_FENNEC_TEST_CONTEXT="$context" TEST_RUNNER_FENNEC_CASSETTE="$PWD/cassettes/$scenario" \
TEST_RUNNER_FENNEC_CASSETTE_MODE=$mode TEST_RUNNER_FENNEC_CASSETTE_SPEED=$speed TEST_RUNNER_FENNEC_CASSETTE_FAULTS="$faults" \
    xcodebuild test -project Scenarios.xcodeproj -scheme Scenarios -destination platform=macOS -only-testing:ScenarioTests/$test \
    -resultBundlePath "$work/result.xcresult" >"$work/xcodebuild.log" 2>&1 || status=$?
# XCUITest logs the start of typed text: no part of a key is kept.
sed -E 's/sk-or-v1-[A-Za-z0-9.]*/sk-or-v1-…/g; s/fk_[A-Za-z0-9_-]*/fk_…/g' "$work/xcodebuild.log" >"$run/xcodebuild.log"
xcrun xcresulttool export attachments --path "$work/result.xcresult" --output-path "$work/attachments" >/dev/null
cp "$work/home/cassette.log" "$run/" 2>/dev/null || true
# The web half's last step (the session deleting) comes once Fennec finished.
[ -n "$webpid" ] && [ $status -eq 0 ] && { i=0; while kill -0 "$webpid" 2>/dev/null && [ $i -lt 300 ]; do sleep 1; i=$((i + 1)); done; }
python3 - "$work/attachments" "$run" "$scenario" "$mode" "$phrases" "$speed" "$faults" "$work/home" "$marker" <<'EOF'
import json, os, shutil, sqlite3, subprocess, sys
attachments, run, scenario, mode, phrases, speed, faults, home, marker = sys.argv[1:]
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
# The train scenario's web half (Playwright) left its own screenshots: one journey, in the order it happened.
if os.path.exists(f"{run}/web-steps.json"):
    steps = sorted(steps + json.load(open(f"{run}/web-steps.json")), key=lambda s: s["time"])
    for n, step in enumerate(steps, 1):
        os.rename(f"{run}/{step['screenshot']}", f"{run}/.{n:02d}.png")
    for n, step in enumerate(steps, 1):
        step["screenshot"] = f"{n:02d}-{step['name']}.png"
        os.rename(f"{run}/.{n:02d}.png", f"{run}/{step['screenshot']}")
    os.remove(f"{run}/web-steps.json")
for step in steps:
    step["offset"] = round(step.pop("time") - video["timestamp"], 2) if video else None
log = open(f"{run}/cassette.log").read().split("\n") if os.path.exists(f"{run}/cassette.log") else []
calls = {kind: sum(line.split(" ")[0].split("-")[0] == kind for line in log) for kind in ["replayed", "recorded", "unmatched", "fault"]}
calls["with_context"] = sum(line.endswith(" context") for line in log)
# The context is sent once, by Try again with context, and its marker is in no table of the store.
leaks = []
if scenario == "dictation":
    db = sqlite3.connect(f"{home}/fennec.db")
    for (table,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'").fetchall():
        columns = [c[1] for c in db.execute(f"PRAGMA table_info({table})")]
        if any(db.execute(f"SELECT 1 FROM {table} WHERE " + " OR ".join(f"CAST({c} AS TEXT) LIKE ?" for c in columns), [f"%{marker}%"] * len(columns)).fetchall()): leaks.append(table)
    if leaks: print(f"The synthetic context is stored in: {', '.join(leaks)}", file=sys.stderr)
    if calls["with_context"] != 1: print(f"{calls['with_context']} requests carried the context; Try again with context sends it once.", file=sys.stderr)
# What Train left in Fennec's store: counts only, never text.
store = None
if scenario == "train":
    db = sqlite3.connect(f"{home}/fennec.db")
    one = lambda sql: db.execute(sql).fetchone()[0]
    store = {"dictations": one("SELECT COUNT(*) FROM recordings"), "finals_from_the_web": one("SELECT COUNT(*) FROM finals WHERE text_version IS NOT NULL"),
             "reviewed_versions": one("SELECT COUNT(*) FROM reviewed_versions"), "left_out": one("SELECT COUNT(*) FROM recordings WHERE use = 'left_out'"),
             "to_check": dict(db.execute("SELECT to_check, COUNT(*) FROM recordings WHERE to_check IS NOT NULL GROUP BY 1").fetchall()),
             "changes": dict(db.execute("SELECT kind || ' ' || state || (CASE WHEN confirmed THEN '' ELSE ' unconfirmed' END), COUNT(*) FROM server_changes GROUP BY 1").fetchall()),
             "models": dict(db.execute("SELECT state || (CASE WHEN confirmed THEN '' ELSE ' unconfirmed' END), COUNT(*) FROM server_models GROUP BY 1").fetchall()),
             "uploads_left": one("SELECT COUNT(*) FROM server_takes")}
json.dump({"scenario": scenario, "mode": mode, "server": {k: header[k] for k in ("killed_at", "sent") if k in header}, "store": store, "phrases": int(phrases) if phrases else None, "speed": float(speed), "faults": faults, "calls": calls,
           "chosen": header.get("chosen"), "steps": steps}, open(f"{run}/steps.json", "w"), indent=2)
if store: print(f"store: {json.dumps(store)}")
print(f"{run}\n{len(steps)} steps, calls {calls}" + (f", chosen: {', '.join(header['chosen']) or 'none'}" if "chosen" in header else ""))
if video and w and h: print(f"Review it: python3 Scenarios/review.py {run}")
if mode == "replay" and calls["unmatched"]: sys.exit(1)
if scenario == "dictation" and (leaks or calls["with_context"] != 1): sys.exit(1)
EOF
[ $status -eq 0 ] || { echo "The scenario failed; see $run/xcodebuild.log." >&2; exit $status; }
