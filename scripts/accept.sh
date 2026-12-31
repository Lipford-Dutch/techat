#!/usr/bin/env bash
# The acceptance for this repo. Worker, reviewer and CI run this exact script.
# Bash 3.2 compatible (macOS): no associative arrays, no mapfile, no GNU-only
# flags. Live checks are added by the milestone that makes them true.
#
# Shape, for time (the rule is under four minutes; the aim is under two):
# the connector's gate, the dev build, the test suite and the backup and
# restore checks run in the background beside the live checks, which share
# one scratch install and one running server. Only the restore needs an
# install of its own. Fixtures for several blocks are made by one `mix run`,
# because each boot of the app costs one to three seconds.
set -eu

cd "$(dirname "$0")/.."

# Use the toolchain pinned in mise.toml when mise is installed but not active.
if ! command -v mix >/dev/null 2>&1 && command -v mise >/dev/null 2>&1; then
  exec mise exec -- bash "$0" "$@"
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/techat-accept.XXXXXX")"
owner_password="accept-check-password"
app_pid=""
app_log=""
connector_pid=""
job_pids=" "
# The bash of macOS ends with 0 when a variable is not set and there is a trap,
# so only a script that got to its last line has passed.
finished=""
cleanup() {
  local status=$?
  stop_jobs
  stop_connector
  stop_app
  rm -rf "$scratch"
  [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
  exit "$status"
}
trap cleanup EXIT

# --- helpers later milestones reuse -----------------------------------------

# free_port, start_app, wait_for_http and stop_app.
prog=accept
. scripts/app-helpers.sh

# stop_connector: stops a connector started by a live check, if any.
stop_connector() {
  if [ -z "$connector_pid" ]; then return 0; fi
  kill -TERM "$connector_pid" 2>/dev/null || true
  wait "$connector_pid" 2>/dev/null || true
  connector_pid=""
}

# start_job LOG COMMAND...: runs the command in the background, in its own
# process group, with its output in LOG; its pid is in $job_pid and in the
# list the exit trap stops. collect_job NAME PID LOG waits for it.
start_job() {
  job_log="$1"
  shift
  set -m
  "$@" >"$job_log" 2>&1 &
  job_pid=$!
  set +m
  job_pids="$job_pids$job_pid "
}

# collect_job NAME PID LOG: waits for a background job; a failure shows its
# whole output and fails the script.
collect_job() {
  # Finished jobs leave the list the exit trap stops (a pid may be reused).
  job_pids="${job_pids/ $2 / }"
  if ! wait "$2"; then
    echo "accept: $1 output:" >&2
    cat "$3" >&2
    fail "$1 failed"
  fi
}

# stop_jobs: stops any background job still running (the exit trap).
stop_jobs() {
  for pid in $job_pids; do
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    # The job's own programs (mix, go) may outlive it a moment: wait for the
    # whole group, so nothing writes into the scratch folder as it is removed.
    tries=0
    while kill -0 -- "-$pid" 2>/dev/null && [ "$tries" -lt 25 ]; do
      sleep 0.2
      tries=$((tries + 1))
    done
    kill -KILL -- "-$pid" 2>/dev/null || true
  done
  job_pids=" "
}

# fail MESSAGE: prints the message and the end of the running server's log,
# and exits non-zero (the trap cleans up).
fail() {
  echo "accept: FAIL: $1" >&2
  if [ -n "$app_pid" ] && [ -n "$app_log" ] && [ -f "$app_log" ]; then
    echo "accept: the server's log ($app_log), last 100 lines:" >&2
    tail -n 100 "$app_log" >&2
  fi
  exit 1
}

# outside_urls: reads text on stdin and prints any http(s) URL that is not the
# app itself. The SVG namespace is allowed by name: it is not a fetch.
outside_urls() {
  grep -Eo 'https?://[^"'"'"' <>)]+' |
    grep -Ev '^https?://(127\.0\.0\.1|localhost)(:[0-9]+)?(/|$)' |
    grep -Ev '^http://www\.w3\.org/2000/svg' || true
}

# --- the connector's gate (runs in the background, see the gate) --------------

# The connector (M9) is Go, pinned in mise.toml: formatted, vetted, tested,
# and built as one static file for Linux and macOS on amd64 and arm64.
connector_gate() {
  cd connector
  unformatted="$(gofmt -l .)"
  [ -z "$unformatted" ] || fail "gofmt would change: $unformatted"
  go vet ./...
  go test ./...
  for target in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64; do
    CGO_ENABLED=0 GOOS="${target%/*}" GOARCH="${target#*/}" \
      go build -trimpath -o "$scratch/bin/techat-connector-${target%/*}-${target#*/}" .
  done
}

# M12: on its own scratch install (a restore replaces everything, and the
# counts below are exact) with an owner, a photo and a message, while the
# server runs: `mix techat.backup` writes a backup readable by its owner
# only, holding the manifest, the database, the photo and the secret but not
# the upload temp folder. `mix techat.restore` refuses while the server
# runs; once it stops, it restores, keeping what it replaced; the message
# posted after the backup is gone, the earlier one and the photo are back.
# (Refusals of overwrites and of damaged archives are in
# test/techat/backup_test.exs; scripts/docker-check.sh does all of this
# again through the Docker image and techatctl.) Few mix runs, for time.
#
# It runs in the background, from the start of the live checks (it shares nothing
# with them: its own data folder, server and port), and is collected at the end.
m12_checks() {
  # Its own server: stop it however this job ends (a failure, or the script's trap).
  app_pid=""
  m12_cleanup() {
    local status=$?
    stop_app
    [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
    exit "$status"
  }
  trap m12_cleanup EXIT
  m12_data="$scratch/m12-data"
  m12_env() { MIX_ENV=dev TECHAT_DATA="$m12_data" "$@"; }
  # m12_run CODE: Elixir with the app started as a command starts it.
  m12_run() { m12_env mix run --no-start -e "Techat.Release.start(); $1"; }
  mkdir -p "$m12_data"
  printf 'a secret' >"$m12_data/secret_key_base"
  # post BODY: a message in general from the owner, through the context.
  m12_post='
    alias Techat.{Chat, Repo}
    alias Techat.Accounts.{Member, Scope}
    scope = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
    {:ok, room} = Chat.get_room(scope, "general")
    {:ok, _} = Chat.create_message(scope, room, %{"body" => System.fetch_env!("M12_BODY")})
  '
  M12_BODY="Written before the backup" M12_PASSWORD="$owner_password" m12_env mix run --no-start -e '
    Techat.Release.migrate()
    Techat.Release.start()
    {:ok, _} = Techat.Release.create_owner("Backup Owner", "owner@example.com", System.fetch_env!("M12_PASSWORD"))
    owner = Techat.Repo.get_by!(Techat.Accounts.Member, email: "owner@example.com")
    path = Path.join(Techat.Data.dir!(), "photo.png")
    File.write!(path, <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", 8::32, 8::32, 8, 6, 0, 0, 0, 0::32, 0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>)
    {:ok, _} = Techat.Uploads.set_photo(Techat.Accounts.Scope.for_member(owner), owner.id, %{path: path, name: "me.png"})
    File.rm!(path)
  '"$m12_post" >/dev/null 2>&1 || fail "could not make the owner, a message and a photo for the M12 checks"
  photo_file="$(cd "$m12_data" && ls uploads/*/*/*)"

  port="$(free_port)"
  base="http://127.0.0.1:$port"
  app_log="$scratch/m12-server.log"
  start_app "$m12_data" "$port" "$app_log"
  wait_for_http "$base/healthz" 120 "$app_log"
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

  M12_BODY="Written after the backup" m12_run "$m12_post" >/dev/null 2>&1 || fail "could not post after the backup"
  m12_env mix techat.restore "$backup" --force >"$scratch/m12.out" 2>&1 && fail "restore ran while the server was serving"
  grep -q 'techat is running' "$scratch/m12.out" || fail "restore while serving said: $(cat "$scratch/m12.out")"
  stop_app
  m12_env mix techat.restore "$backup" --force >"$scratch/m12.out" 2>&1 || fail "mix techat.restore failed: $(cat "$scratch/m12.out")"
  grep -q '^Restored 1 member, 1 room, 1 message and 1 upload' "$scratch/m12.out" ||
    fail "mix techat.restore said: $(cat "$scratch/m12.out")"
  kept="$(sed -n 's/^What it replaced is in \(.*\)\.$/\1/p' "$scratch/m12.out")"
  [ -n "$kept" ] && [ -f "$kept/techat.db" ] || fail "restore kept no copy of what it replaced"
  m12_run 'IO.puts(Techat.Repo.query!("SELECT body FROM messages ORDER BY id").rows |> List.flatten() |> Enum.join("|"))' 2>/dev/null |
    tail -n 1 >"$scratch/m12.bodies"
  [ "$(cat "$scratch/m12.bodies")" = "Written before the backup" ] ||
    fail "after the restore the messages are: $(cat "$scratch/m12.bodies")"
  [ -f "$m12_data/$photo_file" ] || fail "the photo is not back after the restore"
  finished=yes # of this job, which has its own shell
}

# --- gate --------------------------------------------------------------------

# Isolate everything that could touch real user data.
live_data="$scratch/live-data"
export MIX_ENV=test TECHAT_DATA="$scratch/data"
mkdir -p "$TECHAT_DATA"
marker="$scratch/started"
touch "$marker"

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

command -v go >/dev/null 2>&1 || fail "go is not installed; run mise install (mise.toml pins it)"

# One fetch for both environments, before anything runs in the background.
mix deps.get
# The connector's gate runs beside the Elixir gate and is collected below.
start_job "$scratch/connector-gate.log" connector_gate
connector_job=$job_pid
mix format --check-formatted
# M0, built early: `mix setup` on a scratch install in the dev environment
# (deps, database, migrations, Tailwind and esbuild, compile and build the
# assets), started once the test environment's dependencies are built so the
# two builds never fetch or compile the same thing together. The live checks
# below start this install; the job is collected before they begin.
dev_setup() {
  export MIX_ENV=dev TECHAT_DATA="$live_data"
  mix setup
}
start_job "$scratch/dev-setup.log" dev_setup
setup_job=$job_pid
mix compile --warnings-as-errors
# The release workflows' tag checks, against scratch repositories.
bash scripts/release-tag-test.sh
bash scripts/desktop-package-test.sh
# The test suite runs in the background too, and is collected after the live
# checks (which use the dev environment and their own scratch install and
# ports, never the suite's). The suite itself is not split or run in parallel
# with anything of its own.
start_job "$scratch/test.log" mix test --warnings-as-errors
test_job=$job_pid

echo "== connector gate"
collect_job "the connector's gate (gofmt, go vet, go test, the four builds)" "$connector_job" "$scratch/connector-gate.log"
cat "$scratch/connector-gate.log"
connector_bin="$scratch/bin/techat-connector-$(go env GOOS)-$(go env GOARCH)"
"$connector_bin" version | grep -q '^techat-connector ' || fail "the built connector does not run here"
collect_job "mix setup (the dev environment)" "$setup_job" "$scratch/dev-setup.log"

echo "== live checks"

# live_env COMMAND...: a command against the shared install, in the dev environment.
live_env() { MIX_ENV=dev TECHAT_DATA="$live_data" "$@"; }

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
# json_field KEY: a top-level field of $scratch/api.json (nested with dots).
json_field() { json_get "$scratch/api.json" "$1"; }
# seed_field KEY: a field of what the fixtures' `mix run` wrote.
seed_field() { json_get "$scratch/seed.json" "$1"; }
json_get() {
  python3 -c 'import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    v = v[int(k)] if isinstance(v, list) else v[k]
print(v)' "$1" "$2"
}
# is_json_error STATUS: the last response had that status and the API's error shape.
is_json_error() {
  python3 -c 'import json, sys
e = json.load(open(sys.argv[1]))["error"]
assert isinstance(e["code"], str) and isinstance(e["message"], str)' "$scratch/api.json" 2>/dev/null
}

# M0: `mix setup` (run above, in the background) then `mix phx.server` serves
# the first page with a scratch data folder; the database lands there; neither
# the page nor the built CSS names another host; the built CSS carries the
# theme colors and both fonts. (Since M1 a fresh install sends / to /setup, so
# /setup is that first page.) This install, with this server, is the one the
# checks up to M10 share, so it is also where the first owner is made (M1).
port="$(free_port)"
base="http://127.0.0.1:$port"
app_log="$scratch/server.log"
start_app "$live_data" "$port" "$app_log"
wait_for_http "$base/healthz" 120 "$app_log"
# M12's checks, on an install of their own, run beside the rest (see above).
start_job "$scratch/m12.log" m12_checks
m12_job=$job_pid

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

for want in '#0f6a5e' '#3dd6b5' '#3b569c' '#ffffff' '#111317' 'Source Sans 3' 'JetBrains Mono' \
  '/fonts/source-sans-3/SourceSans3VF-Upright.woff2' '/fonts/jetbrains-mono/JetBrainsMono-Regular.woff2'; do
  grep -qi -- "$want" "$scratch/app.css" || fail "the built CSS lacks $want"
done
for font in source-sans-3/SourceSans3VF-Upright.woff2 jetbrains-mono/JetBrainsMono-Regular.woff2; do
  curl -fsS -o /dev/null "$base/fonts/$font" || fail "/fonts/$font was not served"
done

# M1: on this install, still without an owner, `mix techat.owner` creates the
# owner with one line of output (while the server runs) and a second run exits
# 1; signed out, a signed-in page goes to sign-in; a wrong password is
# refused; signing in works and the page answers 200; signing out ends the
# session; /setup is 404.
printf '%s\n' "$owner_password" |
  live_env mix techat.owner --name "Accept Owner" --email owner@example.com >"$scratch/owner.out" ||
  fail "mix techat.owner did not create the owner: $(cat "$scratch/owner.out")"
[ "$(wc -l <"$scratch/owner.out" | tr -d ' ')" = "1" ] || fail "mix techat.owner printed more than one line"
grep -q '^Created the owner Accept Owner' "$scratch/owner.out" || fail "mix techat.owner said: $(cat "$scratch/owner.out")"
if printf '%s\n' "$owner_password" |
  live_env mix techat.owner --name "Second" --email second@example.com >/dev/null 2>&1; then
  fail "a second mix techat.owner did not exit 1"
fi

jar="$scratch/m1-cookies"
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

# M2: signed in with curl: /rooms/general answers 200 and is not stored; a
# room that does not exist answers 404; signed out, a room goes to sign-in.
jar="$scratch/m2-signed-out"
[ "$(visit "$base/rooms/general")" = "302 $base/sign-in" ] || fail "signed out, a room did not go to sign-in"
jar="$scratch/m2-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M2 checks"
[ "$(visit "$base/rooms/general")" = "200 " ] || fail "/rooms/general did not answer 200"
curl -sS -D - -o "$scratch/general.html" -b "$jar" "$base/rooms/general" | tr -d '\r' |
  grep -qi '^cache-control: no-store' || fail "/rooms/general may be stored"
grep -q 'id="composer"' "$scratch/general.html" || fail "/rooms/general has no composer"
[ "$(visit "$base/rooms/no-such-room" | cut -d' ' -f1)" = "404" ] || fail "a missing room did not answer 404"

# M4: signed in with curl: /threads answers 200 and is not stored; a thread
# URL for a message that does not exist answers 404, and so does one that is
# not a number.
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

# M3: signed in with curl: /mentions answers 200 and is not stored; signed
# out it goes to sign-in.
jar="$scratch/m3-signed-out"
[ "$(visit "$base/mentions")" = "302 $base/sign-in" ] || fail "signed out, /mentions did not go to sign-in"
jar="$scratch/m3-cookies"
[ "$(sign_in "$owner_password")" = "302 $base/" ] || fail "the owner could not sign in for the M3 checks"
[ "$(visit "$base/mentions")" = "200 " ] || fail "/mentions did not answer 200"
curl -sS -D - -o "$scratch/mentions.html" -b "$jar" "$base/mentions" | tr -d '\r' |
  grep -qi '^cache-control: no-store' || fail "/mentions may be stored"
grep -q 'id="no-mentions"' "$scratch/mentions.html" || fail "/mentions does not show its empty state"

# M5: signed in with curl: an upload id that does not exist answers 404, as do
# a photo id, an id that is not a number and ids with a sign, a decimal, a
# leading zero or a space; the pending uploads folder is inside TECHAT_DATA;
# signed out, the same request serves no file (redirect or 404); no file was
# stored under an uploads/ folder outside the scratch data folders (looked for
# at the end, after every block has run).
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
[ -d "$live_data/tmp" ] || fail "the server did not make its pending uploads folder in TECHAT_DATA"
[ "$(visit "$base/photos/999999" | cut -d' ' -f1)" = "404" ] || fail "a missing photo did not answer 404"
curl -sS -o "$scratch/m5-general.html" -b "$jar" "$base/rooms/general"
grep -q 'id="attach-button"' "$scratch/m5-general.html" || fail "/rooms/general has no attach button"

# M11: with the owner and exactly one message (this block runs before any
# other makes one), signed in with curl: /search?q=hello answers 200 and marks
# the word, a lone quote answers 200 (not 500) and says what to type, search
# needs sign-in, and `mix techat.search.rebuild` exits 0, says how many it
# indexed, and leaves search finding the same message.
live_env mix run -e '
  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Member, Scope}
  scope = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  {:ok, room} = Chat.get_room(scope, "general")
  {:ok, _} = Chat.create_message(scope, room, %{"body" => "hello from the **search** check"})
' >"$scratch/m11-post.out" 2>&1 || fail "could not post the message for the M11 checks: $(cat "$scratch/m11-post.out")"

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

live_env mix techat.search.rebuild >"$scratch/rebuild.out" || fail "mix techat.search.rebuild did not exit 0"
[ "$(cat "$scratch/rebuild.out")" = "Indexed 1 message." ] ||
  fail "mix techat.search.rebuild said: $(cat "$scratch/rebuild.out")"
curl -sS -b "$jar" "$base/search?q=hello" | grep -q '<mark>hello</mark>' ||
  fail "after a rebuild, /search?q=hello did not find the message"

# The fixtures for M6 to M9, made in one `mix run` beside the running server
# (so one boot of the app, not one per fixture), after the one thing they need
# from the command line: the agent M6 checks `mix techat.agent add` with.
# Each block gets its own people, rooms, agents and tokens, so none reads what
# another made: M6 and M7 use the owner's rooms and agents, M8 the owner's
# connector and its own room, and M9 a second person (Lee) with a connector,
# an agent and two rooms of their own, so the two connectors' queues are
# separate. The seed writes ids and tokens to $scratch/seed.json.
#
# M6: an owner, a second person (by invite), a room each, and an agent made
# with `mix techat.agent add` (its token is the only output and is stored
# nowhere in plain form). With curl and the token: list rooms, post, read the
# message back; ask the owner, see it waiting, answer it as the owner through
# the context, and see it answered with the text. Then the refusals: no
# token, a wrong token and a revoked token answer 401, a room the agent is
# not in 404, malformed input a JSON 400 or 413 (never HTML, even from the
# dev server), and the token is not in the server's log.
live_env mix techat.agent add --owner owner@example.com --name "Accept Agent" >"$scratch/agent.out" ||
  fail "mix techat.agent add failed: $(cat "$scratch/agent.out")"
[ "$(wc -l <"$scratch/agent.out" | tr -d ' ')" = "1" ] || fail "mix techat.agent add printed more than one line"
token="$(cat "$scratch/agent.out")"
case "$token" in
  tca_*) ;;
  *) fail "mix techat.agent add did not print a token" ;;
