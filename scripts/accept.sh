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
connector_pid=""
trap 'stop_connector; stop_app; rm -rf "$scratch"' EXIT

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

# stop_connector: stops a connector started by a live check, if any.
stop_connector() {
  if [ -z "$connector_pid" ]; then return 0; fi
  kill -TERM "$connector_pid" 2>/dev/null || true
  wait "$connector_pid" 2>/dev/null || true
  connector_pid=""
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

# M12: the Docker image is built with the Erlang and Elixir mise.toml pins.
# The Dockerfile states them once, as ARGs; this fails when they drift.
mise_erlang="$(sed -n 's/^erlang *= *"\(.*\)"$/\1/p' mise.toml)"
mise_elixir="$(sed -n 's/^elixir *= *"\(.*\)"$/\1/p' mise.toml)"
docker_erlang="$(sed -n 's/^ARG OTP_VERSION=//p' Dockerfile)"
docker_elixir="$(sed -n 's/^ARG ELIXIR_VERSION=//p' Dockerfile)"
[ -n "$mise_erlang" ] && [ "$docker_erlang" = "$mise_erlang" ] ||
  fail "the Dockerfile's OTP_VERSION ($docker_erlang) is not mise.toml's erlang ($mise_erlang)"
[ -n "$mise_elixir" ] && [ "$docker_elixir-otp-${mise_erlang%%.*}" = "$mise_elixir" ] ||
  fail "the Dockerfile's ELIXIR_VERSION ($docker_elixir) on OTP ${mise_erlang%%.*} is not mise.toml's elixir ($mise_elixir)"
mix deps.get --only test
mix format --check-formatted
mix compile --warnings-as-errors
mix test

# The connector (M9) is Go, pinned in mise.toml: formatted, vetted, tested,
# and built as one static file for Linux and macOS on amd64 and arm64.
echo "== connector gate"
command -v go >/dev/null 2>&1 || fail "go is not installed; run mise install (mise.toml pins it)"
(
  cd connector
  unformatted="$(gofmt -l .)"
  [ -z "$unformatted" ] || fail "gofmt would change: $unformatted"
  go vet ./...
  go test ./...
  for target in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64; do
    CGO_ENABLED=0 GOOS="${target%/*}" GOARCH="${target#*/}" \
      go build -trimpath -o "$scratch/bin/techat-connector-${target%/*}-${target#*/}" .
  done
)
connector_bin="$scratch/bin/techat-connector-$(go env GOOS)-$(go env GOARCH)"
"$connector_bin" version | grep -q '^techat-connector ' || fail "the built connector does not run here"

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

# M6: on its own scratch install: an owner, a second person (by invite), a
# room each, and an agent made with `mix techat.agent add` (its token is the
# only output and is stored nowhere in plain form). With curl and the
# token: list rooms, post, read the message back; ask the owner, see it
# waiting, answer it as the owner through the context, and see it answered
# with the text. Then the refusals: no token, a wrong token and a revoked
# token answer 401, a room the agent is not in 404, malformed input a JSON
# 400 or 413 (never HTML, even from the dev server), and the token is not in
# the server's log.
m6_data="$scratch/m6-data"
m6_env() { MIX_ENV=dev TECHAT_DATA="$m6_data" "$@"; }
m6_env mix ecto.create --quiet
m6_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m6_env mix techat.owner --name "Agent Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M6 checks"
m6_env mix run -e '
  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Invites, Member, Scope}
  owner = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  {:ok, _invite, link} = Invites.create_invite(owner)
  {:ok, lee} = Invites.accept_invite(link, %{"name" => "Lee", "email" => "lee@example.com", "password" => "a long enough password"})
  {:ok, _} = Chat.create_room(owner, %{"name" => "Agents at work", "kind" => "open"})
  {:ok, _} = Chat.create_room(Scope.for_member(lee), %{"name" => "Elsewhere", "kind" => "open"})
' >/dev/null 2>&1 || fail "could not make the second person and rooms for the M6 checks"

m6_env mix techat.agent add --owner owner@example.com --name "Accept Agent" >"$scratch/agent.out" ||
  fail "mix techat.agent add failed: $(cat "$scratch/agent.out")"
[ "$(wc -l <"$scratch/agent.out" | tr -d ' ')" = "1" ] || fail "mix techat.agent add printed more than one line"
token="$(cat "$scratch/agent.out")"
case "$token" in
  tca_*) ;;
  *) fail "mix techat.agent add did not print a token" ;;
