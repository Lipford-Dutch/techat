#!/usr/bin/env bash
# release-tag.sh TAG: decides whether the release workflow may publish TAG.
#
# Run from a clone that has its tags (fetch-depth 0). Refuses, with one
# sentence on standard error and exit 1, unless TAG is a version tag
# (v1.2.3, or v1.2.3-rc1 with a pre-release suffix) that exists in the
# repository and whose VERSION file holds the same version. Otherwise it
# prints, for $GITHUB_OUTPUT:
#
#   version=1.2.3
#   latest=true|false
#
# `latest` is true only for a release that is not a pre-release and is the
# highest such tag in version order, so publishing an older tag, or a
# pre-release, never moves `latest` back. scripts/release-tag-test.sh
# checks it.
set -euo pipefail

tag="${1:-}"
fail() { echo "release-tag: $*" >&2; exit 1; }

release_re='^v[0-9]+\.[0-9]+\.[0-9]+$'
version_re='^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.-]*)?$'

[[ "$tag" =~ $version_re ]] ||
  fail "\"$tag\" is not a version tag; use one like v1.2.3 or v1.2.3-rc1."

git rev-parse -q --verify "refs/tags/$tag" >/dev/null ||
  fail "the tag $tag does not exist in this repository; push it first."

# VERSION as it is at the tag, so a checkout of another ref cannot lie; by
# its full name, so a branch or other ref of the same name cannot either.
file_version="$(git show "refs/tags/$tag:VERSION" 2>/dev/null | tr -d '[:space:]')" ||
  fail "the tag $tag has no VERSION file."
[[ "$tag" == "v$file_version" ]] ||
  fail "the tag $tag does not match the VERSION file at that tag ($file_version); tag v$file_version instead."

latest=false
if [[ "$tag" =~ $release_re ]]; then
  # Numeric sort on each part: POSIX sort, as on macOS, no `sort -V`.
  highest="$(git tag --list 'v*' | grep -E "$release_re" | sed 's/^v//' |
    sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
  highest="v$highest"
  [[ "$tag" == "$highest" ]] && latest=true
fi

echo "version=$file_version"
echo "latest=$latest"