esac
[ "${#token}" = "47" ] || fail "the agent token is not 47 characters"
secret="${token#tca_}"

m9_text='Accept check: it'"'"'s "quoted"; $(touch pwned) `touch pwned` && echo done'
read -r -d '' seed_code <<'EOF' || true
  # The whole app, not `Techat.Release.start/0`: links in messages and work
  # requests need the endpoint, which is started but does not listen.
  Logger.configure(level: :none)
  {:ok, _} = Application.ensure_all_started(:techat)
  alias Techat.{Chat, Repo, Work}
  alias Techat.Accounts.{Agents, Invites, Member, Scope}

  owner = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  room = fn slug -> Repo.get_by!(Chat.Room, slug: slug) end
  # add_agent.(scope, name): an agent for that person, with its token.
  add_agent = fn scope, name ->
    {:ok, agent, token} = Agents.add_agent(scope, %{"name" => name})
    {agent, token}
  end
  # queue.(scope, slug, agent, text): an open room made by that person, the
  # agent in it, TEXT posted there and the agent asked to start work on it;
  # the work request's id.
  queue = fn scope, slug, agent, text ->
    {:ok, created} = Chat.create_room(scope, %{"name" => slug, "kind" => "open"})
    ^slug = created.slug
    {:ok, _} = Agents.add_to_room(scope, agent.id, created.id)
    {:ok, message} = Chat.create_message(scope, created, %{"body" => text})
    {:ok, request} = Work.ask_to_start(scope, message.id, agent.id)
    request.id
  end

  # M6: the second person and a room each; the agent made on the command line
  # is in general and in the owner's room; a second agent, to be revoked.
  {:ok, _invite, link} = Invites.create_invite(owner)
  {:ok, lee} = Invites.accept_invite(link, %{"name" => "Lee", "email" => "lee@example.com", "password" => "a long enough password"})
  lee = Scope.for_member(lee)
  {:ok, _} = Chat.create_room(owner, %{"name" => "Agents at work", "kind" => "open"})
  {:ok, _} = Chat.create_room(lee, %{"name" => "Elsewhere", "kind" => "open"})
  agent = Repo.get_by!(Member, name: "Accept Agent", kind: "agent")
  {:ok, _} = Agents.add_to_room(owner, agent.id, room.("general").id)
  {:ok, _} = Agents.add_to_room(owner, agent.id, room.("agents-at-work").id)
  {_, revoked_token} = add_agent.(owner, "Revoked Agent")

  # M7: an agent in general, for the MCP checks.
  {mcp_agent, mcp_token} = add_agent.(owner, "MCP Agent")
  {:ok, _} = Agents.add_to_room(owner, mcp_agent.id, room.("general").id)

  # M8: the owner's agent with a queued request in its own room, the owner's
  # connector token, and an agent token to try on the connector's routes.
  {work_agent, _} = add_agent.(owner, "Work Agent")
  work_id = queue.(owner, "work-room", work_agent, "Accept check: run the tests")
  {:ok, _, connector_token} = Work.add_connector(owner, %{"name" => "Accept connector"})
  {_, other_agent_token} = add_agent.(owner, "Token Agent")

  # M9: Lee's agent with two queued requests, one for a room the connector's
  # config maps to a folder and one for a room it does not, and Lee's connector.
  {connector_agent, _} = add_agent.(lee, "Connector Agent")
  mapped_id = queue.(lee, "mapped-room", connector_agent, System.fetch_env!("M9_TEXT"))
  unmapped_id = queue.(lee, "unmapped-room", connector_agent, "for a room with no folder")
  {:ok, _, lee_connector_token} = Work.add_connector(lee, %{"name" => "Accept connector"})

  File.write!(
    System.fetch_env!("SEED_OUT"),
    JSON.encode!(%{
      revoked_token: revoked_token,
      mcp_token: mcp_token,
      work_id: work_id,
      connector_token: connector_token,
      other_agent_token: other_agent_token,
      mapped_id: mapped_id,
      unmapped_id: unmapped_id,
      lee_connector_token: lee_connector_token
    })
  )