esac
[ "${#token}" = "47" ] || fail "the agent token is not 47 characters"
secret="${token#tca_}"
m6_env mix techat.agent add --owner owner@example.com --name "Revoked Agent" >"$scratch/agent2.out" ||
  fail "mix techat.agent add failed for the second agent"
revoked_token="$(cat "$scratch/agent2.out")"
m6_env mix run -e '
  alias Techat.Repo
  alias Techat.Accounts.{Agents, Member, Scope}
  owner = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  agent = Repo.get_by!(Member, name: "Accept Agent", kind: "agent")
  {:ok, _} = Agents.add_to_room(owner, agent.id, Repo.get_by!(Techat.Chat.Room, slug: "general").id)
  {:ok, _} = Agents.add_to_room(owner, agent.id, Repo.get_by!(Techat.Chat.Room, slug: "agents-at-work").id)
' >/dev/null 2>&1 || fail "could not add the agent to rooms for the M6 checks"
revoked_id="$(m6_env mix techat.agent list | awk -F '\t' '$2 == "Revoked Agent" { print $1 }')"
[ -n "$revoked_id" ] || fail "mix techat.agent list did not list the second agent"
m6_env mix techat.agent revoke "$revoked_id" >/dev/null || fail "mix techat.agent revoke failed"
for file in "$m6_data"/techat.db*; do
  if grep -qF -- "$secret" "$file"; then fail "the agent token is stored in plain form in $file"; fi
done

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m6_data" "$port" "$scratch/m6-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m6-server.log"

# api ARGS...: one request with the agent's token; the body goes to
# $scratch/api.json and the status is printed.
api() { curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $token" "$@"; }
# json_field KEY: a top-level field of $scratch/api.json (nested with dots).
json_field() {
  python3 -c 'import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    v = v[int(k)] if isinstance(v, list) else v[k]
print(v)' "$scratch/api.json" "$1"
}
# is_json_error STATUS: the last response had that status and the API's error shape.
is_json_error() {
  python3 -c 'import json, sys
e = json.load(open(sys.argv[1]))["error"]
assert isinstance(e["code"], str) and isinstance(e["message"], str)' "$scratch/api.json" 2>/dev/null
}

[ "$(api "$base/api/rooms")" = "200" ] || fail "GET /api/rooms did not answer 200"
grep -q '"slug":"agents-at-work"' "$scratch/api.json" || fail "GET /api/rooms did not list the agent's room"
grep -q '"slug":"elsewhere"' "$scratch/api.json" && fail "GET /api/rooms listed a room the agent is not in"

[ "$(api -H 'Content-Type: application/json' -d '{"body": "Build is green, @Agent Owner.", "work_label": "accept"}' \
  "$base/api/rooms/agents-at-work/messages")" = "201" ] || fail "posting through the API did not answer 201"
posted_id="$(json_field id)"
[ "$(api "$base/api/rooms/agents-at-work/messages")" = "200" ] || fail "reading the room through the API did not answer 200"
[ "$(json_field messages.0.id)" = "$posted_id" ] ||
  fail "the posted message did not read back"
grep -q '"body":"Build is green, @Agent Owner."' "$scratch/api.json" || fail "the message did not read back as typed"
grep -q '"owner":"Agent Owner"' "$scratch/api.json" || fail "the message did not say whose agent posted it"

[ "$(api -H 'Content-Type: application/json' -d '{"body": "Ship the release?"}' \
  "$base/api/rooms/agents-at-work/questions")" = "201" ] || fail "asking through the API did not answer 201"
question_id="$(json_field id)"
question_message="$(json_field message_id)"
[ "$(api "$base/api/questions/$question_id")" = "200" ] || fail "checking the question did not answer 200"
[ "$(json_field status)" = "waiting" ] || fail "a new question was not waiting"
QUESTION_MESSAGE="$question_message" m6_env mix run -e '
  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Member, Scope}
  owner = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  {:ok, room} = Chat.get_room(owner, "agents-at-work")
  {:ok, _} = Chat.create_message(owner, room, %{"body" => "Yes, ship it.", "parent_id" => System.fetch_env!("QUESTION_MESSAGE")})
' >/dev/null 2>&1 || fail "the owner could not answer the question"
[ "$(api "$base/api/questions/$question_id?wait=5")" = "200" ] || fail "checking the answered question did not answer 200"
[ "$(json_field status)" = "answered" ] || fail "the answered question was not answered: $(cat "$scratch/api.json")"
[ "$(json_field answer.body)" = "Yes, ship it." ] || fail "the answer's text did not come back"

