#!/usr/bin/env bash
# desktop-attach.sh TAG FOLDER: gives TAG's release the desktop files in FOLDER
# and SHA256SUMS-desktop, or none of them. The last job of release-desktop.yml
# runs it, one at a time for a tag, with gh signed in and GITHUB_REPOSITORY set.
#
#   - FOLDER must hold the four files, and nothing else.
#   - SHA256SUMS-desktop goes last, once the four have been read back from the
#     release and match it. So a release that has it is finished, and is only
#     checked: files that people may have downloaded do not change.
#   - When something fails, what was attached is removed again.
#
# Without a TAG (a dry run) it only lists the checksums. Its own file, because
# SHA256SUMS is release.yml's, which may be running too.
set -euo pipefail
export LC_ALL=C # the same order of files everywhere

cd "$(dirname "$0")/.."
fail() { echo "desktop-attach: $*" >&2; exit 1; }
tag="$1"
folder="$2"
sums=SHA256SUMS-desktop
label="Techat-${tag:-dryrun}"

files=()
rm -f "$folder/$sums"
for file in "$folder"/*; do
  files+=("${file##*/}")
done
kinds="$(for file in "${files[@]}"; do
  case "$file" in
    "$label"-Linux-x86_64.AppImage | "$label"-Linux-amd64.deb | "$label"-Windows-x64-setup.exe) echo "${file##*.}" ;;
    "$label"-macOS-arm64-signed.dmg) echo dmg ;;
    "$label"-macOS-arm64.dmg) if [ -z "$tag" ]; then echo dmg; else echo unsigned; fi ;;
    *) echo other ;;
  esac
done | sort | tr '\n' ' ')"
[ "$kinds" = "AppImage deb dmg exe " ] ||
  fail "$folder should hold the four desktop files of ${tag:-a dry run}, but holds: ${files[*]}. Nothing was attached."

(cd "$folder" && shasum -a 256 "${files[@]}" > "$sums" && cat "$sums")
if [ -z "$tag" ]; then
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
  release create --verify-tag --title "techat $tag" --generate-notes ${pre[@]+"${pre[@]}"} ||
  release view >/dev/null

back="$(mktemp -d)"
read_back() { # FILE…: from the release into $back
  local file
  rm -rf "$back"
  for file in "$@"; do
    release download --pattern "$file" --dir "$back" || return 1
  done
}
matches() { (cd "$back" && shasum -a 256 -c "$1"); }

there="$(release view --json assets --jq '.assets[].name')"
if grep -qx "$sums" <<<"$there"; then
  if ! { read_back "$sums" "${files[@]}" && matches "$sums"; }; then
    fail "$tag has $sums already, but its desktop files are not all there or do not match it. Nothing was changed. Look at what is on the release before you do anything."
  fi
  rm -rf "$back"
  echo "desktop-attach: $tag has its desktop files already, and they match its $sums; nothing was changed"
  exit 0
fi

listed="$(cd "$folder" && pwd)/$sums"
attach() {
  (cd "$folder" && release upload "${files[@]}" --clobber) &&
    read_back "${files[@]}" && matches "$listed" &&
    (cd "$folder" && release upload "$sums") &&
    read_back "$sums" && cmp "$back/$sums" "$listed"
}
if ! attach; then
  left=""
  there="$(release view --json assets --jq '.assets[].name')" || there="${files[*]} $sums"
  for file in "$sums" "${files[@]}"; do
    case "$there" in
      *"$file"*) release delete-asset "$file" --yes || left="$left $file" ;;
    esac
  done
  rm -rf "$back"
  [ -z "$left" ] || fail "the desktop files could not all be attached to $tag, and these may still be on it:$left. Run this job again."
  fail "the desktop files could not all be attached to $tag, so none of them is on it now. Run this job again."
fi
rm -rf "$back"
echo "desktop-attach: ok, $tag has its four desktop files and $sums, and they were read back"
