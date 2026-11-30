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

# M0: `mix setup` then `mix phx.server` serves the first page with a scratch
# data folder; the database lands there; neither the page nor the built CSS
# names another host; the built CSS carries the theme colors and both fonts.
# (Since M1 a fresh install sends / to /setup, so /setup is that first page.)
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

[ "$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' "$base/")" = "302 $base/setup" ] ||
  fail "/ on a fresh install did not go to /setup"
curl -fsS -o "$scratch/home.html" -w '%{http_code}' "$base/setup" | grep -q '^200$' || fail "/setup did not answer 200"
grep -q 'techat' "$scratch/home.html" || fail "/setup does not name techat"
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

# M1: on its own scratch install, `mix techat.owner` creates the owner with
# one line of output and a second run exits 1; signed out, a signed-in page
# goes to sign-in; a wrong password is refused; signing in works and the page
# answers 200; signing out ends the session; /setup is 404.
m1_data="$scratch/m1-data"
m1_env() { MIX_ENV=dev TECHAT_DATA="$m1_data" "$@"; }
m1_env mix compile >/dev/null
m1_env mix ecto.create --quiet
m1_env mix ecto.migrate --quiet
owner_password="accept-check-password"
printf '%s\n' "$owner_password" |
  m1_env mix techat.owner --name "Accept Owner" --email owner@example.com >"$scratch/owner.out" ||
  fail "mix techat.owner did not create the owner: $(cat "$scratch/owner.out")"
[ "$(wc -l <"$scratch/owner.out" | tr -d ' ')" = "1" ] || fail "mix techat.owner printed more than one line"
grep -q '^Created the owner Accept Owner' "$scratch/owner.out" || fail "mix techat.owner said: $(cat "$scratch/owner.out")"
if printf '%s\n' "$owner_password" |
  m1_env mix techat.owner --name "Second" --email second@example.com >/dev/null 2>&1; then
  fail "a second mix techat.owner did not exit 1"
fi

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m1_data" "$port" "$scratch/m1-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m1-server.log"