[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' "$base/api/rooms")" = "401" ] && is_json_error ||
  fail "no token was not a JSON 401"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer tca_$(printf '%043d' 0)" "$base/api/rooms")" = "401" ] &&
  is_json_error || fail "a wrong token was not a JSON 401"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $revoked_token" "$base/api/rooms")" = "401" ] &&
  is_json_error || fail "a revoked token was not a JSON 401"
[ "$(api "$base/api/rooms/elsewhere/messages")" = "404" ] && is_json_error ||
  fail "a room the agent is not in was not a JSON 404"
[ "$(api -H 'Content-Type: application/json' -d '{"body": "x"}' "$base/api/rooms/elsewhere/messages")" = "404" ] &&
  is_json_error || fail "posting to a room the agent is not in was not a JSON 404"
[ "$(api -H 'Content-Type: application/json' -H 'Accept: text/html' -d '{"body": ' "$base/api/rooms/general/messages")" = "400" ] &&
  is_json_error || fail "invalid JSON was not a JSON 400 from the dev server"
case "$(api "$base/api/rooms/%ZZ/messages")" in
  400 | 404) is_json_error || fail "a path that does not decode was not a JSON error" ;;
  *) fail "a path that does not decode was not a JSON 400 or 404" ;;
esac
[ "$(api "$base/api/rooms?q=%C3%28")" = "400" ] && is_json_error ||
  fail "invalid UTF-8 in the query was not a JSON 400 from the dev server"
[ "$(api "$base/api/messages/not-a-number/thread")" = "404" ] && is_json_error ||
  fail "an id that is not a number was not a JSON 404"
python3 -c 'import sys; sys.stdout.write("{\"body\": \"" + "x" * 66000 + "\"}")' >"$scratch/big.json"
[ "$(api -H 'Content-Type: application/json' --data-binary "@$scratch/big.json" "$base/api/rooms/general/messages")" = "413" ] &&
  is_json_error || fail "a body over 64 KB was not a JSON 413"
stop_app
grep -qF -- "$secret" "$scratch/m6-server.log" && fail "the agent token reached the server log"

# M7: on its own scratch install with an owner and an agent in general:
# curl speaks MCP to POST /mcp with the agent's token, as a client would:
# initialize (answered with a protocol version), the initialized
# notification (202), then tools/list, which names all eight tools (M8
# added check_mentions); the same
# request without a token is a JSON 401; a foreign Origin is a 403; GET is a
# 405; and the token is not in the server's log.
m7_data="$scratch/m7-data"
m7_env() { MIX_ENV=dev TECHAT_DATA="$m7_data" "$@"; }
m7_env mix ecto.create --quiet
m7_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m7_env mix techat.owner --name "MCP Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M7 checks"
m7_env mix techat.agent add --owner owner@example.com --name "MCP Agent" >"$scratch/m7-agent.out" ||
  fail "mix techat.agent add failed for the M7 checks"
mcp_token="$(cat "$scratch/m7-agent.out")"
m7_env mix run -e '
  alias Techat.Repo
  alias Techat.Accounts.{Agents, Member, Scope}
  owner = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  agent = Repo.get_by!(Member, name: "MCP Agent", kind: "agent")
  {:ok, _} = Agents.add_to_room(owner, agent.id, Repo.get_by!(Techat.Chat.Room, slug: "general").id)
' >/dev/null 2>&1 || fail "could not add the agent to general for the M7 checks"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m7_data" "$port" "$scratch/m7-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m7-server.log"

# mcp BODY [CURL ARGS...]: one JSON-RPC message to /mcp; the response goes to
# $scratch/mcp.json and the status is printed.
mcp() {
  body="$1"
  shift
  curl -sS -o "$scratch/mcp.json" -w '%{http_code}' -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' -d "$body" "$@" "$base/mcp"
}
auth="Authorization: Bearer $mcp_token"

[ "$(mcp '{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "accept", "version": "1"}}}' -H "$auth")" = "200" ] ||
  fail "initialize did not answer 200: $(cat "$scratch/mcp.json")"
