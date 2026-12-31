#!/usr/bin/env bash
# The Docker check: builds the image, runs it with compose.yml as an
# operator would, and goes through what docs/DEPLOY.md promises. Separate
# from scripts/accept.sh, which never needs Docker. CI runs it on Ubuntu.
#
#   bash scripts/docker-check.sh
#
# Everything it makes (a compose project, its container, volume, network
# and image, plus an extra image and extra volumes and containers) has a name
# of its own and is removed at the end, pass or fail. Bash 3.2 compatible.
set -eu

cd "$(dirname "$0")/.."

for tool in docker curl python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "docker-check: needs $tool" >&2; exit 1; }
done

run_id="$$-$(date +%s)"
project="techat-check-$run_id"
cut_container="$project-cut"
image="techat-check:$run_id"
spare_volume="techat-check-spare-$run_id"
spare_container="techat-check-spare-$run_id"
# One name for the image, its container and its volume.
private="techat-check-private-$run_id"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/techat-docker-check.XXXXXX")"
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
base="http://127.0.0.1:$port"
jar="$scratch/cookies"
password="docker-check-password"

# A network range of its own, so the check never clashes with a techat
# already running on this machine.
export TECHAT_IMAGE="$image" TECHAT_PORT="$port"
export TECHAT_SUBNET="10.47.$((100 + $$ % 100)).0/24"
export PHX_HOST=localhost TECHAT_TRUSTED_PROXIES=""

compose() { docker compose --progress quiet -p "$project" -f compose.yml "$@"; }

cleanup() {
  compose down --volumes --remove-orphans >/dev/null 2>&1 || true
  docker rm -f "$spare_container" "$cut_container" "$private" >/dev/null 2>&1 || true
  docker volume rm -f "$spare_volume" "$private" >/dev/null 2>&1 || true
  docker image rm -f "$image" "$private" >/dev/null 2>&1 || true
  rm -rf "$scratch"
}
# The bash of macOS ends with 0 when a variable is not set and there is a trap.
# The trap is taken off at the end, so when it runs the check has not passed.
stopped_early() {
  local status=$?
  cleanup
  [ "$status" -ne 0 ] || status=1
  exit "$status"
}
trap stopped_early EXIT
# Any command that fails outside a check still says where.
trap 'echo "docker-check: FAIL: the command at line $LINENO failed" >&2' ERR

fail() {
  echo "docker-check: FAIL: $1" >&2
  compose logs --no-color --tail 50 techat >&2 2>/dev/null || true
  exit 1
}

step() { echo "== $1"; }

# wait_healthy CONTAINER: waits for the image's own HEALTHCHECK to pass.
wait_healthy() {
  tries=0
  while [ "$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" != "healthy" ]; do
    tries=$((tries + 1))
    [ "$tries" -le 90 ] || fail "$1 did not become healthy in 90s"
    sleep 1
  done
}

# ctl ARGS...: techatctl inside the running container.
ctl() { compose exec -T techat techatctl "$@"; }
# elixir CODE: runs Elixir in the running container, the app started without its server.
elixir() { compose exec -T techat techat eval "Techat.Release.start(); $1"; }
# visit ARGS...: one request with the cookie jar; prints the status.
visit() { curl -sS -o "$scratch/page.html" -w '%{http_code}' -b "$jar" -c "$jar" "$@"; }
# api ARGS...: one request with the agent's token; prints the status.
api() { curl -sS -o "$scratch/api.json" -w '%{http_code}' -H "Authorization: Bearer $token" "$@"; }