jar="$scratch/m1-cookies"
# visit ARGS...: one request with the cookie jar; prints "STATUS REDIRECT_URL".
visit() { curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' -b "$jar" -c "$jar" "$@"; }
# csrf PATH: the CSRF token from a page's meta tag, with the cookie jar.
csrf() { curl -sS -b "$jar" -c "$jar" "$base$1" | sed -n 's/.*name="csrf-token" content="\([^"]*\)".*/\1/p' | head -n 1; }
# sign_in PASSWORD: posts the sign-in form as the owner.
sign_in() {
  visit -X POST --data-urlencode "_csrf_token=$(csrf /sign-in)" \
    --data-urlencode "member[email]=owner@example.com" \
    --data-urlencode "member[password]=$1" "$base/sign-in"
}

[ "$(visit "$base/")" = "302 $base/sign-in" ] || fail "signed out, / did not go to sign-in"
[ "$(sign_in wrong-password-here)" = "302 $base/sign-in" ] || fail "a wrong password was not sent back to sign-in"
[ "$(visit "$base/")" = "302 $base/sign-in" ] || fail "a wrong password signed in"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in"
# Since M2 a signed-in member lands in a room: general on a new install.
[ "$(visit "$base/")" = "302 $base/rooms/general" ] || fail "signed in, / did not land in general"
[ "$(visit "$base/profile")" = "200 " ] || fail "signed in, /profile did not answer 200"
[ "$(visit -X POST --data-urlencode "_csrf_token=$(csrf /profile)" --data "_method=delete" "$base/sign-out")" = "302 $base/sign-in" ] ||
  fail "sign out did not go to sign-in"
[ "$(visit "$base/")" = "302 $base/sign-in" ] || fail "after sign out, / did not go to sign-in"
[ "$(visit "$base/setup" | cut -d' ' -f1)" = "404" ] || fail "/setup did not answer 404 after setup"
stop_app

# M2: on its own scratch install with an owner, signed in with curl:
# /rooms/general answers 200 and is not stored; a room that does not exist
# answers 404; signed out, a room goes to sign-in.
m2_data="$scratch/m2-data"
m2_env() { MIX_ENV=dev TECHAT_DATA="$m2_data" "$@"; }
m2_env mix ecto.create --quiet
m2_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m2_env mix techat.owner --name "Room Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M2 checks"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m2_data" "$port" "$scratch/m2-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m2-server.log"

jar="$scratch/m2-signed-out"
[ "$(visit "$base/rooms/general")" = "302 $base/sign-in" ] || fail "signed out, a room did not go to sign-in"
jar="$scratch/m2-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M2 checks"
[ "$(visit "$base/rooms/general")" = "200 " ] || fail "/rooms/general did not answer 200"
curl -sS -D - -o "$scratch/general.html" -b "$jar" "$base/rooms/general" | tr -d '\r' |
  grep -qi '^cache-control: no-store' || fail "/rooms/general may be stored"
grep -q 'id="composer"' "$scratch/general.html" || fail "/rooms/general has no composer"
[ "$(visit "$base/rooms/no-such-room" | cut -d' ' -f1)" = "404" ] || fail "a missing room did not answer 404"
stop_app

# M4: on its own scratch install with an owner, signed in with curl:
# /threads answers 200 and is not stored; a thread URL for a message that
# does not exist answers 404, and so does one that is not a number.
m4_data="$scratch/m4-data"
m4_env() { MIX_ENV=dev TECHAT_DATA="$m4_data" "$@"; }
m4_env mix ecto.create --quiet
m4_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m4_env mix techat.owner --name "Thread Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M4 checks"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m4_data" "$port" "$scratch/m4-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m4-server.log"

jar="$scratch/m4-signed-out"
[ "$(visit "$base/threads")" = "302 $base/sign-in" ] || fail "signed out, /threads did not go to sign-in"
jar="$scratch/m4-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M4 checks"
[ "$(visit "$base/threads")" = "200 " ] || fail "/threads did not answer 200"
curl -sS -D - -o "$scratch/threads.html" -b "$jar" "$base/threads" | tr -d '\r' |
  grep -qi '^cache-control: no-store' || fail "/threads may be stored"
grep -q 'id="threads-link"' "$scratch/threads.html" || fail "the sidebar has no Threads link"
[ "$(visit "$base/rooms/general/threads/999999" | cut -d' ' -f1)" = "404" ] ||
  fail "a thread for a message that does not exist did not answer 404"
[ "$(visit "$base/rooms/general/threads/not-a-number" | cut -d' ' -f1)" = "404" ] ||
  fail "a thread URL that is not a number did not answer 404"
stop_app

# M3: on its own scratch install with an owner, signed in with curl:
# /mentions answers 200 and is not stored; signed out it goes to sign-in.
m3_data="$scratch/m3-data"
m3_env() { MIX_ENV=dev TECHAT_DATA="$m3_data" "$@"; }
m3_env mix ecto.create --quiet
m3_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m3_env mix techat.owner --name "Mention Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M3 checks"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m3_data" "$port" "$scratch/m3-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m3-server.log"

jar="$scratch/m3-signed-out"
[ "$(visit "$base/mentions")" = "302 $base/sign-in" ] || fail "signed out, /mentions did not go to sign-in"
jar="$scratch/m3-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M3 checks"
[ "$(visit "$base/mentions")" = "200 " ] || fail "/mentions did not answer 200"
curl -sS -D - -o "$scratch/mentions.html" -b "$jar" "$base/mentions" | tr -d '\r' |
  grep -qi '^cache-control: no-store' || fail "/mentions may be stored"
grep -q 'id="no-mentions"' "$scratch/mentions.html" || fail "/mentions does not show its empty state"
stop_app

# M5: on its own scratch install with an owner, signed in with curl: an
# upload id that does not exist answers 404, as do a photo id, an id that is
# not a number and ids with a sign, a decimal, a leading zero or a space;
# the pending uploads folder is inside TECHAT_DATA; signed out, the same request serves no file
# (redirect or 404); no file was stored under an uploads/ folder outside
# the scratch data folders.
m5_data="$scratch/m5-data"
m5_env() { MIX_ENV=dev TECHAT_DATA="$m5_data" "$@"; }
m5_env mix ecto.create --quiet
m5_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m5_env mix techat.owner --name "Upload Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M5 checks"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m5_data" "$port" "$scratch/m5-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m5-server.log"

jar="$scratch/m5-signed-out"
case "$(visit "$base/uploads/999999" | cut -d' ' -f1)" in
  302 | 404) ;;
  *) fail "signed out, /uploads/999999 did not answer 302 or 404" ;;