grep -q '"protocolVersion":"2025-11-25"' "$scratch/mcp.json" || fail "initialize did not answer the protocol version"
[ "$(mcp '{"jsonrpc": "2.0", "method": "notifications/initialized"}' -H "$auth" -H 'MCP-Protocol-Version: 2025-11-25')" = "202" ] ||
  fail "the initialized notification did not answer 202"
[ "$(mcp '{"jsonrpc": "2.0", "id": 2, "method": "tools/list"}' -H "$auth" -H 'MCP-Protocol-Version: 2025-11-25')" = "200" ] ||
  fail "tools/list did not answer 200"
tools="$(python3 -c 'import json, sys
print(" ".join(t["name"] for t in json.load(open(sys.argv[1]))["result"]["tools"]))' "$scratch/mcp.json")"
[ "$tools" = "list_rooms read_room read_thread post_message ask_question check_answer search check_mentions" ] ||
  fail "tools/list did not name the eight tools: $tools"
[ "$(mcp '{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}' -H 'MCP-Protocol-Version: 2025-11-25')" = "401" ] &&
  grep -q '"code":"unauthorized"' "$scratch/mcp.json" || fail "tools/list without a token was not a JSON 401"
[ "$(mcp '{"jsonrpc": "2.0", "id": 4, "method": "tools/list"}' -H "$auth" -H 'Origin: https://evil.example')" = "403" ] ||
  fail "a foreign Origin was not refused"
[ "$(curl -sS -o /dev/null -w '%{http_code}' -H "$auth" "$base/mcp")" = "405" ] || fail "GET /mcp did not answer 405"
stop_app
grep -qF -- "${mcp_token#tca_}" "$scratch/m7-server.log" && fail "the agent token reached the server log"

# M8 fixtures, for this block and the connector's (M9), each run against a
# scratch install with mix run while the app's logging is silenced, so
# standard output carries only the value asked for.
#
# m8_connector_token DATA EMAIL: prints a new connector token for that person.
m8_connector_token() {
  m8_out="$(mktemp "$scratch/m8-out.XXXXXX")"
  MIX_ENV=dev TECHAT_DATA="$1" M8_EMAIL="$2" M8_OUT="$m8_out" mix run --no-start -e '
    Logger.configure(level: :none)
    {:ok, _} = Application.ensure_all_started(:techat)
    alias Techat.Repo
    alias Techat.Accounts.{Member, Scope}
    person = Repo.get_by!(Member, email: System.fetch_env!("M8_EMAIL"), kind: "person")
    {:ok, _c, token} = Techat.Work.add_connector(Scope.for_member(person), %{"name" => "Accept connector"})
    File.write!(System.fetch_env!("M8_OUT"), token)
  ' >/dev/null 2>&1 || {
    rm -f "$m8_out"
    return 1
  }
  cat "$m8_out"
  rm -f "$m8_out"
}

# m8_queue_work DATA ROOM_SLUG AGENT TEXT: as the install's owner, makes the
# open room and the owner's agent of that name if missing, puts the agent in
# the room, posts TEXT there and asks the agent to start work on it through
# the context; prints the work request's id.
m8_queue_work() {
  m8_out="$(mktemp "$scratch/m8-out.XXXXXX")"
  MIX_ENV=dev TECHAT_DATA="$1" M8_ROOM="$2" M8_AGENT="$3" M8_TEXT="$4" M8_OUT="$m8_out" mix run --no-start -e '
    Logger.configure(level: :none)
    {:ok, _} = Application.ensure_all_started(:techat)
    import Ecto.Query
    alias Techat.{Chat, Repo, Work}
    alias Techat.Accounts.{Agents, Member, Scope}
    owner = Repo.one!(from(m in Member, where: m.role == "owner" and m.kind == "person", limit: 1))
    scope = Scope.for_member(owner)
    slug = System.fetch_env!("M8_ROOM")
    room =
      case Chat.get_room(scope, slug) do
        {:ok, room} -> room
        _ -> {:ok, room} = Chat.create_room(scope, %{"name" => slug, "kind" => "open"}); room
      end
    ^slug = room.slug
    name = System.fetch_env!("M8_AGENT")
    agent =
      Repo.get_by(Member, name: name, kind: "agent", owner_id: owner.id) ||
        elem(Agents.add_agent(scope, %{"name" => name}), 1)
    {:ok, _} = Agents.add_to_room(scope, agent.id, room.id)
    {:ok, message} = Chat.create_message(scope, room, %{"body" => System.fetch_env!("M8_TEXT")})
    {:ok, request} = Work.ask_to_start(scope, message.id, agent.id)
    File.write!(System.fetch_env!("M8_OUT"), Integer.to_string(request.id))
  ' >/dev/null 2>&1 || {
    rm -f "$m8_out"
    return 1
  }
  cat "$m8_out"
  rm -f "$m8_out"
}