sign_in() {
  rm -f "$jar"
  csrf="$(curl -sS -b "$jar" -c "$jar" "$base/sign-in" | sed -n 's/.*name="csrf-token" content="\([^"]*\)".*/\1/p' | head -n 1)"
  [ -n "$csrf" ] || fail "the sign-in page had no CSRF token"
  visit -X POST --data-urlencode "_csrf_token=$csrf" --data-urlencode "member[email]=owner@example.com" \
    --data-urlencode "member[password]=$password" "$base/sign-in" >/dev/null
  [ "$(visit "$base/rooms/general")" = "200" ] || fail "signing in did not open the room"
}

version="$(tr -d '[:space:]' < VERSION)"

step "build the image (techat $version)"
# Quiet, unless it fails: then with what the failing step said, such as the
# download that did not work.
docker compose --progress plain -p "$project" -f compose.yml \
  build --build-arg TECHAT_VERSION="$version" techat >"$scratch/build.log" 2>&1 || {
  tail -n 60 "$scratch/build.log" >&2
  fail "the image could not be built"
}
size="$(docker image inspect -f '{{.Size}}' "$image")"
echo "image $image: $((size / 1000000)) MB"
label="$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$image")"
[ "$label" = "$version" ] || fail "the image's version label is \"$label\", not $version"

step "start it with compose on port $port"
compose up -d --quiet-pull techat
container="$(compose ps -q techat)"
wait_healthy "$container"
[ "$(curl -fsS "$base/healthz")" = "ok" ] || fail "/healthz did not answer ok"

# socket ORIGIN [HOST]: the status of a WebSocket handshake to the live socket.
socket() {
  curl -sS -o /dev/null -w '%{http_code}' --http1.1 --max-time 3 -H "Host: ${2:-127.0.0.1:$port}" \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H "Origin: $1" \
    "$base/live/websocket?vsn=2.0.0" 2>/dev/null || true
}

step "on localhost, the live socket takes the loopback spellings on its port, and nothing else"
for origin in "http://localhost:$port" "http://127.0.0.1:$port" "http://[::1]:$port"; do
  [ "$(socket "$origin")" = "101" ] || fail "the live socket refused $origin"
done
for origin in "http://127.0.0.1:$((port + 1))" "https://127.0.0.1:$port" "http://evil.example"; do
  [ "$(socket "$origin")" = "403" ] || fail "the live socket accepted $origin"
done

step "the container runs as an unprivileged user, its port on loopback only"
uid="$(compose exec -T techat id -u)"
[ "$uid" != "0" ] || fail "the container runs as root"
[ "$uid" = "10001" ] || fail "the container's user is $uid, not 10001"
published="$(docker port "$container" "$port/tcp")"
[ "$published" = "127.0.0.1:$port" ] || fail "the port is published on $published, not loopback only"
docker run --rm --entrypoint sh "$image" -c 'test ! -e /app/.git && ! command -v gcc && ! command -v git && ! command -v mix' >/dev/null ||
  fail "the image holds .git, a compiler, git or mix"
found="$(docker run --rm --entrypoint sh "$image" -c \
  "find / -xdev \\( -name .env -o -name '*.db' -o -name secret_key_base -o -name push_keys.json -o -name '*.pem' -path '/app/*' \\) -print 2>/dev/null; true")"
[ -z "$found" ] || fail "the image holds a secret or a database: $found"
[ "$(compose exec -T techat stat -c '%U' /app/bin/techat)" = "root" ] || fail "the app's user owns the code"

step "the secret is made once, kept in the data folder (0600), and kept across restarts"
[ "$(compose exec -T techat stat -c '%a %U' /data/secret_key_base)" = "600 techat" ] ||
  fail "the generated secret is not 0600 and the app's own"
secret_before="$(compose exec -T techat sha256sum /data/secret_key_base)"

step "first run from outside the container: a setup code in the log, and a new one from techatctl"
compose logs techat 2>&1 | grep -q 'one-time setup code: ' || fail "the server did not print a setup code at start"
# A request through the published port is not from the container itself, so /setup asks for the code.
curl -sS "$base/setup" | grep -q 'id="setup_code"' || fail "/setup from outside did not ask for the setup code"
setup_code="$(ctl setup-code | head -n 1)"
case "$setup_code" in
  ????-????-????-????-????-????) ;;
  *) fail "techatctl setup-code did not print a code: $setup_code" ;;
esac

step "techatctl: the owner, an agent, the search index"
printf '%s\n' "$password" | ctl owner --name "Check Owner" --email owner@example.com >"$scratch/owner.out" 2>&1 ||
  fail "techatctl owner failed: $(cat "$scratch/owner.out")"
grep -q '^Created the owner Check Owner' "$scratch/owner.out" || fail "techatctl owner said: $(cat "$scratch/owner.out")"
printf '%s\n' "$password" | ctl owner --name "Second" --email second@example.com >/dev/null 2>&1 &&
  fail "a second techatctl owner did not exit 1"
ctl setup-code >/dev/null 2>&1 && fail "techatctl setup-code did not refuse once the owner exists"
token="$(ctl agent add --owner owner@example.com --name "Check Agent")"
case "$token" in tca_*) ;; *) fail "techatctl agent add did not print a token" ;; esac
ctl agent list | grep -q "	Check Agent	owner@example.com	active" || fail "techatctl agent list did not list the agent"
ctl search rebuild | grep -q '^Indexed 0 messages' || fail "techatctl search rebuild failed"
ctl help | grep -q 'backup FILE' || fail "techatctl help did not list the commands"
[ "$(ctl version)" = "$version" ] || fail "techatctl version did not print $version"
# status ARGS...: techatctl's exit status, and its standard output and error.
status() {
  st=0
  compose exec -T techat techatctl "$@" >"$scratch/ctl.out" 2>"$scratch/ctl.err" </dev/null || st=$?
  echo "$st"
}
for args in "" "--help" "bogus" "agent" "backup" "restore file --forc"; do
  # Word splitting of $args is meant: each is a list of arguments.
  # shellcheck disable=SC2086
  [ "$(status $args)" = "2" ] || fail "techatctl $args did not exit 2"
  [ ! -s "$scratch/ctl.out" ] && grep -q '^Usage: techatctl' "$scratch/ctl.err" ||
    fail "techatctl $args did not print the usage on standard error alone"
done
[ "$(status agent revoke 999)" = "1" ] || fail "a failing techatctl did not exit 1"
[ "$(wc -l <"$scratch/ctl.err" | tr -d ' ')" = "1" ] || fail "a failing techatctl said more than one line"
# With no data folder named (a bare release): help and version still run,
# any other command says so in one sentence, and no crash dump is left.
bare() { compose exec -T -e TECHAT_DATA= --workdir /tmp techat techatctl "$@"; }
bare help | grep -q 'backup FILE' || fail "techatctl help did not run without TECHAT_DATA"
[ "$(bare version)" = "$version" ] || fail "techatctl version did not run without TECHAT_DATA"
st=0
bare members list >"$scratch/ctl.out" 2>"$scratch/ctl.err" </dev/null || st=$?
[ "$st" = "1" ] && [ ! -s "$scratch/ctl.out" ] && [ "$(wc -l <"$scratch/ctl.err" | tr -d ' ')" = "1" ] &&
  grep -q '^TECHAT_DATA is not set' "$scratch/ctl.err" ||
  fail "techatctl members list without TECHAT_DATA did not refuse in one sentence: $(cat "$scratch/ctl.err")"
