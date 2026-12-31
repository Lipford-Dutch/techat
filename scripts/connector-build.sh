#!/usr/bin/env bash
# connector-build.sh TAG FOLDER: the connector for Linux and macOS, amd64 and
# arm64, as release.yml puts it on TAG's release. The same commit gives the
# same files, byte for byte: Go would otherwise write in whether the checkout
# had other files in it. The Windows ones are built and signed on Windows.
set -euo pipefail

[ $# -eq 2 ] || { echo "connector-build: give it a tag and a folder." >&2; exit 1; }
mkdir -p "$2"
folder="$(cd "$2" && pwd)"
cd "$(dirname "$0")/../connector"
for os in linux darwin; do
  for arch in amd64 arm64; do
    CGO_ENABLED=0 GOOS="$os" GOARCH="$arch" go build -trimpath -buildvcs=false \
      -ldflags "-s -w -X main.version=$1" -o "$folder/techat-connector-$os-$arch" .
  done
done