# M8: on its own scratch install with an owner, an agent in a room and a
# connector token: a work request queued through the context is taken with
# curl (with its claim), reported started, read, reported finished with exit
# status 0 and reads finished; a second take answers 204; request 0 answers
# 401 without a token and 404 with one; an agent token on the connector
# route answers 401; the connector token is not in the server's log.
m8_data="$scratch/m8-data"
m8_env() { MIX_ENV=dev TECHAT_DATA="$m8_data" "$@"; }
m8_env mix ecto.create --quiet
m8_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m8_env mix techat.owner --name "Work Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M8 checks"
work_id="$(m8_queue_work "$m8_data" work-room "Accept Agent" "Accept check: run the tests")" ||
  fail "m8_queue_work could not queue a work request"
case "$work_id" in
  '' | *[!0-9]*) fail "m8_queue_work did not print a request id: $work_id" ;;
esac
ctoken="$(m8_connector_token "$m8_data" owner@example.com)" || fail "m8_connector_token could not make a token"
case "$ctoken" in
  tcc_*) [ "${#ctoken}" = "47" ] || fail "the connector token is not 47 characters" ;;
  *) fail "m8_connector_token did not print a connector token" ;;
esac
m8_env mix techat.agent add --owner owner@example.com --name "Token Agent" >"$scratch/m8-agent.out" ||
  fail "mix techat.agent add failed for the M8 checks"
m8_agent_token="$(cat "$scratch/m8-agent.out")"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m8_data" "$port" "$scratch/m8-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m8-server.log"

# connector ARGS...: one request with the connector token; the body goes to
# $scratch/api.json and the status is printed.
connector() { curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $ctoken" "$@"; }

[ "$(connector "$base/api/connector/work?wait=0")" = "200" ] || fail "taking the request did not answer 200"
[ "$(json_field id)" = "$work_id" ] || fail "the take did not hand out the queued request"
[ "$(json_field status)" = "queued" ] || fail "a taken request was not queued"
[ "$(json_field handed_out)" = "True" ] || fail "a taken request was not handed out"
[ "$(json_field scope.slug)" = "work-room" ] || fail "the request's scope is not its room"
json_field text | grep -q '^Accept check: run the tests$' || fail "the request's text is not the message"
claim="$(json_field claim)"
[ -n "$claim" ] || fail "the take carried no claim"
[ "$(connector -H 'Content-Type: application/json' -d "{\"claim\": \"$claim\"}" "$base/api/connector/work/$work_id/started")" = "200" ] ||
  fail "reporting started did not answer 200: $(cat "$scratch/api.json")"
[ "$(json_field status)" = "started" ] || fail "the request was not started"
[ "$(connector "$base/api/connector/work/$work_id")" = "200" ] || fail "reading the request did not answer 200"
[ "$(json_field status)" = "started" ] || fail "the request did not read started"
grep -q '"claim"' "$scratch/api.json" && fail "reading the request sent its claim"
[ "$(connector -H 'Content-Type: application/json' -d "{\"claim\": \"$claim\", \"exit_status\": 0}" "$base/api/connector/work/$work_id/finished")" = "200" ] ||
  fail "reporting finished did not answer 200: $(cat "$scratch/api.json")"
[ "$(connector "$base/api/connector/work/$work_id")" = "200" ] && [ "$(json_field status)" = "finished" ] ||
  fail "the request did not read finished"
[ "$(json_field exit_status)" = "0" ] || fail "the request's exit status is not 0"
[ "$(connector "$base/api/connector/work?wait=0")" = "204" ] || fail "a second take did not answer 204"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' "$base/api/connector/work/0")" = "401" ] ||
  fail "request 0 without a token did not answer 401"
[ "$(connector "$base/api/connector/work/0")" = "404" ] || fail "request 0 with the token did not answer 404"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $m8_agent_token" "$base/api/connector/work?wait=0")" = "401" ] ||
  fail "an agent token on the connector route did not answer 401"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $ctoken" "$base/api/rooms")" = "401" ] ||
  fail "a connector token on an agent route did not answer 401"
# M10, on the M8 install's server (nothing here reads what M8 made):
# /manifest.webmanifest is valid JSON naming the three icons, each of which
# is served; /sw.js answers 200 as JavaScript and is not cached; signed out,
# the notifications page goes to sign-in; the push keys were made on the
# first start, readable by their owner only.
curl -fsS -o "$scratch/manifest.json" "$base/manifest.webmanifest" || fail "/manifest.webmanifest was not served"
icons="$(python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))
assert m["name"] == "techat" and m["display"] == "standalone" and m["start_url"] == "/"
print(" ".join(i["src"] for i in m["icons"]))
' "$scratch/manifest.json")" || fail "/manifest.webmanifest is not the app's manifest as JSON"
for icon in /images/icon-192.png /images/icon.png /images/icon-maskable.png; do
  case " $icons " in
    *" $icon "*) ;;
    *) fail "the manifest does not name $icon" ;;
  esac
  [ "$(curl -sS -o /dev/null -w '%{http_code}' "$base$icon")" = "200" ] || fail "$icon was not served"