compose exec -T techat test ! -e /tmp/erl_crash.dump || fail "techatctl without TECHAT_DATA left a crash dump"
push_key="$(ctl push-keys)"
[ "${#push_key}" = "87" ] || fail "techatctl push-keys did not print the public key: $push_key"
[ "$(compose exec -T techat stat -c '%a %U' /data/push_keys.json)" = "600 techat" ] ||
  fail "the push keys are not 0600 and the app's own"
compose exec -T techat grep -q "$push_key" /data/push_keys.json || fail "techatctl push-keys printed another key"

step "techatctl: reset links, invites and owners from the terminal"
reset_link="$(ctl reset-link --email owner@example.com)"
case "$reset_link" in */reset-password\?token=*) ;; *) fail "techatctl reset-link did not print a reset link: $reset_link" ;; esac
curl -sS "$base/reset-password?token=${reset_link##*token=}" | grep -q 'Choose a new password' ||
  fail "the reset link from techatctl does not open the reset page"
invite_link="$(ctl invite)"
case "$invite_link" in */invite\?token=*) ;; *) fail "techatctl invite did not print an invite link: $invite_link" ;; esac
ctl members list | grep -q "	Check Owner	owner@example.com	owner	active$" ||
  fail "techatctl members list did not list the owner"
[ "$(status members member --email owner@example.com)" = "1" ] ||
  fail "techatctl took the owner role from the last owner"
grep -q 'last active owner' "$scratch/ctl.err" || fail "techatctl members member said: $(cat "$scratch/ctl.err")"

step "the installed web app's files are served from the root"
[ "$(curl -sS -o /dev/null -w '%{http_code} %{content_type}' "$base/sw.js")" = "200 text/javascript; charset=utf-8" ] ||
  fail "/sw.js is not served as JavaScript"
[ "$(curl -sS -o /dev/null -w '%{http_code} %{content_type}' "$base/manifest.webmanifest")" = "200 application/manifest+json; charset=utf-8" ] ||
  fail "/manifest.webmanifest is not served as a manifest"

# The agent joins general, and the owner sets a photo: a real upload,
# stored and served by the app, made through the same context the page uses.
photo_id="$(elixir '
  alias Techat.Repo
  alias Techat.Accounts.{Agents, Member, Scope}
  owner = Repo.get_by!(Member, email: "owner@example.com")
  scope = Scope.for_member(owner)
  agent = Repo.get_by!(Member, name: "Check Agent", kind: "agent")
  {:ok, _} = Agents.add_to_room(scope, agent.id, Repo.get_by!(Techat.Chat.Room, slug: "general").id)
  png = <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", 64::32, 64::32, 8, 6, 0, 0, 0, 0::32, 0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>
  File.write!("/data/check-photo.png", png)
  {:ok, member} = Techat.Uploads.set_photo(scope, owner.id, %{path: "/data/check-photo.png", name: "me.png"})
  File.rm!("/data/check-photo.png")
  IO.puts(member.photo_id)
' | tail -n 1)"
case "$photo_id" in '' | *[!0-9]*) fail "could not set a photo: $photo_id" ;; esac

step "sign in with curl; post and read through the API with the agent's token"
sign_in
[ "$(visit "$base/photos/$photo_id")" = "200" ] || fail "the photo was not served"
cp "$scratch/page.html" "$scratch/photo-before"
# The JSON body in a variable, never inside "$( )": bash 3.2 brace-expands
# a "{a, b}" there and sends broken JSON.
body='{"body": "Written before the backup", "work_label": "check"}'
[ "$(api -H 'Content-Type: application/json' -d "$body" "$base/api/rooms/general/messages")" = "201" ] || fail "posting through the API did not answer 201"
[ "$(api "$base/api/rooms/general/messages")" = "200" ] || fail "reading through the API did not answer 200"
grep -q '"body":"Written before the backup"' "$scratch/api.json" || fail "the message did not read back"

step "back up while it runs, to standard output"
compose exec -T techat techatctl backup - >"$scratch/backup.tar.gz" 2>"$scratch/backup.err" ||
  fail "techatctl backup failed: $(cat "$scratch/backup.err")"
grep -q '^Backed up 2 members, 1 room, 1 message and 1 upload to standard output\.$' "$scratch/backup.err" ||
  fail "techatctl backup said: $(cat "$scratch/backup.err")"
tar -tzf "$scratch/backup.tar.gz" >"$scratch/backup.list" || fail "the backup is not a .tar.gz"
grep -q '^manifest.json$' "$scratch/backup.list" && grep -q '^techat.db$' "$scratch/backup.list" &&
  grep -q '^uploads/' "$scratch/backup.list" && grep -q '^secret_key_base$' "$scratch/backup.list" &&
  grep -q '^push_keys.json$' "$scratch/backup.list" ||
  fail "the backup lacks the manifest, the database, the uploads, the secret or the push keys"
grep -q '^tmp/' "$scratch/backup.list" && fail "the backup holds the upload temp folder"
ctl backup /data/kept.tar.gz >/dev/null || fail "techatctl backup FILE failed"
[ "$(compose exec -T techat stat -c '%a' /data/kept.tar.gz)" = "600" ] || fail "a backup file is readable by others"

