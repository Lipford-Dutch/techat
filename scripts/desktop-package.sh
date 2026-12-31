#!/usr/bin/env bash
# desktop-package.sh: what release-desktop.yml packs and publishes is this
# version's. The build cache brings back what earlier versions built, so:
#
#   tag TAG        the commit checked out is the one TAG names. First, and
#                  again just before anything is uploaded. Nothing to check
#                  when TAG is empty: a dry run.
#   clean          removes the server releases, techat's own compiled code and
#                  the installers it brought back. After the cache step and
#                  before the build, on every run: a cache is not saved again
#                  once there is one for its key.
#   server FOLDER  FOLDER holds a server release of the version in VERSION,
#                  and of no other.
#   package FILE   FILE is there, is the only one of its kind in its folder,
#                  and holds that version, read by opening it: a Windows
#                  setup.exe, a macOS .app or .dmg, a .deb or an .AppImage.
#
# Refuses with one sentence on standard error and exit 1. Each kind of package
# is opened on its own system. Runs under bash 3.2, and Git's bash on Windows.
set -euo pipefail

cd "$(dirname "$0")/.."
fail() { echo "desktop-package: $*" >&2; exit 1; }
version="$(tr -d '[:space:]' < VERSION)"
[ -n "$version" ] || fail "VERSION is empty."

same() { # WHAT FOUND
  [ "$2" = "$version" ] || fail "$1 is version \"$2\", but VERSION says $version."
}

# What a pattern matches, by name and on one line; nothing when it matches none.
names() {
  local path found=""
  for path in "$@"; do
    [ ! -e "$path" ] || found="$found${found:+ }${path##*/}"
  done
  echo "$found"
}

# A run by hand builds the commit it was started on, whatever tag it is given.
tag() { # TAG
  local tagged
  [ -n "$1" ] || return 0
  # Asked, not fetched: that would change the history this clone has. For an
  # annotated tag the second line, NAME^{}, is the commit.
  tagged="$(git ls-remote origin "refs/tags/$1" "refs/tags/$1^{}")" || fail "the tags could not be read."
  tagged="$(awk -v tag="refs/tags/$1" '$2 == tag || $2 == tag "^{}" { id = $1 } END { print id }' <<<"$tagged")"
  [ -n "$tagged" ] || fail "there is no tag $1."
  [ "$tagged" = "$(git rev-parse HEAD)" ] ||
    fail "this is commit $(git rev-parse HEAD), but $1 is $tagged; start the run on the tag."
}

clean() {
  local folder
  # In techat's own folder `priv` may be a copy, where Windows refuses a link,
  # and what is deleted from the project would stay in it.
  for folder in _build/prod/rel _build/prod/lib/techat desktop/src-tauri/target/release/bundle; do
    if [ -e "$folder" ]; then
      echo "desktop-package: removing $folder, which the cache brought back:"
      find "$folder" -name 'techat-[0-9]*' -o -name 'techat_*' -o -type d -name '*.app' -prune
      # On Windows this ended with an error, and no message, on techat's
      # compiled code: most likely at the `priv` link in it, though that is
      # not proven. What counts is that the folder is gone.
      chmod -R u+w "$folder" 2>/dev/null || :
      rm -rf "$folder"
      [ ! -e "$folder" ] || fail "$folder could not be removed."
    else
      echo "desktop-package: no $folder to remove"
    fi
  done
  # Through a link, that could have been the project's own.
  git diff --quiet HEAD -- priv || fail "files in priv were removed too."
}

server() { # FOLDER
  local found
  [ -d "$1" ] || fail "there is no server release in $1."
  found="$(names "$1"/lib/techat-*)"
  [ "$found" = "techat-$version" ] || fail "$1/lib has \"$found\", and not just techat-$version."
  # One folder for each version, beside a few files.
  found="$(cd "$1/releases" && for f in */; do echo "${f%/}"; done | tr '\n' ' ')"
  [ "$found" = "$version " ] || fail "$1/releases has \"${found% }\", and not just $version."
  # What `bin/techat` starts: "<erts version> <release version>".
  same "what $1 starts" "$(tr -d '\r' < "$1/releases/start_erl.data" | cut -d' ' -f2)"
}

exe_version() { # FILE
  # shellcheck disable=SC2016
  FILE="$(cygpath -w "$1")" powershell.exe -NoProfile -Command \
    '(Get-Item -LiteralPath $env:FILE).VersionInfo.ProductVersion' | tr -d '[:space:]'
}

plist_version() { # APP
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist"
}

# A macOS app, and the server release packed with it.
app() { # APP
  [ -d "$1" ] || fail "there is no $1."
  same "$1" "$(plist_version "$1")"
  server "$1/Contents/Resources/resources/release"
}

package() { # FILE
  local file="$1" kind found
  [ -e "$file" ] || fail "there is no $file; its folder has \"$(names "$(dirname "$file")"/*)\"."
  kind="${file##*.}"
  found="$(names "$(dirname "$file")"/*."$kind")"
  [ "$found" = "${file##*/}" ] ||
    fail "$(dirname "$file") has \"$found\", and not just ${file##*/}."

  open="$(mktemp -d)" mounted=false
  trap close EXIT
  case "$kind" in
    exe)
      same "$file" "$(exe_version "$file")"
      7z x -y "-o$(cygpath -w "$open")" "$(cygpath -w "$file")" >/dev/null
      same "the app in $file" "$(exe_version "$open/techat-desktop.exe")"
      server "$open/resources/release"
      ;;
    app) app "$file" ;;
    dmg)
      hdiutil attach -quiet -nobrowse -readonly -mountpoint "$open" "$file"
      mounted=true
      app "$open/techat.app"
      ;;
    deb)
      same "$file" "$(dpkg-deb -f "$file" Version)"
      dpkg-deb -x "$file" "$open"
      server "$open/usr/lib/techat/resources/release"
      ;;
    AppImage)
      # It names no version itself; the server release in it does.
      cp "$file" "$open/image"
      chmod +x "$open/image"
      (cd "$open" && ./image --appimage-extract >/dev/null)
      server "$open/squashfs-root/usr/lib/techat/resources/release"
      ;;
    *) fail "$file is of no kind this can open." ;;
  esac
}

close() {
  [ "$mounted" = false ] || hdiutil detach -quiet -force "$open" || :
  chmod -R u+w "$open" 2>/dev/null || :
  rm -rf "$open"
}

case "${1:-}" in
  tag) tag "${2:-}" ;;
  clean) clean ;;
  server) server "$2" ;;
  package) package "$2" ;;
  *) fail "the first word is tag, clean, server or package." ;;
esac
echo "desktop-package: ok $version, $*"