done
[ "$(curl -sS -o /dev/null -w '%{http_code}' "$base/sw.js")" = "200" ] || fail "/sw.js did not answer 200"
curl -sS -D - -o /dev/null "$base/sw.js" | tr -d '\r' |
  grep -qi '^content-type: text/javascript' || fail "/sw.js is not served as JavaScript"
curl -sS -D - -o /dev/null "$base/sw.js" | tr -d '\r' |
  grep -qi '^cache-control: no-cache' || fail "/sw.js may be cached"
jar="$scratch/m10-signed-out"
[ "$(visit "$base/settings/notifications")" = "302 $base/sign-in" ] ||
  fail "signed out, the notifications page did not go to sign-in"
[ "$(ls -l "$m8_data/push_keys.json" | cut -c1-10)" = "-rw-------" ] ||
  fail "the push keys are not readable by their owner only"
stop_app
grep -qF -- "${ctoken#tcc_}" "$scratch/m8-server.log" && fail "the connector token reached the server log"

# M10: `mix techat.push.keys` prints the public key, and neither the
# server's log nor the task's output holds the private half.
m8_env mix techat.push.keys >"$scratch/m10-key.out" 2>/dev/null || fail "mix techat.push.keys failed"
grep -Eq '^[A-Za-z0-9_-]{87}$' "$scratch/m10-key.out" || fail "mix techat.push.keys did not print the public key"
private_key="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["private_key"])' "$m8_data/push_keys.json")"
grep -qF -- "$private_key" "$scratch/m8-server.log" "$scratch/m10-key.out" &&
  fail "the push private key reached a log"

# M9: the built connector, pointed at a scratch techat with a config whose
# command is a harmless script that saves its standard input and environment,
# passes `check` and takes a queued request to finished: standard input holds
# exactly the request's text (the message as typed, a blank line, the link
# to its thread), the environment the expected variables and no token; a
# request for a room with no folder ends failed with the no-folder reason;
# the connector's log holds no token. It uses the M8 fixtures above, and
# explains itself on a tree without connector routes.
if ! grep -q '/api/connector' lib/techat_web/router.ex || ! type m8_queue_work >/dev/null 2>&1; then
  echo "accept: skipped the M9 live check: this techat has no connector routes or M8 fixtures"