step "change the data"
body='{"body": "Written after the backup"}'
[ "$(api -H 'Content-Type: application/json' -d "$body" "$base/api/rooms/general/messages")" = "201" ] || fail "posting after the backup failed"
elixir '
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  owner = Repo.get_by!(Member, email: "owner@example.com")
  {:ok, _} = Techat.Uploads.remove_photo(Scope.for_member(owner), owner.id)
' >/dev/null
[ "$(visit "$base/photos/$photo_id")" = "404" ] || fail "the removed photo was still served"

step "restore refuses while the app serves, then restores once it is stopped"
st=0
compose exec -T techat techatctl restore - --force <"$scratch/backup.tar.gz" >"$scratch/restore.out" 2>&1 || st=$?
[ "$st" = "1" ] || fail "restore while the app was serving exited $st, not 1"
grep -q 'techat is running' "$scratch/restore.out" || fail "restore while serving said: $(cat "$scratch/restore.out")"
compose stop techat >/dev/null
compose run --rm -T --no-deps techat techatctl restore - <"$scratch/backup.tar.gz" >"$scratch/restore.out" 2>&1 &&
  fail "restore over existing data ran without --force"
grep -q 'pass --force' "$scratch/restore.out" || fail "restore without --force said: $(cat "$scratch/restore.out")"
compose run --rm -T --no-deps techat techatctl restore - --force <"$scratch/backup.tar.gz" \
  >"$scratch/restore.out" 2>"$scratch/restore.err" ||
  fail "restore failed: $(cat "$scratch/restore.out" "$scratch/restore.err")"
# Only the documented lines: nothing at all on standard error.
[ ! -s "$scratch/restore.err" ] || fail "a successful restore wrote to standard error: $(cat "$scratch/restore.err")"
grep -q "^Restored 2 members, 1 room, 1 message and 1 upload from a backup made by techat $version at " "$scratch/restore.out" ||
  fail "restore said: $(cat "$scratch/restore.out")"
grep -q 'What it replaced is in /data/before-restore-' "$scratch/restore.out" || fail "restore kept no copy of what it replaced"
compose start techat >/dev/null
wait_healthy "$container"

step "a restore ended part way: a status that says so, no start until restore --undo (#211)"
compose stop techat >/dev/null
# While one runs, no command opens the database. Its archive never comes.
compose run -d -T --no-deps --name "$cut_container" techat sh -c \
  'mkfifo /tmp/archive && { sleep 600 >/tmp/archive & } && exec techatctl restore - --force </tmp/archive' >/dev/null ||
  fail "a restore could not be started"
tries=0
until docker exec "$cut_container" sh -c 'ls -d /data/.restore-*' >/dev/null 2>&1; do
  tries=$((tries + 1))
  [ "$tries" -lt 60 ] || fail "the restore never began: $(docker logs "$cut_container" 2>&1)"
  sleep 0.5
done
docker exec "$cut_container" techatctl members list >"$scratch/cut.out" 2>&1 && fail "a command ran beside a restore"
grep -q 'A restore is running' "$scratch/cut.out" || fail "a command beside a restore said: $(cat "$scratch/cut.out")"
docker rm -f "$cut_container" >/dev/null
# Any command that waits, for input or for its reader, stops at once too.
# Its shell command, what shows that it has begun, and its name.
stops() {
  for signal in TERM INT; do
    compose run -d -T --no-deps --name "$cut_container" techat sh -c "$1" >/dev/null || fail "$3 could not be started"
    tries=0
    until docker exec "$cut_container" sh -c "$2" >/dev/null 2>&1; do
      tries=$((tries + 1))
      [ "$tries" -lt 60 ] || fail "$3 never began: $(docker logs "$cut_container" 2>&1)"
      sleep 0.5
    done
    sleep 1
    began="$(date +%s%N)"
    docker kill -s "$signal" "$cut_container" >/dev/null
    st="$(timeout 10 docker wait "$cut_container")" || fail "$3 did not end within 10 seconds of SIG$signal"
    ended="$(date +%s%N)"
    echo "   $3, SIG$signal: $(((ended - began) / 1000000)) ms"
    [ "$st" = "143" ] || fail "$3 ended by SIG$signal exited $st, not 143"
    docker logs "$cut_container" 2>&1 | grep -q 'techatctl was stopped before it finished' ||
      fail "$3 ended by SIG$signal said: $(docker logs "$cut_container" 2>&1)"
    docker rm "$cut_container" >/dev/null
  done
}
stops 'mkfifo /tmp/in && { sleep 600 >/tmp/in & } && exec techatctl restore - --force </tmp/in' \
  'ls -d /data/.restore-*' "a restore waiting for its archive"
stops 'mkfifo /tmp/in && { sleep 600 >/tmp/in & } && exec techatctl owner --name N --email n@example.com </tmp/in' \
  'grep -q beam /proc/[0-9]*/comm' "owner waiting for the password"
# The pipe is full before it writes, however small the backup is.
stops 'mkfifo /tmp/out && { sleep 600 </tmp/out & } && head -c 65536 /dev/zero >/tmp/out && exec techatctl backup - >/tmp/out' \
  'ls /data/.backup-*/backup.tar.gz' "a backup nobody reads"
