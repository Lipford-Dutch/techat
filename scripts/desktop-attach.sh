#!/usr/bin/env bash
# desktop-attach.sh TAG FOLDER: gives TAG's release the desktop files in FOLDER
# and SHA256SUMS-desktop, or none of them. The last job of release-desktop.yml
# runs it, one at a time for a tag, with gh signed in and GITHUB_REPOSITORY set.
#
#   - FOLDER must hold the four files, and nothing else.
#   - SHA256SUMS-desktop goes last, once the four have been read back from the
#     release and match it. So a release that has it is finished, and is only
#     checked: files that people may have downloaded do not change.
#   - When something fails, what was attached is removed again, the list first.
#     A run that is cancelled or killed removes nothing: without the list, the
#     release is not finished, and the next run replaces what is there.
#
# Without a TAG (a dry run) it only lists the checksums. Its own file, because
# SHA256SUMS is release.yml's, which may be running too. Runs under bash 3.2.
set -euo pipefail
export LC_ALL=C # the same order of files everywhere

cd "$(dirname "$0")/.."
fail() { echo "desktop-attach: $*" >&2; exit 1; }
tag="$1"
folder="$2"
sums=SHA256SUMS-desktop
label="Techat-${tag:-dryrun}"

dmg="$label-macOS-arm64-signed.dmg"
if [ -z "$tag" ] && [ -e "$folder/$label-macOS-arm64.dmg" ]; then dmg="$label-macOS-arm64.dmg"; fi
files=("$label-Linux-amd64.deb" "$label-Linux-x86_64.AppImage" "$label-Windows-x64-setup.exe" "$dmg")
rm -f "$folder/$sums"
found="$(cd "$folder" && printf '%s\n' *)"
[ "$found" = "$(printf '%s\n' "${files[@]}")" ] ||
  fail "$folder should hold the four desktop files of ${tag:-a dry run}, but holds: ${found//$'\n'/ }. Nothing was attached."

(cd "$folder" && shasum -a 256 "${files[@]}" > "$sums")
if [ -z "$tag" ]; then
  cat "$folder/$sums"
  echo "desktop-attach: no tag, so nothing is attached"
  exit 0
fi

release() { # COMMAND ARGUMENTS…
  local command="$1"
  shift
  gh release "$command" "$tag" -R "$GITHUB_REPOSITORY" "$@"
}

# Building took a while, and a tag can be moved.
bash scripts/desktop-package.sh tag "$tag"

# release.yml may make the release at the same moment.
pre=()
# A pre-release tag (v1.3.0-rc1) makes a pre-release, as release.yml does.
case "$tag" in *-*) pre=(--prerelease) ;; esac
release view >/dev/null 2>&1 ||
  release create --verify-tag --latest=false --title "techat $tag" --generate-notes ${pre[@]+"${pre[@]}"} ||
  release view >/dev/null

back="$(mktemp -d)"
read_back() { # FILE…: from the release into $back
  local file
  rm -rf "$back"
  for file in "$@"; do
    release download --pattern "$file" --dir "$back" || return 1
  done
}
# Each of the four is in the list once and nothing else is, and they match it.
matches() { # LIST
  [ "$(cut -c 67- "$1" | sort)" = "$(printf '%s\n' "${files[@]}")" ] || return 1
  (cd "$back" && shasum -a 256 -c "$1")
}

there="$(release view --json assets --jq '.assets[].name')"
on_it() { grep -Fqx "$1" <<<"$there"; }
if on_it "$sums"; then
  if ! { read_back "$sums" "${files[@]}" && matches "$back/$sums"; }; then
    fail "$tag has $sums already, but its desktop files are not all there or do not match it. Nothing was changed. Look at what is on the release before you do anything."
  fi
  # The build's own list must not go anywhere: it is of other files.
  cp "$back/$sums" "$folder/$sums"
  cat "$folder/$sums"
  rm -rf "$back"
  echo "desktop-attach: $tag has its desktop files already, and these are their checksums. Nothing was changed, and the files of this build were not used."
  exit 0
fi

listed="$(cd "$folder" && pwd)/$sums"
sent=""
attach() {
  local file
  # No list, so these are what a run that was cancelled or killed left behind.
  # Never `upload --clobber`: without it, gh refuses to replace a file.
  for file in "${files[@]}"; do
    if on_it "$file"; then release delete-asset "$file" --yes || return 1; fi
  done
  (cd "$folder" && release upload "${files[@]}") &&
    read_back "${files[@]}" && matches "$listed" &&
    sent="$sums" &&
    (cd "$folder" && release upload "$sums") &&
    read_back "$sums" && cmp "$back/$sums" "$listed"
}
if ! attach; then
  rm -rf "$back"
  there="$(release view --json assets --jq '.assets[].name')" || there="$(printf '%s\n' ${sent:+"$sent"} "${files[@]}")"
  # The list first, and nothing else while it is there: a release that has it
  # counts as finished.
  if on_it "$sums" && ! release delete-asset "$sums" --yes; then
    fail "the desktop files could not all be attached to $tag, and $sums could not be removed from it again, so nothing else was removed. Do not use its desktop files. Delete $sums from the release by hand (gh release delete-asset $tag $sums), then run this job again."
  fi
  left=""
  for file in "${files[@]}"; do
    if on_it "$file"; then release delete-asset "$file" --yes || left="$left $file"; fi
  done
  [ -z "$left" ] || fail "the desktop files could not all be attached to $tag, and these may still be on it:$left. Run this job again."
  fail "the desktop files could not all be attached to $tag, so none of them is on it now. Run this job again."
fi
rm -rf "$back"
cat "$listed"
echo "desktop-attach: ok, $tag has its four desktop files and $sums, and they were read back"
