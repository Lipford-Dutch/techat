#!/usr/bin/env bash
# Says in an issue that the weekly build of the image failed: opens one, or
# adds a comment when the last one is still open, so that a build that stays red
# does not open one a week. .github/workflows/docker.yml runs it.
#
#   RUN_URL   the run's address
#   SAID      the end of its log, or nothing
#   GH_TOKEN, GH_REPO   for `gh`
set -euo pipefail

title="The weekly image build failed"
body="The weekly build of the image from source failed: $RUN_URL

"
# Indented, the log is shown as it is, whatever is in it.
if [ -n "${SAID:-}" ]; then
  body+="The end of its log:

$(printf '%s\n' "$SAID" | sed 's/^/    /')"
else
  body+="Its log is there."
fi

# Only an issue this workflow opened, not anyone's with the same title.
number="$(gh issue list --state open --author app/github-actions --limit 100 \
  --json number,title --jq "map(select(.title == \"$title\"))[0].number // empty")"

if [ -n "$number" ]; then
  gh issue comment "$number" --body "$body"
else
  gh issue create --title "$title" --body "$body"
fi