EOF
PORT="$port" M9_TEXT="$m9_text" SEED_OUT="$scratch/seed.json" live_env mix run --no-start -e "$seed_code" \
  >"$scratch/seed.out" 2>&1 || fail "could not make the fixtures for the M6 to M9 checks: $(cat "$scratch/seed.out")"
revoked_token="$(seed_field revoked_token)"

live_env mix techat.agent list >"$scratch/agent-list.out" || fail "mix techat.agent list failed"
revoked_id="$(awk -F '\t' '$2 == "Revoked Agent" { print $1 }' "$scratch/agent-list.out")"
[ -n "$revoked_id" ] || fail "mix techat.agent list did not list the second agent"
live_env mix techat.agent revoke "$revoked_id" >/dev/null || fail "mix techat.agent revoke failed"
for file in "$live_data"/techat.db*; do
  if grep -qF -- "$secret" "$file"; then fail "the agent token is stored in plain form in $file"; fi
done

# api ARGS...: one request with the agent's token; the body goes to
# $scratch/api.json and the status is printed.
api() { curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $token" "$@"; }

[ "$(api "$base/api/rooms")" = "200" ] || fail "GET /api/rooms did not answer 200"
grep -q '"slug":"agents-at-work"' "$scratch/api.json" || fail "GET /api/rooms did not list the agent's room"
grep -q '"slug":"elsewhere"' "$scratch/api.json" && fail "GET /api/rooms listed a room the agent is not in"

[ "$(api -H 'Content-Type: application/json' -d '{"body": "Build is green, @Accept Owner.", "work_label": "accept"}' \
  "$base/api/rooms/agents-at-work/messages")" = "201" ] || fail "posting through the API did not answer 201"
posted_id="$(json_field id)"
[ "$(api "$base/api/rooms/agents-at-work/messages")" = "200" ] || fail "reading the room through the API did not answer 200"
[ "$(json_field messages.0.id)" = "$posted_id" ] ||
  fail "the posted message did not read back"
grep -q '"body":"Build is green, @Accept Owner."' "$scratch/api.json" || fail "the message did not read back as typed"
grep -q '"owner":"Accept Owner"' "$scratch/api.json" || fail "the message did not say whose agent posted it"

# Files (#100): attach through multipart, then download the signed address
# with no Authorization header.
printf 'accept file' >"$scratch/attach.txt"
[ "$(api -F "file=@$scratch/attach.txt;filename=notes.txt" -F 'body=Attached' \
  "$base/api/rooms/agents-at-work/files")" = "201" ] || fail "attaching a file through the API did not answer 201"
file_url="$(json_field files.0.url)"
file_path="$(python3 -c 'import sys, urllib.parse as u; p = u.urlsplit(sys.argv[1]); print(p.path + "?" + p.query)' "$file_url")"
[ "$(curl -sS -o "$scratch/download.txt" -w '%{http_code}' "$base$file_path")" = "200" ] ||
  fail "the file's signed address did not answer 200 without a token"
[ "$(cat "$scratch/download.txt")" = "accept file" ] || fail "the signed address did not serve the file"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' "$base${file_path}x")" = "404" ] && is_json_error ||
  fail "a tampered file address did not answer a JSON 404"

[ "$(api -H 'Content-Type: application/json' -d '{"body": "Ship the release?"}' \
  "$base/api/rooms/agents-at-work/questions")" = "201" ] || fail "asking through the API did not answer 201"
question_id="$(json_field id)"
question_message="$(json_field message_id)"
[ "$(api "$base/api/questions/$question_id")" = "200" ] || fail "checking the question did not answer 200"
[ "$(json_field status)" = "waiting" ] || fail "a new question was not waiting"
QUESTION_MESSAGE="$question_message" live_env mix run -e '
  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Member, Scope}
  owner = Scope.for_member(Repo.get_by!(Member, email: "owner@example.com"))
  {:ok, room} = Chat.get_room(owner, "agents-at-work")
  {:ok, _} = Chat.create_message(owner, room, %{"body" => "Yes, ship it.", "parent_id" => System.fetch_env!("QUESTION_MESSAGE")})