else
  m9_data="$scratch/m9-data"
  m9="$scratch/m9"
  mkdir -p "$m9/work" "$m9/state"
  m9_env() { MIX_ENV=dev TECHAT_DATA="$m9_data" "$@"; }
  m9_env mix ecto.create --quiet
  m9_env mix ecto.migrate --quiet
  printf '%s\n' "$owner_password" |
    m9_env mix techat.owner --name "Connector Owner" --email owner@example.com >/dev/null ||
    fail "mix techat.owner did not create the owner for the M9 checks"

  # The port is chosen first so the link the request's text ends with,
  # made by the fixture's own endpoint, names the server it is read from.
  port="$(free_port)"
  base="http://localhost:$port"
  m9_text='Accept check: it'"'"'s "quoted"; $(touch pwned) `touch pwned` && echo done'
  queued="$(PORT="$port" m8_queue_work "$m9_data" mapped-room "Accept Agent" "$m9_text")" ||
    fail "m8_queue_work could not queue the M9 request"
  unmapped="$(PORT="$port" m8_queue_work "$m9_data" unmapped-room "Accept Agent" "for a room with no folder")" ||
    fail "m8_queue_work could not queue the unmapped request"
  m8_connector_token "$m9_data" owner@example.com >"$m9/token"
  chmod 600 "$m9/token"

  printf '#!/bin/sh\ncat >"%s/stdin"\nenv >"%s/env"\n' "$m9" "$m9" >"$m9/session.sh"
  chmod 700 "$m9/session.sh"

  {
    printf 'state_dir = "%s/state"\n\n[[servers]]\nname = "techat"\n' "$m9"
    printf 'url = "%s"\ntoken_file = "%s/token"\n\n' "$base" "$m9"
    printf '[[servers.agents]]\nname = "Accept Agent"\ncommand = ["%s/session.sh"]\n\n' "$m9"
    printf '[[servers.agents.scopes]]\nkind = "room"\nslug = "mapped-room"\nfolder = "%s/work"\n' "$m9"
  } >"$m9/config.toml"
  chmod 600 "$m9/config.toml"

  start_app "$m9_data" "$port" "$scratch/m9-server.log"
  wait_for_http "$base/healthz" 120 "$scratch/m9-server.log"
  "$connector_bin" check --config "$m9/config.toml" >/dev/null || fail "techat-connector check refused the scratch config"
  "$connector_bin" run --config "$m9/config.toml" 2>"$m9/connector.log" &
  connector_pid=$!

  # work_field ID FIELD: one field of a request (nested with dots), read
  # with the connector token.
  work_field() {
    curl -fsS -H "Authorization: Bearer $(cat "$m9/token")" "$base/api/connector/work/$1" |
      python3 -c 'import json, sys
v = json.load(sys.stdin)
for k in sys.argv[1].split("."):
    v = v.get(k) if isinstance(v, dict) else None
print("" if v is None else v)' "$2"
  }
  waited=0
  until [ "$(work_field "$queued" status)" = "finished" ] && [ "$(work_field "$unmapped" status)" = "failed" ]; do
    [ "$waited" -lt 60 ] || fail "the requests did not end within 60s: $(cat "$m9/connector.log")"
    sleep 1
    waited=$((waited + 1))
  done
  stop_connector

  curl -fsS -H "Authorization: Bearer $(cat "$m9/token")" "$base/api/connector/work/$queued" >"$m9/request.json"
  M9_TEXT="$m9_text" python3 -c 'import json, os, sys
w = json.load(open(sys.argv[1]))
want = os.environ["M9_TEXT"] + "\n\n" + w["source"]["url"]
assert w["text"] == want, "the request text is not the message, a blank line and its link: %r" % w["text"]
got = open(sys.argv[2], encoding="utf-8").read()
assert got == want, "standard input was %r, want %r" % (got, want)' "$m9/request.json" "$m9/stdin" ||
    fail "the session did not get exactly the request's text on standard input"
  if ls "$m9/work"/pwned* >/dev/null 2>&1; then fail "the request's text ran a command"; fi
  for want in "TECHAT_URL=$base" "TECHAT_ROOM=mapped-room" "TECHAT_WORK_ID=$queued"; do
    grep -qx "$want" "$m9/env" || fail "the session's environment lacks $want"
  done
  grep -q '^TECHAT_THREAD=[0-9][0-9]*$' "$m9/env" || fail "the session's environment lacks TECHAT_THREAD"
  if grep -q "$(cat "$m9/token")" "$m9/env" "$m9/connector.log"; then fail "the connector token reached the session or the log"; fi
  work_field "$unmapped" reason | grep -qi 'no folder' || fail "the unmapped room's request did not end with the no-folder reason"
  stop_app
fi

# M12: on its own scratch install with an owner, a photo and a message,
# while the server runs: `mix techat.backup` writes a backup readable by its
# owner only, holding the manifest, the database, the photo and the secret
# but not the upload temp folder; a second backup to the same file is
# refused. `mix techat.restore` refuses while the server runs; once it
# stops, refuses without --force, then restores with it, keeping what it
# replaced; the message posted after the backup is gone, the earlier one
# and the photo are back. (scripts/docker-check.sh does the same through
# the Docker image and techatctl.)
m12_data="$scratch/m12-data"
m12_env() { MIX_ENV=dev TECHAT_DATA="$m12_data" "$@"; }
m12_env mix ecto.create --quiet
m12_env mix ecto.migrate --quiet
printf '%s\n' "$owner_password" |
  m12_env mix techat.owner --name "Backup Owner" --email owner@example.com >/dev/null ||
  fail "mix techat.owner did not create the owner for the M12 checks"