# A signal at any moment of the start counts: the VM loses one that comes
# before it is ready, on Linux some 40 to 150 ms after the command began.
began="$(date +%s)"
# The script is run by the image's own sh (dash), and by bash as sh, as it is
# on many systems.
docker run --rm --tmpfs /data:uid=10001,mode=700 "$image" sh -c '
  mkdir /tmp/bash && ln -s /bin/bash /tmp/bash/sh
  for sh in /bin/sh /tmp/bash/sh; do for command in "restore - --force" "owner --name N --email n@example.com"; do
    lost="" delay=0
    while [ "$delay" -le 500 ]; do
      mkfifo /tmp/in
      sleep 60 >/tmp/in & open=$!
      "$sh" /app/bin/techatctl $command </tmp/in >/tmp/out 2>&1 & pid=$!
      sleep "$(printf "0.%03d" "$delay")"
      kill -TERM "$pid"
      { sleep 10; kill -KILL "$pid"; } 2>/dev/null & limit=$!
      st=0; wait "$pid" || st=$?
      kill "$limit" "$open" 2>/dev/null
      rm /tmp/in
      [ "$st" = 143 ] || { lost="$lost $delay ms (status $st),"; echo "at $delay ms it said:"; cat /tmp/out; }
      delay=$((delay + 20))
    done
    echo "$sh, $command:${lost:- none lost}"
  done; done' >"$scratch/sweep.out" 2>&1 || fail "the stops could not be tried: $(cat "$scratch/sweep.out")"
[ "$(grep -c ': none lost$' "$scratch/sweep.out")" = "4" ] || fail "stops were lost: $(cat "$scratch/sweep.out")"
echo "   a stop 0 to 500 ms after the start, 26 of each of 2 commands in 2 shells: none lost ($(($(date +%s) - began)) s)"
# Started with one of the three closed: the status is the command's, and none is
# still at work when the script has ended.
docker run --rm --tmpfs /data:uid=10001,mode=700 "$image" sh -c '
  mkdir /tmp/bash && ln -s /bin/bash /tmp/bash/sh
  ctl=/app/bin/techatctl
  echo "a long pass phrase" | "$ctl" owner --name N --email n@example.com && "$ctl" backup /tmp/b || exit
  ended() {
    st=$?
    for of in /proc/[0-9]*/comm; do ! grep -qs beam "$of" || st="$st, still at work"; done
    echo "$1: $st"
  }
  for sh in /bin/sh /tmp/bash/sh; do
    "$sh" "$ctl" restore - --force </tmp/b 2>&-; ended "restore, no error output"
    "$sh" "$ctl" restore - --force </tmp/b >&-; ended "restore, no output"
    "$sh" "$ctl" restore - --force <&-; ended "restore, no input"
    "$sh" "$ctl" owner --name N --email n@example.com <&-; ended "owner, no input"
    "$sh" "$ctl" members list <&- 2>&-; ended "members, no input"
    "$sh" "$ctl" backup - >&-; ended "backup, no output"
  done' >"$scratch/closed.out" 2>&1 || fail "closed ends could not be tried: $(cat "$scratch/closed.out")"
for want in "restore, no error output: 0" "restore, no output: 0" "restore, no input: 1" "owner, no input: 1" \
  "members, no input: 0" "backup, no output: 1"; do
  [ "$(grep -cxF "$want" "$scratch/closed.out")" = "2" ] || fail "not twice \"$want\": $(cat "$scratch/closed.out")"
done
# As a restore leaves it when killed once the database had moved out.
compose run --rm -T --no-deps techat sh -c '
  kept=/data/before-restore-20260101T000000Z-00000000
  mkdir "$kept" && mv /data/techat.db "$kept/" &&
  echo "{\"staging\": \".restore-0000000000000000\", \"out\": [\"techat.db\"], \"in\": [\"techat.db\"]}" >"$kept/.swap.json"' ||
  fail "a killed restore could not be set up"
st=0
compose run --rm -T --no-deps techat >"$scratch/refused.out" 2>&1 || st=$?
[ "$st" = "1" ] || fail "techat on a half restored folder exited $st, not 1: $(cat "$scratch/refused.out")"
grep -q '^techat: refused: A restore was cut short .*techatctl restore --undo' "$scratch/refused.out" ||
  fail "techat on a half restored folder said: $(cat "$scratch/refused.out")"
compose run --rm -T --no-deps techat sh -c '[ ! -e /data/techat.db ]' || fail "the refused start made a database"
compose run --rm -T --no-deps techat techatctl restore --undo >"$scratch/restore.out" 2>&1 ||
  fail "restore --undo failed: $(cat "$scratch/restore.out")"
grep -q 'put back as it was' "$scratch/restore.out" || fail "restore --undo said: $(cat "$scratch/restore.out")"
compose start techat >/dev/null
wait_healthy "$container"

step "the earlier data is back, the uploaded file included; the secret is unchanged"
[ "$(compose exec -T techat sha256sum /data/secret_key_base)" = "$secret_before" ] || fail "the secret changed"
[ "$(ctl push-keys)" = "$push_key" ] || fail "the push key changed"
[ "$(api "$base/api/rooms/general/messages")" = "200" ] || fail "reading after the restore did not answer 200"
grep -q '"body":"Written before the backup"' "$scratch/api.json" || fail "the earlier message is not back"
grep -q 'Written after the backup' "$scratch/api.json" && fail "the later message survived the restore"
sign_in
[ "$(visit "$base/photos/$photo_id")" = "200" ] || fail "the photo is not back"
cmp -s "$scratch/page.html" "$scratch/photo-before" || fail "the photo came back with other bytes"