' >"$scratch/answer.out" 2>&1 || fail "the owner could not answer the question: $(cat "$scratch/answer.out")"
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

# M7: with an agent in general, curl speaks MCP to POST /mcp with the agent's
# token, as a client would: initialize (answered with a protocol version),
# the initialized notification (202), then tools/list, which names every
# tool; the same request without a token is a JSON 401; a foreign Origin is a
# 403; GET is a 405; and the token is not in the server's log.
mcp_token="$(seed_field mcp_token)"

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
[ "$tools" = "list_rooms read_room read_thread post_message get_file attach_file edit_message delete_message react list_pins pin_message list_members ask_question check_answer withdraw_question search check_mentions get_work cancel_work" ] ||
  fail "tools/list did not name the nineteen tools: $tools"
[ "$(mcp '{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}' -H 'MCP-Protocol-Version: 2025-11-25')" = "401" ] &&
  grep -q '"code":"unauthorized"' "$scratch/mcp.json" || fail "tools/list without a token was not a JSON 401"
[ "$(mcp '{"jsonrpc": "2.0", "id": 4, "method": "tools/list"}' -H "$auth" -H 'Origin: https://evil.example')" = "403" ] ||
  fail "a foreign Origin was not refused"
[ "$(curl -sS -o /dev/null -w '%{http_code}' -H "$auth" "$base/mcp")" = "405" ] || fail "GET /mcp did not answer 405"

