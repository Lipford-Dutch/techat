#!/usr/bin/env bash
# connector-publish.sh [--dry-run] FOLDER: puts the connector's files and their
# SHA256SUMS on the release of TAG, and never replaces one that is there. The
# `publish` job of release.yml runs it, with TAG, SHA (the commit that was
# built), GITHUB_REPOSITORY and GH_TOKEN set.
#
#   - A file that is missing goes up. One that is there and the same is left.
#   - When one is there and differs, or its upload did not finish, it stops and
#     uploads nothing.
#   - It stops when TAG no longer names the commit that was built.
#   - It never deletes, and never uses `gh release upload --clobber`.
#
# With --dry-run it asks GitHub the same questions, says what it would do and
# changes nothing. Runs under bash 3.2.
set -euo pipefail
export LC_ALL=C # the same order of files everywhere

fail() { echo "connector-publish: $*" >&2; exit 1; }
dry=""
if [ "${1:-}" = --dry-run ]; then
  dry=yes
  shift
fi
[ $# -eq 1 ] || fail "give it the folder with the connector's files."
folder="$1"
: "${TAG:?}" "${SHA:?}" "${GITHUB_REPOSITORY:?}"

sums=SHA256SUMS
files=(techat-connector-darwin-amd64 techat-connector-darwin-arm64
  techat-connector-linux-amd64 techat-connector-linux-arm64
  techat-connector-windows-amd64.zip techat-connector-windows-arm64.zip)
# The list goes last.
all=("${files[@]}" "$sums")

found="$(cd "$folder" && printf '%s\n' * | sort)"
[ "$found" = "$(printf '%s\n' "${all[@]}" | sort)" ] ||
  fail "$folder should hold the six files of the connector and $sums, but holds: ${found//$'\n'/ }. Nothing was uploaded."
for file in "${files[@]}"; do
  [ -s "$folder/$file" ] || fail "$file is empty. Nothing was uploaded."
done
[ "$(cut -c 67- "$folder/$sums" | sort)" = "$(printf '%s\n' "${files[@]}")" ] ||
  fail "$sums does not list the six files. Nothing was uploaded."
(cd "$folder" && shasum -a 256 -c "$sums" >/dev/null) ||
  fail "$sums is not of these files. Nothing was uploaded."

named="$(gh api "repos/$GITHUB_REPOSITORY/commits/refs/tags/$TAG" --jq .sha)" ||
  fail "GitHub did not say which commit $TAG is. Nothing was uploaded."
[ "$named" = "$SHA" ] || fail "$TAG is commit $named now, but $SHA was built. Nothing was uploaded."

# One line for each release of the tag, drafts too, and one for each file on
# it. Asked as a list, so that a question GitHub does not answer is an error
# and never "there is no release".
ask() {
  # shellcheck disable=SC2016 # $ENV is jq's
  there="$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq '
    .[] | select(.tag_name == $ENV.TAG)
    | "release \(.draft)", (.assets[] | "asset \(.state) \(.digest) \(.name)")')" ||
    return 1
  releases="$(grep -c '^release ' <<<"$there" || :)"
  [ "$releases" -le 1 ] || fail "$TAG has $releases releases."
}

# Fills `missing` with what is not there yet, `differ` with what differs, and
# `unfinished` with what GitHub says did not arrive whole.
compare() {
  local file line ours
  missing=()
  differ=""
  unfinished=""
  for file in "${all[@]}"; do
    ours="$(shasum -a 256 "$folder/$file" | cut -c 1-64)"
    line="$(awk -v file="$file" '$1 == "asset" && $4 == file' <<<"$there")"
    case "$line" in
      "") missing+=("$file") ;;
      "asset uploaded sha256:$ours $file") echo "$file is there already, and the same" ;;
      "asset uploaded "*)
        differ="$differ $file"
        echo "$file is there already, and differs: $line, but this one is sha256:$ours"
        ;;
      *)
        unfinished="$unfinished $file"
        echo "$file is there, but its upload did not finish: $line"
        ;;
    esac
  done
}

ask || fail "GitHub did not say what is on the release of $TAG."
compare
[ -z "$differ" ] ||
  fail "these files of $TAG are published already and differ:$differ. A published file is never replaced: release a new version. Nothing was uploaded."
[ -z "$unfinished" ] ||
  fail "the upload of these files to $TAG did not finish:$unfinished. Delete each by hand (gh release delete-asset $TAG FILE), then run the failed job again. Nothing was uploaded."

if [ -n "$dry" ]; then
  if [ "$releases" -eq 0 ]; then
    echo "would make the draft release $TAG, and publish it not marked Latest once its files are read back"
  else
    case "$there" in
      "release true"*) echo "would publish the draft release $TAG, not marked Latest, once its files are read back" ;;
    esac
  fi
  echo "connector-publish: would upload ${#missing[@]} of ${#all[@]} files to $TAG. Nothing was changed."
  exit 0
fi

if [ "$releases" -eq 0 ]; then
  flags=()
  case "$TAG" in *-*) flags=(--prerelease) ;; esac
  # Draft first, so nobody sees an incomplete release if an upload or read-back
  # fails. Not Latest: the desktop files come later, and a person marks it once
  # all of them are there (docs/PLAN.md). release.yml's `publish` and
  # release-desktop.yml's `attach` share a per-tag concurrency group so they do
  # not create or edit the same release concurrently; keep the fallback check
  # if `create` fails anyway.
  gh release create "$TAG" -R "$GITHUB_REPOSITORY" --draft --verify-tag --latest=false --title "$TAG" \
    --notes "techat $TAG. See docs/DEPLOY.md to install or update." ${flags[@]+"${flags[@]}"} || {
    ask || fail "GitHub did not say what is on the release of $TAG."
    [ "$releases" -eq 1 ] || fail "the release $TAG could not be made. Nothing was uploaded."
  }
fi
if [ "${#missing[@]}" -gt 0 ]; then
  (cd "$folder" && gh release upload "$TAG" -R "$GITHUB_REPOSITORY" "${missing[@]}") ||
    fail "not every file could be uploaded to $TAG. Run the failed job again: it uploads only what is missing."
fi

uploaded="${#missing[@]}"
# GitHub may take a moment to list all the files. Ask again, never upload again.
for look in 1 2 3 4 5 6; do
  if ask; then
    compare >/dev/null
    if [ "${#missing[@]}" -eq 0 ] && [ -z "$differ$unfinished" ]; then
      break
    fi
  fi
  [ "$look" -lt 6 ] ||
    fail "after the upload, $TAG does not have every file as it was built. Look at the release before you do anything."
  sleep 5
done
case "$there" in
  "release true"*)
    gh release edit "$TAG" -R "$GITHUB_REPOSITORY" --draft=false --latest=false ||
      fail "all files are on $TAG, but publishing the draft release could not be confirmed. Check the release state; if it is still a draft, run the failed job again or publish it by hand (not marked Latest)."
    ;;
esac
echo "connector-publish: ok, uploaded $uploaded of ${#all[@]} files to $TAG, and it has them all"
