#!/bin/sh
# The owner's self-hosted Mac runs only the owner's own pull requests: one the repository's owner opened from a branch
# of the repository itself. Any workflow, even one a pull request edited, can ask for the Mac, so the Mac decides.
#
# Copy this file out of the repository (a pull request could change the copy in it), make it executable, and add
#     ACTIONS_RUNNER_HOOK_JOB_STARTED=/path/to/runner-guard.sh
# to the runner's .env, then restart the runner. A job it refuses fails before any of its steps run.
set -eu
event=${GITHUB_EVENT_PATH:?}
if [ "${GITHUB_EVENT_NAME:-}" = pull_request ] &&
   [ "$(jq -r '.pull_request.head.repo.full_name' "$event")" = "${GITHUB_REPOSITORY:?}" ] &&
   [ "$(jq -r '.pull_request.user.login' "$event")" = "$(jq -r '.repository.owner.login' "$event")" ]; then
    exit 0
fi
echo "This runner takes only the owner's own pull requests." >&2
exit 1
