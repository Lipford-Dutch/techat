#!/usr/bin/env bash
# desktop-start-check.sh DEB APPIMAGE: installs and starts the Linux packages
# in plain containers of the systems we name, as somebody's computer would.
# release-desktop.yml runs it on every run, a dry run too. Needs Docker.
#
# The build machine has every library already, so a package that forgets to
# name one starts there, and does not on a newer Ubuntu (#279). So:
#
#   the .deb       is installed without recommended packages. Every program and
#                  library in it must find the libraries it needs, before
#                  anything else is installed that could bring them. Then the
#                  app is started, and its server must answer /healthz.
#   the AppImage   installs nothing and expects some libraries of a desktop.
#                  They are named below, and it is started in the same way.
#
# Names, not `rolling`: a new Ubuntu is taken up when somebody changes this
# line, not in the middle of a release. docs/PLAN.md says when.
set -euo pipefail

oldest=ubuntu:24.04
newest=ubuntu:26.10
debian=debian:13

# What an AppImage leaves to the system, and any Linux desktop has. A minimal
# Ubuntu desktop brings libgpg-error0 too, but a plain 26.10 container does not.
desktop_libraries="fontconfig libasound2t64 libegl1 libfribidi0 libgbm1 libgl1
  libgles2 libgmp10 libgpg-error0 libharfbuzz0b libwayland-client0
  libwayland-cursor0 libwayland-egl1 libx11-6 libx11-xcb1 libxcb-render0 libxcb-shm0"

fail() { echo "desktop-start-check: $*" >&2; exit 1; }

get() { # PACKAGE…
  # Apt's own output only when it fails.
  apt-get install -y -qq --no-install-recommends "$@" >/tmp/apt.log 2>&1 ||
    { cat /tmp/apt.log >&2; fail "$system: these could not be installed: $*"; }
}

# The programs and libraries that the package put on this system.
programs() {
  local file
  dpkg -L techat | while read -r file; do
    if [ -f "$file" ] && [ "$(head -c 4 "$file" | od -An -tx1 | tr -d ' ')" = 7f454c46 ]; then # ELF
      echo "$file"
    fi
  done
}

missing() { # FILE…
  local file
  for file in "$@"; do
    ldd "$file" 2>&1 | sed -n "s|^.*not found.*\$|$file: &|p"
  done
}

# Runs as an ordinary person who chose "this computer" before, so the app
# starts its own server at once instead of asking.
start() { # PROGRAM
  local app=com.lipforddutch.techat data port answer second
  mkdir -p "$HOME/.config/$app"
  echo '{"version": 1, "active_profile_id": "local"}' > "$HOME/.config/$app/server-profiles.json"
  data="$HOME/.local/share/$app"
  xvfb-run -a "$1" >"$HOME/app.log" 2>&1 &
  # The app itself gives up after 60 seconds.
  for second in $(seq 70); do
    sleep 1
    port="$(cat "$data/local-port" 2>/dev/null)" || continue
    answer="$(healthz "$port" 2>/dev/null)" || continue
    case "$answer" in
      "HTTP/1.1 200"*) echo "desktop-start-check: $system: $1 started, after $second seconds"; return 0 ;;
    esac
  done
  tail -n 40 "$HOME/app.log" "$data/logs/server.log" >&2 || :
  fail "$system: $1 was started, but its server did not answer."
}

# With bash alone: curl would bring libraries, and the app would use it to ask
# GitHub for updates.
healthz() { # PORT
  exec 3<>"/dev/tcp/127.0.0.1/$1"
  printf 'GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:%s\r\nConnection: close\r\n\r\n' "$1" >&3
  timeout 5 head -n 1 <&3
}

inside() { # KIND
  local files found
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq -o Acquire::Retries=3 >/tmp/apt.log 2>&1 || { cat /tmp/apt.log >&2; fail "$system: apt-get update"; }
  useradd -m person
  case "$1" in
    deb)
      get /packages/techat.deb
      mapfile -t files < <(programs)
      # The one that #279 was about, so this looks where it should.
      case "${files[*]}" in
        */priv/lib/crypto.so*) ;;
        *) fail "$system: Erlang's crypto.so is not among the .deb's files." ;;
      esac
      found="$(missing "${files[@]}")"
      [ -z "$found" ] || fail "$system: the .deb does not name every package it needs:
$found"
      echo "desktop-start-check: $system: the .deb's ${#files[@]} programs and libraries have all they need"
      program=techat-desktop
      ;;
    AppImage)
      # shellcheck disable=SC2086
      get $desktop_libraries
      install -m 755 /packages/techat.AppImage /usr/local/bin/techat.AppImage
      program=techat.AppImage
      ;;
  esac
  get xauth xvfb
  # A container has no FUSE, so the AppImage unpacks itself.
  exec setpriv --reuid person --regid person --init-groups \
    env HOME=/home/person APPIMAGE_EXTRACT_AND_RUN=1 bash "$0" --start "$system" "$program"
}

case "${1:-}" in
  --inside) system="$2"; inside "$3"; exit ;;
  --start) system="$2"; cd "$HOME"; start "$3"; exit ;;
esac

[ $# -eq 2 ] || fail "give it the .deb and the AppImage."
[ -f "$1" ] && [ -f "$2" ] || fail "$1 or $2 is not there."
deb="$(realpath "$1")"
image="$(realpath "$2")"
self="$(realpath "$0")"

check() { # SYSTEM KIND
  docker run --rm --init -v "$self:/check.sh:ro" -v "$deb:/packages/techat.deb:ro" \
    -v "$image:/packages/techat.AppImage:ro" "$1" bash /check.sh --inside "$1" "$2"
}
check "$oldest" deb
check "$newest" deb
check "$debian" deb
check "$oldest" AppImage
check "$newest" AppImage
echo "desktop-start-check: ok"