# M8: with the owner, an agent in a room and a connector token: a work
# request queued through the context is taken with curl (with its claim),
# reported started, read, reported finished with exit status 0 and reads
# finished; a second take answers 204; request 0 answers 401 without a token
# and 404 with one; an agent token on the connector route answers 401; the
# connector token is not in the server's log. v1.1: the take names its
# machine (X-Connector-Machine), which the request carries; a progress line
# while it runs answers 201 and reads back; a take filtered by agent
# (agent_ids) answers 204 once nothing is queued, and 422 when malformed.
work_id="$(seed_field work_id)"
ctoken="$(seed_field connector_token)"
case "$work_id" in
  '' | *[!0-9]*) fail "the fixtures did not make a request id: $work_id" ;;
esac
case "$ctoken" in
  tcc_*) [ "${#ctoken}" = "47" ] || fail "the connector token is not 47 characters" ;;
  *) fail "the fixtures did not make a connector token" ;;
esac
m8_agent_token="$(seed_field other_agent_token)"

# connector ARGS...: one request with the connector token; the body goes to
# $scratch/api.json and the status is printed.
connector() { curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $ctoken" "$@"; }

[ "$(connector -H 'X-Connector-Machine: accept-box' "$base/api/connector/work?wait=0")" = "200" ] || fail "taking the request did not answer 200"
[ "$(json_field id)" = "$work_id" ] || fail "the take did not hand out the queued request"
[ "$(json_field machine)" = "accept-box" ] || fail "the request does not name the machine that took it"
work_agent="$(json_field agent.id)"
[ "$(json_field status)" = "queued" ] || fail "a taken request was not queued"
[ "$(json_field handed_out)" = "True" ] || fail "a taken request was not handed out"
[ "$(json_field scope.slug)" = "work-room" ] || fail "the request's scope is not its room"
json_field text | grep -q '^Accept check: run the tests$' || fail "the request's text is not the message"
claim="$(json_field claim)"
[ -n "$claim" ] || fail "the take carried no claim"
# The bodies are built outside the command substitutions: bash 3.2 (macOS)
# brace-expands a quoted "{a, b}" inside "$( ... )" and sends broken JSON.
started_body="{\"claim\": \"$claim\"}"
finished_body="{\"claim\": \"$claim\", \"exit_status\": 0}"
[ "$(connector -H 'Content-Type: application/json' -d "$started_body" "$base/api/connector/work/$work_id/started")" = "200" ] ||
  fail "reporting started did not answer 200: $(cat "$scratch/api.json")"
[ "$(json_field status)" = "started" ] || fail "the request was not started"
progress_body="{\"claim\": \"$claim\", \"message\": \"Running the tests\", \"kind\": \"tool\"}"
[ "$(connector -H 'Content-Type: application/json' -d "$progress_body" "$base/api/connector/work/$work_id/progress")" = "201" ] ||
  fail "reporting progress did not answer 201: $(cat "$scratch/api.json")"
[ "$(connector "$base/api/connector/work/$work_id")" = "200" ] || fail "reading the request did not answer 200"
[ "$(json_field progress.message)" = "Running the tests" ] || fail "the request does not read its progress"
[ "$(json_field status)" = "started" ] || fail "the request did not read started"
grep -q '"claim"' "$scratch/api.json" && fail "reading the request sent its claim"
[ "$(connector -H 'Content-Type: application/json' -d "$finished_body" "$base/api/connector/work/$work_id/finished")" = "200" ] ||
  fail "reporting finished did not answer 200: $(cat "$scratch/api.json")"
[ "$(connector "$base/api/connector/work/$work_id")" = "200" ] && [ "$(json_field status)" = "finished" ] ||
  fail "the request did not read finished"
[ "$(json_field exit_status)" = "0" ] || fail "the request's exit status is not 0"
[ "$(connector "$base/api/connector/work?wait=0")" = "204" ] || fail "a second take did not answer 204"
[ "$(connector "$base/api/connector/work?wait=0&agent_ids=$work_agent")" = "204" ] || fail "a take filtered by agent did not answer 204"
[ "$(connector "$base/api/connector/work?wait=0&agent_ids=x")" = "422" ] || fail "a malformed agent_ids did not answer 422"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' "$base/api/connector/work/0")" = "401" ] ||
  fail "request 0 without a token did not answer 401"
[ "$(connector "$base/api/connector/work/0")" = "404" ] || fail "request 0 with the token did not answer 404"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $m8_agent_token" "$base/api/connector/work?wait=0")" = "401" ] ||
  fail "an agent token on the connector route did not answer 401"
