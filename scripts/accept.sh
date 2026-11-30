#!/usr/bin/env bash
# The acceptance for this repo. Worker, reviewer and CI run this exact script.
# Bash 3.2 compatible (macOS): no associative arrays, no mapfile, no GNU-only
# flags. Live checks are added by the milestone that makes them true.
set -eu

cd "$(dirname "$0")/.."

# Use the toolchain pinned in mise.toml when mise is installed but not active.
if ! command -v mix >/dev/null 2>&1 && command -v mise >/dev/null 2>&1; then
  exec mise exec -- bash "$0" "$@"
fi

scratch="$(mktemp -d)"
app_pid=""
trap 'stop_app; rm -rf "$scratch"' EXIT

# --- helpers later milestones reuse -----------------------------------------

# Prints a free TCP port on 127.0.0.1.
free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# start_app DATA_DIR PORT LOG: builds nothing; starts the dev server in the
# background with its own data folder and port, and sets app_pid.
start_app() {
  set -m # own process group, so stop_app also stops the asset watchers
  TECHAT_DATA="$1" PORT="$2" MIX_ENV=dev mix phx.server >"$3" 2>&1 &
  app_pid=$!
  set +m
}

# wait_for_http URL SECONDS LOG: waits until URL answers 2xx; fails with the
# server log if it does not within SECONDS or the server exits.
wait_for_http() {
  waited=0
  while ! curl -fsS -o /dev/null "$1" 2>/dev/null; do
    if [ -n "$app_pid" ] && ! kill -0 "$app_pid" 2>/dev/null; then
      echo "accept: the server exited before $1 answered" >&2
      cat "$3" >&2
      return 1
    fi
    if [ "$waited" -ge "$2" ]; then
      echo "accept: $1 did not answer within $2s" >&2
      cat "$3" >&2
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# stop_app: stops the server started by start_app, if any.
stop_app() {
  if [ -z "$app_pid" ]; then return 0; fi
  kill -TERM -- "-$app_pid" 2>/dev/null || kill -TERM "$app_pid" 2>/dev/null || true
  tries=0
  while kill -0 "$app_pid" 2>/dev/null && [ "$tries" -lt 20 ]; do
    sleep 0.5
    tries=$((tries + 1))
  done
  kill -KILL -- "-$app_pid" 2>/dev/null || kill -KILL "$app_pid" 2>/dev/null || true
  wait "$app_pid" 2>/dev/null || true
  app_pid=""
}

# fail MESSAGE: prints the message and exits non-zero (the trap cleans up).
fail() {
  echo "accept: FAIL: $1" >&2
  exit 1
}

# outside_urls: reads text on stdin and prints any http(s) URL that is not the
# app itself. The SVG namespace is allowed by name: it is not a fetch.
outside_urls() {
  grep -Eo 'https?://[^"'"'"' <>)]+' |
    grep -Ev '^https?://(127\.0\.0\.1|localhost)(:[0-9]+)?(/|$)' |
    grep -Ev '^http://www\.w3\.org/2000/svg' || true
}

# --- gate --------------------------------------------------------------------

# Isolate everything that could touch real user data.
export MIX_ENV=test TECHAT_DATA="$scratch/data"
mkdir -p "$TECHAT_DATA"

echo "== gate"
mix deps.get --only test
mix format --check-formatted
mix compile --warnings-as-errors
mix test

echo "== live checks"

# M0: `mix setup` then `mix phx.server` serves the home page with a scratch
# data folder; the database lands there; neither the page nor the built CSS
# names another host; the built CSS carries the theme colors and both fonts.
live_data="$scratch/live-data"
marker="$scratch/started"
touch "$marker"
(export MIX_ENV=dev TECHAT_DATA="$live_data" && mix setup)
port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$live_data" "$port" "$scratch/server.log"
wait_for_http "$base/healthz" 120 "$scratch/server.log"

[ "$(curl -fsS "$base/healthz")" = "ok" ] || fail "/healthz did not answer ok"
[ -f "$live_data/techat.db" ] || fail "no database in TECHAT_DATA"
stray="$(find . \( -path ./deps -o -path ./_build \) -prune -o -name '*.db' -newer "$marker" -print)"
[ -z "$stray" ] || fail "a database was created outside TECHAT_DATA: $stray"

curl -fsS -o "$scratch/home.html" -w '%{http_code}' "$base/" | grep -q '^200$' || fail "/ did not answer 200"
grep -q 'techat' "$scratch/home.html" || fail "/ does not name techat"
curl -fsS -o "$scratch/app.css" "$base/assets/css/app.css" || fail "the built CSS was not served"

# CSS comments (licence banners) are not fetches, so drop them before looking.
found="$( (cat "$scratch/home.html"; perl -0pe 's{/\*.*?\*/}{}gs' "$scratch/app.css") | outside_urls)"
[ -z "$found" ] || fail "the page or its CSS names another host: $found"

for want in '#a33b17' '#f08a5d' '#3a5f8f' '#faf9f7' '#18171a' 'Source Sans 3' 'JetBrains Mono' \
  '/fonts/source-sans-3/SourceSans3VF-Upright.woff2' '/fonts/jetbrains-mono/JetBrainsMono-Regular.woff2'; do
  grep -qi -- "$want" "$scratch/app.css" || fail "the built CSS lacks $want"
done
for font in source-sans-3/SourceSans3VF-Upright.woff2 jetbrains-mono/JetBrainsMono-Regular.woff2; do
  curl -fsS -o /dev/null "$base/fonts/$font" || fail "/fonts/$font was not served"
done
stop_app

# M1: an unauthenticated request to a room is redirected to sign-in.
# M6: post and read through the API with an agent token; ask and answer a
#     question; a missing token or a token for another room is refused.
# M7: the MCP endpoint lists its tools to a client with a valid token.
# M8: a work request goes from queued to finished through the connector API.
# M9: go vet and go test in connector/; the built connector takes a queued
#     request to finished with a harmless test command.

echo "accept: ok"
