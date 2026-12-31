#!/usr/bin/env bash
# connector-rehearse.sh FOLDER: asks GitHub what connector-publish.sh asks,
# before there is a tag to publish. A dry run of release.yml runs it, with
# GITHUB_REPOSITORY and a GH_TOKEN that may only read. It changes nothing. It
# plays two cases on the newest release: that release's own files, which must
# all be left alone, and the files of this build, which must be refused, as the
# signed Windows ones are never the same twice.
set -euo pipefail

fail() { echo "connector-rehearse: $*" >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/techat-rehearse.XXXXXX")"
# The bash of macOS ends with 0 when a variable is not set and there is a trap,
# so only a script that got to its last line has passed.
finished=""
cleanup() {
  local status=$?
  rm -rf "$work"
  [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
  exit "$status"
}
trap cleanup EXIT

folder="$1"
: "${GITHUB_REPOSITORY:?}"
publish="$(cd "$(dirname "$0")" && pwd)/connector-publish.sh"

TAG="$(gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq '[.[] | select(.draft | not)][0].tag_name')"
# Found another way than connector-publish.sh does. An annotated tag has a
# second line, and that one is the commit.
SHA="$(git ls-remote "https://github.com/$GITHUB_REPOSITORY" "refs/tags/$TAG" "refs/tags/$TAG^{}" | tail -n 1 | cut -f1)"
export TAG SHA
echo "The newest release is $TAG, commit $SHA."

echo "== Its own files again: all are left alone"
gh release download "$TAG" -R "$GITHUB_REPOSITORY" --dir "$work/same" --pattern 'techat-connector-*' --pattern SHA256SUMS
bash "$publish" --dry-run "$work/same" | tee "$work/said"
grep -q 'would upload 0 of 7 files' "$work/said" || fail "the release's own files were not all left alone."

echo "== The files of this build: refused"
if bash "$publish" --dry-run "$folder" >"$work/said" 2>&1; then
  cat "$work/said"
  fail "other files were not refused."
fi
cat "$work/said"
grep -q 'are published already and differ:.*windows-amd64.zip.*windows-arm64.zip' "$work/said" ||
  fail "they were refused for another reason."

echo "== Latest"
latest="$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)" ||
  fail "GitHub did not say which release is Latest."
echo "GitHub says Latest is $latest."
echo "connector-rehearse: ok, nothing was uploaded or changed"
finished=yes
