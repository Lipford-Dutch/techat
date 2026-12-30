#!/usr/bin/env bash
# The real-browser check: starts the app on a free port with a scratch data
# folder and drives Chromium through scripts/browser_check.py, which makes
# the people, rooms and agent it needs through the pages and the API.
# LiveView tests run no JavaScript; this runs all of it. Separate from
# scripts/accept.sh, which needs no browser.
#
# Needs uv (uvx, which fetches Playwright and axe-core) and Python 3. Uses the browser named by CHROMIUM, else
# /usr/bin/chromium when it exists (not in CI), else Playwright's own
# download (`uvx --with playwright==VERSION python -m playwright install
# chromium`).
# BROWSER=webkit runs the same checks in Playwright's WebKit (the engine of
# Safari, iPhones and the macOS desktop app; install it once with
# `... python -m playwright install webkit`); a check the engine cannot run
# says "skip" and why. The default, and CI, is Chromium.
# On a failure the screenshots stay in the folder it prints
# (BROWSER_CHECK_SCREENSHOTS names one, as CI does); everything else it
# made is removed. `--only TEXT` stops after the check whose name
# has TEXT in it; `--only TEXT --repeat N` runs that check N times in a row.
#
# Self-tests, which must make the check fail on its first page:
#   BROWSER_CHECK_INJECT_OUTSIDE_REQUEST=1  the page requests another host
#   BROWSER_CHECK_INJECT_CONSOLE_ERROR=1    the page logs a console error
set -eu

cd "$(dirname "$0")/.."

# Use the toolchain pinned in mise.toml when mise is installed but not active.
if ! command -v mix >/dev/null 2>&1 && command -v mise >/dev/null 2>&1; then
  exec mise exec -- bash "$0" "$@"
fi

# The one place Playwright's version is pinned (the Browser workflow reads it).
PLAYWRIGHT_VERSION=1.65.2
# axe-core (accessibility), from a Python package that carries the script.
AXE_VERSION=0.1.10

scratch="$(mktemp -d "${TMPDIR:-/tmp}/techat-browser.XXXXXX")"
shots="${BROWSER_CHECK_SCREENSHOTS:-$scratch/screenshots}"
app_pid=""
status=1
cleanup() {
  local code=$?
  stop_app
  if [ "$status" = 0 ] || [ "$shots" != "$scratch/screenshots" ] || [ ! -d "$shots" ]; then
    rm -rf "$scratch"
  else
    find "$scratch" -mindepth 1 -maxdepth 1 ! -name screenshots -exec rm -rf {} +
  fi
  if [ "$status" != 0 ] && [ -d "$shots" ]; then echo "browser-check: screenshots in $shots" >&2; fi
  # The bash of macOS ends with 0 when a variable is not set and there is a
  # trap, so only a run whose checks passed (status) has passed.
  [ "$status" = 0 ] || [ "$code" -ne 0 ] || code=1
  exit "$code"
}
trap cleanup EXIT

prog=browser-check
. scripts/app-helpers.sh

# A system Chromium outside CI; in CI, Playwright's own (the workflow installs it).
if [ -z "${CHROMIUM:-}" ] && [ -z "${CI:-}" ] && [ -x /usr/bin/chromium ]; then CHROMIUM=/usr/bin/chromium; fi
export CHROMIUM="${CHROMIUM:-}"

# BROWSER often names a desktop's own browser (xdg-open, firefox): anything
# but webkit runs Chromium, saying so when it named something else.
engine=chromium
case "${BROWSER:-}" in
  webkit) engine=webkit ;;
  "" | chromium) ;;
  *) echo "browser-check: BROWSER=$BROWSER is not an engine this check drives (chromium or webkit); using chromium" >&2 ;;
esac

data="$scratch/data"
mkdir -p "$data"
export MIX_ENV=dev TECHAT_DATA="$data"

# Everything the dev server needs, from a clean clone: dependencies, the
# code, Tailwind and esbuild with the built assets, and the scratch database.
# Their output goes to a log, shown only when a step fails.
build() {
  if ! "$@" >>"$scratch/build.log" 2>&1; then
    echo "browser-check: \`$*\` failed; its log ends:" >&2
    tail -n 60 "$scratch/build.log" >&2
    exit 1
  fi
}
echo "browser-check: fetching and building (MIX_ENV=dev)"
build mix deps.get
build mix compile
build mix assets.setup
build mix assets.build
build mix ecto.create --quiet
build mix ecto.migrate --quiet

# Lets the dev server send notifications to the check's stand-in push
# service on loopback (config/dev.exs; nothing else reads it).
export TECHAT_BROWSER_CHECK_PUSH=1

# A small limit, so the oversize check sends a small file.
export TECHAT_MAX_UPLOAD_MB=1

port="$(free_port)"
start_app "$data" "$port" "$scratch/server.log"
wait_for_http "http://127.0.0.1:$port/healthz" 120 "$scratch/server.log"

if uvx --with "playwright==$PLAYWRIGHT_VERSION" --with "axe-playwright-python==$AXE_VERSION" \
  python scripts/browser_check.py \
  --base "http://localhost:$port" --scratch "$scratch" --shots "$shots" --engine "$engine" "$@"; then
  status=0
else
  echo "browser-check: the server's log ends:" >&2
  tail -n 40 "$scratch/server.log" >&2
  exit 1
fi