[ "$(curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $ctoken" "$base/api/rooms")" = "401" ] ||
  fail "a connector token on an agent route did not answer 401"

# M10, on the same server (nothing here reads what M8 made):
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
[ "$(ls -l "$live_data/push_keys.json" | cut -c1-10)" = "-rw-------" ] ||
  fail "the push keys are not readable by their owner only"

# M10: `mix techat.push.keys` prints the public key, and neither the
# server's log nor the task's output holds the private half (the log is read
# once the server has stopped, below).
live_env mix techat.push.keys >"$scratch/m10-key.out" 2>/dev/null || fail "mix techat.push.keys failed"
grep -Eq '^[A-Za-z0-9_-]{87}$' "$scratch/m10-key.out" || fail "mix techat.push.keys did not print the public key"
private_key="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["private_key"])' "$live_data/push_keys.json")"
grep -qF -- "$private_key" "$scratch/m10-key.out" && fail "the push private key reached the task's output"

# M9: the built connector, pointed at the running techat with a config whose
# command is a harmless script that saves its standard input and environment,
# passes `check` and takes a queued request to finished: standard input holds
# exactly the request's text (the message as typed, a blank line, the link
# to its thread), the environment the expected variables and no token; a
# request for a room with no folder ends failed with the no-folder reason;
# the connector's log holds no token. It uses a second person's connector,
# agent and rooms, made with the fixtures above, so M8's queue is not
# touched; the server is reached as localhost, the host the link names.
m9="$scratch/m9"
m9_base="http://localhost:$port"
mkdir -p "$m9/work" "$m9/state"
queued="$(seed_field mapped_id)"
unmapped="$(seed_field unmapped_id)"
seed_field lee_connector_token >"$m9/token"
chmod 600 "$m9/token"