step "an image posted through the API gets a thumbnail, made inside the image (#102)"
# A real 300 by 200 PNG, written with Python's own zlib.
python3 - "$scratch/check.png" <<'PY'
import struct, sys, zlib
w, h = 300, 200
raw = b"".join(b"\x00" + b"".join(bytes((x % 256, y % 256, 128)) for x in range(w)) for y in range(h))
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
[ "$(api -F "file=@$scratch/check.png" "$base/api/rooms/general/files")" = "201" ] || fail "attaching an image through the API did not answer 201: $(cat "$scratch/api.json")"
file_id="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["files"][0]["id"])' "$scratch/api.json")"
tries=0
thumb_url=""
while [ -z "$thumb_url" ]; do
  tries=$((tries + 1))
  [ "$tries" -le 30 ] || fail "no thumbnail_url after 30s: $(cat "$scratch/api.json")"
  [ "$(api "$base/api/files/$file_id")" = "200" ] || fail "GET /api/files/$file_id did not answer 200"
  thumb_url="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("thumbnail_url") or "")' "$scratch/api.json")"
  [ -n "$thumb_url" ] || sleep 1
done
# The address names the server's public origin; fetch it on this port.
thumb_path="/${thumb_url#*://*/}"
curl -sS -D "$scratch/thumb.headers" -o "$scratch/thumb.webp" "$base$thumb_path" || fail "could not fetch the thumbnail"
grep -qi '^content-type: image/webp' "$scratch/thumb.headers" || fail "the thumbnail is not served as image/webp"
[ "$(head -c 4 "$scratch/thumb.webp")" = "RIFF" ] && [ "$(dd if="$scratch/thumb.webp" bs=1 skip=8 count=4 2>/dev/null)" = "WEBP" ] ||
  fail "the thumbnail is not a WebP"
ctl uploads thumbnails >"$scratch/backfill.out" || fail "techatctl uploads thumbnails failed"
grep -q '^Made 0 thumbnails\.' "$scratch/backfill.out" || fail "the backfill said: $(cat "$scratch/backfill.out")"

step "twelve 16-megapixel progressive JPEGs: the server's memory comes back (#168)"
# The costliest image the default decode budget lets through: its decoder
# holds about 48 MB until the image is freed. Made inside the image with
# the libvips it ships, so the check needs nothing on this machine.
elixir '
  alias Vix.Vips.{Image, Operation}
  {:ok, noise} = Operation.gaussnoise(4000, 4000, mean: 128.0, sigma: 20.0)
  {:ok, rgb} = Operation.bandjoin([noise, noise, noise])
  {:ok, rgb} = Operation.cast(rgb, :VIPS_FORMAT_UCHAR)
  :ok = Image.write_to_file(rgb, "/data/memory-check.jpg[Q=75,interlace]")
' >/dev/null || fail "could not make the progressive JPEG"
compose exec -T techat cat /data/memory-check.jpg >"$scratch/progressive.jpg"
compose exec -T techat rm /data/memory-check.jpg
# server_kb FIELD: VmRSS or VmHWM of the server's VM (the oldest beam.smp
# in the container; a command run with exec is younger), in kB.
server_kb() {
  compose exec -T techat sh -c '
    pid="$(for p in /proc/[0-9]*; do [ "$(cat "$p/comm" 2>/dev/null)" = beam.smp ] && echo "${p#/proc/}"; done | sort -n | head -n 1)"
    sed -n "s/^$1:[[:space:]]*\([0-9]*\) kB/\1/p" "/proc/$pid/status"' sh "$1"
}
rss_before="$(server_kb VmRSS)"
case "$rss_before" in '' | *[!0-9]*) fail "could not read the server's memory: $rss_before" ;; esac
i=0
while [ "$i" -lt 12 ]; do
  i=$((i + 1))
  [ "$(api -F "file=@$scratch/progressive.jpg" "$base/api/rooms/general/files")" = "201" ] ||
    fail "posting progressive JPEG $i did not answer 201: $(cat "$scratch/api.json")"
  file_id="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["files"][0]["id"])' "$scratch/api.json")"
  tries=0
  until [ "$(api "$base/api/files/$file_id")" = "200" ] &&
    python3 -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1])).get("thumbnail_url") else 1)' "$scratch/api.json"; do
    tries=$((tries + 1))
    [ "$tries" -le 30 ] || fail "progressive JPEG $i got no thumbnail in 30s: $(cat "$scratch/api.json")"
    sleep 1
  done
done
peak=$(($(server_kb VmHWM) - rss_before))
# Within a minute, the server is back within 40 MB of where it started
# (before #168 each of these kept about 48 MB for good).
tries=0
while grown=$(($(server_kb VmRSS) - rss_before)) && [ "$grown" -ge 40960 ]; do
  tries=$((tries + 1))
  [ "$tries" -le 60 ] || fail "the server kept $((grown / 1024)) MB after twelve thumbnails (more than 40 MB)"
  sleep 1
done
# One thumbnail at a time, about 64 MB at most while it is made; with the
# upload and the room's work beside it, never past 128 MB.
[ "$peak" -lt 131072 ] || fail "the server peaked $((peak / 1024)) MB above where it started (128 MB allowed)"
echo "   memory: started at $((rss_before / 1024)) MB, peaked $((peak / 1024)) MB above it, ended $((grown / 1024)) MB above it"

step "behind a proxy that ends HTTPS (PHX_HOST=chat.example.com, the network trusted)"
PHX_HOST=chat.example.com TECHAT_TRUSTED_PROXIES="$TECHAT_SUBNET" compose up -d techat >/dev/null 2>&1
container="$(compose ps -q techat)"
wait_healthy "$container"
curl -sS -D "$scratch/headers" -o /dev/null -w '%{http_code}' -H 'Host: chat.example.com' \
  -H 'X-Forwarded-Proto: https' "$base/sign-in" >"$scratch/status"
