#!/usr/bin/env bash
# Checks scripts/release-tag.sh, which the release workflow runs, against a
# scratch repository: a branch is refused, a missing tag is refused, a tag
# that disagrees with VERSION is refused, an older release does not take
# `latest`, the highest does, a pre-release never does, and a branch or
# other ref named like the tag does not change which VERSION is read.
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/release-tag.sh"
repo="$(mktemp -d "${TMPDIR:-/tmp}/techat-reltag.XXXXXX")"
# The bash of macOS ends with 0 when a variable is not set and there is a trap,
# so only a script that got to its last line has passed.
finished=""
cleanup() {
  local status=$?
  rm -rf "$repo"
  [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
  exit "$status"
}
trap cleanup EXIT
failures=0

git -C "$repo" init -q -b main
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
release() {
  printf '%s\n' "$1" > "$repo/VERSION"
  git -C "$repo" add VERSION
  git -C "$repo" commit -qm "$1" --allow-empty
  git -C "$repo" tag "v$1"
}

expect() { # expect WANT TAG: WANT is "refused" or the latest= value
  local want="$1" tag="$2" out
  if out="$(cd "$repo" && bash "$script" "$tag" 2>/dev/null)"; then
    got="$(printf '%s\n' "$out" | sed -n 's/^latest=//p')"
  else
    got=refused
  fi
  if [ "$got" = "$want" ]; then
    echo "  ok    $tag: $want"
  else
    echo "  FAIL  $tag: wanted $want, got $got" >&2
    failures=$((failures + 1))
  fi
}

release 1.0.0
expect refused main
expect refused v1.0
expect refused "v1.0.0;echo"
expect refused v9.9.9            # no such tag
expect true v1.0.0
release 1.1.0
expect false v1.0.0              # older than v1.1.0
expect true v1.1.0
release 1.2.0-rc1
expect false v1.2.0-rc1          # a pre-release never takes latest
expect true v1.1.0
release 1.2.0
expect true v1.2.0
expect false v1.2.0-rc1
release 1.10.0
expect true v1.10.0              # version order, not text order
expect false v1.2.0
# Another ref with the tag's name (git looks in refs/ before refs/tags/)
# pointing at a VERSION that disagrees: the tag's own VERSION decides.
release 3.0.0
printf '3.0.1\n' > "$repo/VERSION"
git -C "$repo" commit -qam other
git -C "$repo" update-ref refs/v3.0.0 HEAD
git -C "$repo" branch v3.0.0
expect true v3.0.0
# A tag whose VERSION file says something else.
printf '2.0.0\n' > "$repo/VERSION"
git -C "$repo" commit -qam mismatch
git -C "$repo" tag v2.0.1
expect refused v2.0.1

[ "$failures" -eq 0 ] || { echo "release-tag-test: $failures failed" >&2; exit 1; }
echo "release-tag-test: ok"
finished=yes
