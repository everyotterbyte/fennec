#!/bin/sh
# Claude Code PostToolUse hook: lint the Swift or Python file an agent just edited, so
# findings surface before CI. Reads the tool call as JSON on stdin; exit 2
# feeds the findings back to the agent.
root=$(cd "${CLAUDE_PROJECT_DIR:-$(dirname "$0")/../..}" 2>/dev/null && pwd -P) || exit 0 # resolved, so symlinked spellings match
path=$(python3 -c 'import json, os, sys; p = json.load(sys.stdin).get("tool_input", {}).get("file_path", ""); print(os.path.realpath(p) if p else "")' 2>/dev/null)
case "$path" in
  "$root"/fennec-mac/*.swift) command -v swiftlint >/dev/null || exit 0; cd "$root/fennec-mac" && swiftlint lint --strict --quiet "$path" 1>&2 || exit 2 ;;
  "$root"/fennec-trainer/*.py) command -v uv >/dev/null || exit 0; cd "$root/fennec-trainer" && uv run --quiet ruff check "$path" 1>&2 || exit 2 ;;
esac