[ "$(cat "$scratch/status")" = "200" ] || fail "behind the proxy /sign-in answered $(cat "$scratch/status"), not 200"
grep -qi '^set-cookie: _techat_key=.*; secure' "$scratch/headers" || fail "the session cookie is not Secure"
grep -qi '^set-cookie: _techat_key=.*; HttpOnly' "$scratch/headers" || fail "the session cookie is not HttpOnly"
grep -qi '^set-cookie: _techat_key=.*; SameSite=Lax' "$scratch/headers" || fail "the session cookie is not SameSite=Lax"
grep -qi '^strict-transport-security: max-age=' "$scratch/headers" || fail "no HSTS header"
grep -qi "^content-security-policy: default-src 'self'" "$scratch/headers" || fail "no Content-Security-Policy"
grep -i '^content-security-policy:' "$scratch/headers" | grep -q "worker-src 'self'" ||
  fail "the Content-Security-Policy does not allow the service worker"
grep -i '^content-security-policy:' "$scratch/headers" | grep -q "manifest-src 'self'" ||
  fail "the Content-Security-Policy does not allow the manifest"
# A tunnel that speaks plain HTTP and sends no forwarded header: still no redirect.
[ "$(curl -sS -o /dev/null -w '%{http_code}' -H 'Host: chat.example.com' "$base/sign-in")" = "200" ] ||
  fail "plain HTTP behind the tunnel did not answer 200 (a redirect would loop)"
[ "$(curl -sS -o /dev/null -w '%{http_code}' "$base/dev/dashboard")" = "404" ] || fail "the LiveDashboard is in the release"

