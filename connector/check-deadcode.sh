#!/bin/sh
# Analyze the executable without tests so a test-only caller does not count.
set -eu
cd "$(dirname "$0")"
unused=$(go run golang.org/x/tools/cmd/deadcode@v0.54.0 .)
if [ -n "$unused" ]; then
  echo "$unused" >&2
  exit 1
fi