printf '#!/bin/sh\ncat >"%s/stdin"\nenv >"%s/env"\n' "$m9" "$m9" >"$m9/session.sh"
chmod 700 "$m9/session.sh"

{
  printf 'state_dir = "%s/state"\n\n[[servers]]\nname = "techat"\n' "$m9"
  printf 'url = "%s"\ntoken_file = "%s/token"\n\n' "$m9_base" "$m9"
  printf '[[servers.agents]]\nname = "Connector Agent"\ncommand = ["%s/session.sh"]\n\n' "$m9"
  printf '[[servers.agents.scopes]]\nkind = "room"\nslug = "mapped-room"\nfolder = "%s/work"\n' "$m9"
} >"$m9/config.toml"
chmod 600 "$m9/config.toml"

"$connector_bin" check --config "$m9/config.toml" >/dev/null || fail "techat-connector check refused the scratch config"
"$connector_bin" run --config "$m9/config.toml" 2>"$m9/connector.log" &
connector_pid=$!

# work_field ID FIELD: one field of a request (nested with dots), read
# with the connector token.
work_field() {
  curl -fsS -H "Authorization: Bearer $(cat "$m9/token")" "$m9_base/api/connector/work/$1" |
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

curl -fsS -H "Authorization: Bearer $(cat "$m9/token")" "$m9_base/api/connector/work/$queued" >"$m9/request.json"
M9_TEXT="$m9_text" python3 -c 'import json, os, sys
w = json.load(open(sys.argv[1]))
want = os.environ["M9_TEXT"] + "\n\n" + w["source"]["url"]
assert w["text"] == want, "the request text is not the message, a blank line and its link: %r" % w["text"]
got = open(sys.argv[2], encoding="utf-8").read()
assert got == want, "standard input was %r, want %r" % (got, want)' "$m9/request.json" "$m9/stdin" ||
  fail "the session did not get exactly the request's text on standard input"
if ls "$m9/work"/pwned* >/dev/null 2>&1; then fail "the request's text ran a command"; fi
for want in "TECHAT_URL=$m9_base" "TECHAT_ROOM=mapped-room" "TECHAT_WORK_ID=$queued"; do
  grep -qx "$want" "$m9/env" || fail "the session's environment lacks $want"
done
grep -q '^TECHAT_THREAD=[0-9][0-9]*$' "$m9/env" || fail "the session's environment lacks TECHAT_THREAD"
if grep -q "$(cat "$m9/token")" "$m9/env" "$m9/connector.log"; then fail "the connector token reached the session or the log"; fi
work_field "$unmapped" reason | grep -qi 'no folder' || fail "the unmapped room's request did not end with the no-folder reason"

# The shared server has done its work: stop it, then look for what must never
# reach its log or the disk (M6, M7, M8 and M10 each say what).
stop_app
grep -qF -- "$secret" "$app_log" && fail "the agent token reached the server log"
grep -qF -- "${mcp_token#tca_}" "$app_log" && fail "the agent token reached the server log"
grep -qF -- "${ctoken#tcc_}" "$app_log" && fail "the connector token reached the server log"
grep -qF -- "$private_key" "$app_log" && fail "the push private key reached a log"
stray="$(find . \( -path ./deps -o -path ./_build \) -prune -o -type f -path '*/uploads/*' -newer "$marker" -print |
  grep -E '/[0-9a-f]{32}(-[0-9a-f]+\.tmp)?$' || true)"
[ -z "$stray" ] || fail "a file was stored under uploads/ outside TECHAT_DATA: $stray"

# The backup and restore checks, started above, have been running beside the
# live checks, as has the test suite.
echo "== backup and restore"
collect_job "the M12 checks (backup and restore)" "$m12_job" "$scratch/m12.log"
cat "$scratch/m12.log"
echo "== test suite"
collect_job "mix test" "$test_job" "$scratch/test.log"
cat "$scratch/test.log"

echo "accept: ok"
finished=yes
