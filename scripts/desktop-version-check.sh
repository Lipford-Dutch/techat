#!/usr/bin/env bash
# desktop-version-check.sh [TAG]: the desktop app's version, in
# desktop/src-tauri/tauri.conf.json and desktop/src-tauri/Cargo.toml, must be
# the one in VERSION; when TAG is given (a release), TAG must be v<VERSION>
# too. Refuses with one sentence on standard error and exit 1; prints
# "desktop-version-check: ok <version>" otherwise. Runs under bash 3.2.
# release-desktop.yml runs it first in every build job.
set -euo pipefail

cd "$(dirname "$0")/.."
tag="${1:-}"
fail() { echo "desktop-version-check: $*" >&2; exit 1; }

version="$(tr -d '[:space:]' < VERSION)"
[ -n "$version" ] || fail "VERSION is empty."

# The first "version" key in tauri.conf.json, and [package]'s version in
# Cargo.toml (the first version line, before any other table).
conf="$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' desktop/src-tauri/tauri.conf.json | head -n 1)"
cargo="$(awk '/^\[/ { if (seen) exit; if ($0 == "[package]") { seen = 1 }; next }
  seen && /^version[[:space:]]*=/ { gsub(/^version[[:space:]]*=[[:space:]]*"|".*$/, ""); print; exit }' desktop/src-tauri/Cargo.toml)"

[ "$conf" = "$version" ] ||
  fail "desktop/src-tauri/tauri.conf.json says version \"$conf\", but VERSION says $version; set it to \"$version\"."
[ "$cargo" = "$version" ] ||
  fail "desktop/src-tauri/Cargo.toml says version \"$cargo\", but VERSION says $version; set it to \"$version\" (and run cargo update -p techat-desktop for Cargo.lock)."
if [ -n "$tag" ] && [ "$tag" != "v$version" ]; then
  fail "the tag $tag does not match VERSION ($version); the desktop app would call itself $version. Tag v$version instead."
fi

echo "desktop-version-check: ok $version"