esac
jar="$scratch/m5-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M5 checks"
[ "$(visit "$base/uploads/999999" | cut -d' ' -f1)" = "404" ] || fail "a missing upload did not answer 404"
[ "$(visit "$base/uploads/not-a-number" | cut -d' ' -f1)" = "404" ] || fail "an upload id that is not a number did not answer 404"
for odd in %2B1 1.0 01 %201; do
  [ "$(visit "$base/uploads/$odd" | cut -d' ' -f1)" = "404" ] || fail "/uploads/$odd did not answer 404"
done
[ -d "$m5_data/tmp" ] || fail "the server did not make its pending uploads folder in TECHAT_DATA"
[ "$(visit "$base/photos/999999" | cut -d' ' -f1)" = "404" ] || fail "a missing photo did not answer 404"
curl -sS -o "$scratch/m5-general.html" -b "$jar" "$base/rooms/general"
grep -q 'id="attach-button"' "$scratch/m5-general.html" || fail "/rooms/general has no attach button"
stop_app

stray="$(find . \( -path ./deps -o -path ./_build \) -prune -o -type f -path '*/uploads/*' -newer "$marker" -print |
  grep -E '/[0-9a-f]{32}(-[0-9a-f]+\.tmp)?$' || true)"
[ -z "$stray" ] || fail "a file was stored under uploads/ outside TECHAT_DATA: $stray"

# M11: on its own scratch install with an owner and one message, signed in
# with curl: /search?q=hello answers 200 and marks the word, a lone quote
# answers 200 (not 500) and says what to type, search needs sign-in, and
# `mix techat.search.rebuild` exits 0, says how many it indexed, and leaves
# search finding the same message.
m11_data="$scratch/m11-data"
m11_env() { MIX_ENV=dev TECHAT_DATA="$m11_data" "$@"; }
m11_env mix ecto.create --quiet
m11_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m11_env mix techat.owner --name "Search Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M11 checks"
m11_env mix run -e '
  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Member, Scope}
  scope = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  {:ok, room} = Chat.get_room(scope, "general")
  {:ok, _} = Chat.create_message(scope, room, %{"body" => "hello from the **search** check"})
' >/dev/null 2>&1 || fail "could not post the message for the M11 checks"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m11_data" "$port" "$scratch/m11-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m11-server.log"

jar="$scratch/m11-signed-out"
[ "$(visit "$base/search?q=hello")" = "302 $base/sign-in" ] || fail "signed out, /search did not go to sign-in"
jar="$scratch/m11-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M11 checks"
[ "$(visit "$base/search?q=hello")" = "200 " ] || fail "/search?q=hello did not answer 200"
curl -sS -b "$jar" -o "$scratch/search.html" "$base/search?q=hello"
grep -q '<mark>hello</mark>' "$scratch/search.html" || fail "/search?q=hello did not mark the word"
[ "$(visit "$base/search?q=%22")" = "200 " ] || fail "/search?q=%22 (a lone quote) did not answer 200"
curl -sS -b "$jar" "$base/search?q=%22" | grep -q 'Type a word or a phrase' ||
  fail "a lone quote was not told what to type"
[ "$(visit "$base/search?q=hello+OR+*+NEAR(a)+body:x")" = "200 " ] || fail "search syntax in the query did not answer 200"
curl -sS -D - -o /dev/null -b "$jar" "$base/search?q=hello" | tr -d '\r' |
  grep -qi '^cache-control: no-store' || fail "/search may be stored"

m11_env mix techat.search.rebuild >"$scratch/rebuild.out" || fail "mix techat.search.rebuild did not exit 0"
[ "$(cat "$scratch/rebuild.out")" = "Indexed 1 message." ] ||
  fail "mix techat.search.rebuild said: $(cat "$scratch/rebuild.out")"
curl -sS -b "$jar" "$base/search?q=hello" | grep -q '<mark>hello</mark>' ||
  fail "after a rebuild, /search?q=hello did not find the message"
stop_app

# M6: post and read through the API with an agent token; ask and answer a
#     question; a missing token or a token for another room is refused.
# M7: the MCP endpoint lists its tools to a client with a valid token.
# M8: a work request goes from queued to finished through the connector API.
# M9: go vet and go test in connector/; the built connector takes a queued
#     request to finished with a harmless test command.

echo "accept: ok"