[ "$(socket https://chat.example.com chat.example.com)" = "101" ] || fail "the live socket refused the public origin"
[ "$(socket https://evil.example.org chat.example.com)" = "403" ] || fail "the live socket accepted another origin"
[ "$(socket "http://127.0.0.1:$port" chat.example.com)" = "403" ] ||
  fail "on a public name the live socket accepted a loopback origin"

step "a setting that cannot work stops the start, naming the variable"
st=0
docker run --rm -e PHX_HOST=https://chat.example.com "$image" >"$scratch/bad.out" 2>&1 || st=$?
[ "$st" != "0" ] || fail "the release started with PHX_HOST=https://chat.example.com"
grep -q 'PHX_HOST must be the bare host name' "$scratch/bad.out" || fail "a bad PHX_HOST said: $(head -c 400 "$scratch/bad.out")"

step "a release on an older database migrates it; SECRET_KEY_BASE set means no secret file"
docker volume create "$spare_volume" >/dev/null
given_secret="$(python3 -c 'import secrets; print(secrets.token_urlsafe(48))')"
docker run --rm -e SECRET_KEY_BASE="$given_secret" -v "$spare_volume:/data" "$image" techat eval '
  Application.ensure_loaded(:techat)
  {:ok, _, _} = Ecto.Migrator.with_repo(Techat.Repo, &Ecto.Migrator.run(&1, :up, to: 20261130093842, log: false))
' >/dev/null || fail "could not make an older database"
docker run -d --name "$spare_container" -e SECRET_KEY_BASE="$given_secret" -v "$spare_volume:/data" "$image" >/dev/null
wait_healthy "$spare_container"
docker exec "$spare_container" techat eval '
  Application.ensure_loaded(:techat)
  {:ok, latest, _} = Ecto.Migrator.with_repo(Techat.Repo, fn repo ->
    Ecto.Adapters.SQL.query!(repo, "SELECT max(version) FROM schema_migrations").rows
  end)
  IO.puts(inspect(latest))
' >"$scratch/latest" || fail "could not read the migrated database"
want="$(ls priv/repo/migrations | sed -n 's/^\([0-9]*\)_.*/\1/p' | sort | tail -n 1)"
[ "$(cat "$scratch/latest")" = "[[$want]]" ] || fail "the older database was migrated to $(cat "$scratch/latest"), not $want"
docker exec "$spare_container" test -e /data/secret_key_base && fail "a secret file was written though SECRET_KEY_BASE was set"

# built_private WHAT: builds the image from the copy in $scratch/private and
# uses it, on an empty data folder and then on the same one in use.
built_private() {
  docker build --quiet --build-arg TECHAT_VERSION="$version" -t "$private" "$scratch/private" >/dev/null ||
    fail "$1: the image did not build"
  docker volume create "$private" >/dev/null
  private_server "$1"
  printf '%s\n' "$password" | private_ctl owner --name "Check Owner" --email owner@example.com >"$scratch/private.out" 2>&1 ||
    fail "$1: techatctl owner said: $(cat "$scratch/private.out")"
  private_ctl migrate >"$scratch/private.out" 2>&1 </dev/null || fail "$1: techatctl migrate said: $(cat "$scratch/private.out")"
  private_ctl backup - >"$scratch/private.tar.gz" 2>"$scratch/private.out" </dev/null ||
    fail "$1: techatctl backup said: $(cat "$scratch/private.out")"
  tar -tzf "$scratch/private.tar.gz" | grep '^techat.db$' >/dev/null || fail "$1: the backup lacks the database"
  docker rm -f "$private" >/dev/null
  private_server "$1"
  private_ctl members list </dev/null | grep "	Check Owner	" >/dev/null || fail "$1: the owner is gone after a new start"
  [ "$(docker exec "$private" stat -c '%a %U' /data /data/secret_key_base | tr '\n' ' ')" = "700 techat 600 techat " ] ||
    fail "$1: the data folder or the secret is not the app's alone"
  # The app's user can read every file of the release and change none.
  found="$(docker exec "$private" find /app ! -type l \( ! -readable -o -writable \) 2>&1)"
  [ -z "$found" ] || fail "$1: the app's user cannot read, or can change: $found"
  # And run every script, also from a shell in the container.
  found="$(docker exec "$private" find /app/bin -type f ! -name '*.bat' ! -executable 2>&1)"
  [ -z "$found" ] || fail "$1: the app's user cannot run: $found"
  docker rm -f "$private" >/dev/null
  docker volume rm "$private" >/dev/null
  # The backup, into a new data folder.
  docker volume create "$private" >/dev/null
  docker run --rm -i -v "$private:/data" "$private" techatctl restore - \
    <"$scratch/private.tar.gz" >"$scratch/private.out" 2>&1 ||
    fail "$1: techatctl restore said: $(cat "$scratch/private.out")"
  private_server "$1, restored"
  private_ctl members list </dev/null | grep "	Check Owner	" >/dev/null || fail "$1: the restored data has no owner"
  docker rm -f "$private" >/dev/null
  docker volume rm "$private" >/dev/null
  docker image rm -f "$private" >/dev/null
}
private_server() {
  docker run -d --name "$private" -v "$private:/data" "$private" >/dev/null
  sleep 3
  [ "$(docker inspect -f '{{.State.Running}}' "$private")" = "true" ] ||
    fail "$1: the server ended at once: $(docker logs "$private" 2>&1 | tail -n 5)"
  wait_healthy "$private"
}
private_ctl() { docker exec -i "$private" techatctl "$@"; }

step "built from a checkout updated under umask 077: the changed files are private, the folders are not"
mkdir "$scratch/private"
cp -R Dockerfile .dockerignore mix.exs mix.lock VERSION config lib priv assets rel "$scratch/private/"
(cd "$scratch/private" && find config/runtime.exs lib priv assets rel -type f -exec chmod go-rwx {} +)
built_private "after an update under umask 077"

step "built from a checkout cloned under umask 077: every file and folder is private"
chmod -R go-rwx "$scratch/private"
built_private "after a clone under umask 077"

step "a full disk: the server and every command say so in one sentence (#219)"
# Out of bytes, and out of files: SQLite has other words for the second.
for limit in size=3m size=30m,nr_inodes=60; do
  case "$limit" in *inodes*) full_of=files ;; *) full_of=bytes ;; esac
  st=0
  docker run --rm -e FULL_OF="$full_of" --tmpfs "/data:uid=10001,mode=700,$limit" "$image" sh -c '
    techatctl migrate >/dev/null || exit 9
    if [ "$FULL_OF" = bytes ]; then cat /dev/zero >/data/fill 2>/dev/null
    else i=0; while [ "$i" -lt 100 ] && touch "/data/f$i" 2>/dev/null; do i=$((i + 1)); done; fi
    for command in "migrate" "members list" "invite" "restore /none --force" "backup /tmp/b.tar.gz"; do
      echo "== $command"; techatctl $command </dev/null; echo "status $?"
    done
    echo "== server"; exec /app/bin/server' >"$scratch/full.out" 2>&1 || st=$?
  [ "$st" = "1" ] || fail "techat on a full disk ($limit) exited $st: $(cat "$scratch/full.out")"
  [ "$(grep -c 'the disk that holds /data.* is full' "$scratch/full.out")" = "6" ] ||
    fail "on a full disk ($limit) techat said: $(cat "$scratch/full.out")"
  [ "$(grep -c '^status 1$' "$scratch/full.out")" = "5" ] || fail "a command on a full disk ($limit): $(cat "$scratch/full.out")"
done

step "a disk that fills during a restore: said in one sentence, nothing changed, nothing left behind"
# Two backups of 2 MB in one file, and 1 MB of room: too little for what
# arrives on standard input, and for the one that is copied out of the file.
docker run --rm --tmpfs "/data:uid=10001,mode=700,size=16m" "$image" sh -c '
  techatctl migrate >/dev/null || exit 9
  head -c 2000000 /dev/urandom >/data/push_keys.json
  { techatctl backup - && techatctl backup -; } >/tmp/two 2>/dev/null || exit 8
  cat /dev/zero >/data/fill 2>/dev/null
  truncate -s "-1000000" /data/fill
  sums() { find /data -type f ! -name "*.lock" -exec sha256sum {} + | sort; }
  before="$(sums)"
  techatctl restore - --force --backup 2 </tmp/two; echo "status $?"
  techatctl restore /tmp/two --force --backup 2; echo "status $?"
  [ "$before" = "$(sums)" ] || echo "the data changed: $before, and now $(sums)"
  ls -A /data | grep "^\.restore-" || echo "nothing left"' >"$scratch/fills.out" 2>&1 ||
  fail "a disk that fills during a restore: $(cat "$scratch/fills.out")"
full="Nothing was restored: the disk that holds /data is full. Free some space, then try again."
[ "$(cat "$scratch/fills.out")" = "$(printf '%s\nstatus 1\n%s\nstatus 1\nnothing left' "$full" "$full")" ] ||
  fail "a disk that fills during a restore: $(cat "$scratch/fills.out")"

step "clean up"
cleanup
trap - EXIT
echo "docker-check: ok"