printf 'a secret' >"$m12_data/secret_key_base"
# post BODY: a message in general from the owner, through the context.
m12_post() {
  M12_BODY="$1" m12_env mix run --no-start -e '
    Techat.Release.start()
    alias Techat.{Chat, Repo}
    alias Techat.Accounts.{Member, Scope}
    scope = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
    {:ok, room} = Chat.get_room(scope, "general")
    {:ok, _} = Chat.create_message(scope, room, %{"body" => System.fetch_env!("M12_BODY")})
  ' >/dev/null 2>&1 || fail "could not post \"$1\" for the M12 checks"
}
m12_post "Written before the backup"
m12_env mix run --no-start -e '
  Techat.Release.start()
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  owner = Repo.get_by!(Member, email: "owner@example.com")
  path = Path.join(Techat.Data.dir!(), "photo.png")
  File.write!(path, <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", 8::32, 8::32, 8, 6, 0, 0, 0, 0::32, 0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>)
  {:ok, _} = Techat.Uploads.set_photo(Scope.for_member(owner), owner.id, %{path: path, name: "me.png"})
  File.rm!(path)
' >/dev/null 2>&1 || fail "could not set a photo for the M12 checks"
photo_file="$(cd "$m12_data" && ls uploads/*/*/*)"

port="$(free_port)"
base="http://127.0.0.1:$port"
start_app "$m12_data" "$port" "$scratch/m12-server.log"
wait_for_http "$base/healthz" 120 "$scratch/m12-server.log"
mkdir -p "$m12_data/tmp" && printf 'half' >"$m12_data/tmp/pending-file"

backup="$scratch/m12-backup.tar.gz"
m12_env mix techat.backup "$backup" >"$scratch/m12.out" 2>&1 || fail "mix techat.backup failed: $(cat "$scratch/m12.out")"
grep -q '^Backed up 1 member, 1 room, 1 message and 1 upload to ' "$scratch/m12.out" ||
  fail "mix techat.backup said: $(cat "$scratch/m12.out")"
[ "$(ls -l "$backup" | cut -c1-10)" = "-rw-------" ] || fail "the backup is readable by others"
tar -tzf "$backup" >"$scratch/m12.list" || fail "the backup is not a .tar.gz"
for want in manifest.json techat.db "$photo_file" secret_key_base; do
  grep -qx -- "$want" "$scratch/m12.list" || fail "the backup lacks $want"
done
grep -q '^tmp/' "$scratch/m12.list" && fail "the backup holds the upload temp folder"
m12_env mix techat.backup "$backup" >/dev/null 2>&1 && fail "a second backup overwrote the first"

m12_post "Written after the backup"
m12_env mix techat.restore "$backup" --force >"$scratch/m12.out" 2>&1 && fail "restore ran while the server was serving"
grep -q 'techat is running' "$scratch/m12.out" || fail "restore while serving said: $(cat "$scratch/m12.out")"
stop_app
m12_env mix techat.restore "$backup" >"$scratch/m12.out" 2>&1 && fail "restore over existing data ran without --force"
grep -q 'pass --force' "$scratch/m12.out" || fail "restore without --force said: $(cat "$scratch/m12.out")"
m12_env mix techat.restore "$backup" --force >"$scratch/m12.out" 2>&1 || fail "mix techat.restore failed: $(cat "$scratch/m12.out")"
grep -q '^Restored 1 member, 1 room, 1 message and 1 upload' "$scratch/m12.out" ||
  fail "mix techat.restore said: $(cat "$scratch/m12.out")"
kept="$(sed -n 's/^What it replaced is in \(.*\)\.$/\1/p' "$scratch/m12.out")"
[ -n "$kept" ] && [ -f "$kept/techat.db" ] || fail "restore kept no copy of what it replaced"
m12_env mix run --no-start -e '
  Techat.Release.start()
  IO.puts(Techat.Repo.query!("SELECT body FROM messages ORDER BY id").rows |> List.flatten() |> Enum.join("|"))
' 2>/dev/null | tail -n 1 >"$scratch/m12.bodies"
[ "$(cat "$scratch/m12.bodies")" = "Written before the backup" ] ||
  fail "after the restore the messages are: $(cat "$scratch/m12.bodies")"
[ -f "$m12_data/$photo_file" ] || fail "the photo is not back after the restore"

echo "accept: ok"
