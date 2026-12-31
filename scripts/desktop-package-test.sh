#!/usr/bin/env bash
# Checks the `tag` part of scripts/desktop-package.sh, which the desktop
# release workflow runs, in a whole clone and in shallow ones, as a workflow
# run has: the tag's own commit passes, another commit, a missing tag and a tag
# that was moved are refused, no tag is a dry run, and the clone keeps the
# history it had.
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/desktop-package.sh"
root="$(mktemp -d "${TMPDIR:-/tmp}/techat-deskpkg.XXXXXX")"
# The bash of macOS ends with 0 when a variable is not set and there is a trap,
# so only a script that got to its last line has passed.
finished=""
cleanup() {
  local status=$?
  rm -rf "$root"
  [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
  exit "$status"
}
trap cleanup EXIT
failures=0

check() { # check WHAT WANT GOT
  if [ "$2" = "$3" ]; then
    echo "  ok    $1: $2"
  else
    echo "  FAIL  $1: wanted $2, got $3" >&2
    failures=$((failures + 1))
  fi
}

origin="$root/origin"
git init -q -b main "$origin"
git -C "$origin" config user.email test@example.com
git -C "$origin" config user.name test
git -C "$origin" config commit.gpgsign false
git -C "$origin" config tag.gpgsign false
mkdir "$origin/scripts"
cp "$script" "$origin/scripts/"
for version in 1.0.0 1.1.0 1.2.0; do
  echo "$version" > "$origin/VERSION"
  git -C "$origin" add .
  git -C "$origin" commit -qm "$version"
  git -C "$origin" tag -a -m "$version" "v$version"
done
git -C "$origin" tag v1.2.0-plain   # not annotated

try() { # try CLONE TAG: ok or refused
  if bash "$root/$1/scripts/desktop-package.sh" tag "$2" >/dev/null 2>&1; then echo ok; else echo refused; fi
}
commits() { git -C "$root/$1" rev-list --count HEAD; }

# `some` has two commits of three: neither whole nor a workflow's one.
for clone in whole some shallow; do
  depth=()
  [ "$clone" != some ] || depth=(--depth 2)
  [ "$clone" != shallow ] || depth=(--depth 1)
  git clone -q ${depth[@]+"${depth[@]}"} "file://$origin" "$root/$clone"
  before="$(commits "$clone")"
  check "$clone: its own tag" ok "$(try "$clone" v1.2.0)"
  check "$clone: its own tag, not annotated" ok "$(try "$clone" v1.2.0-plain)"
  check "$clone: a pattern is no tag" refused "$(try "$clone" "v1.2.*")"
  check "$clone: another commit's tag" refused "$(try "$clone" v1.1.0)"
  check "$clone: a missing tag" refused "$(try "$clone" v9.9.9)"
  check "$clone: no tag" ok "$(try "$clone" "")"
  check "$clone: commits" "$before" "$(commits "$clone")"
done

git -C "$origin" commit -q --allow-empty -m later
git -C "$origin" tag -f -a -m moved v1.2.0 >/dev/null
for clone in whole some shallow; do
  check "$clone: a tag that was moved" refused "$(try "$clone" v1.2.0)"
done

[ "$failures" -eq 0 ] || { echo "desktop-package-test: $failures failed" >&2; exit 1; }
echo "desktop-package-test: ok"
finished=yes
