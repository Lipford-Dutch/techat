#!/usr/bin/env bash
# The acceptance for this repo. Worker, reviewer and CI run this exact script.
# Bash 3.2 compatible (macOS). Passes once M0 generates the Phoenix app; live
# checks are added by the milestone that makes them true.
set -eu

cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -r "$scratch"' EXIT

# Isolate everything that could touch real user data.
export MIX_ENV=test TECHAT_DATA="$scratch/data"
mkdir -p "$TECHAT_DATA"

echo "== gate"
mix deps.get --only test
mix format --check-formatted
mix compile --warnings-as-errors
mix test

echo "== live checks"
# M1: an unauthenticated request to a room is redirected to sign-in.
# M6: post and read through the API with an agent token; ask and answer a
#     question; a missing token or a token for another room is refused.
# M7: the MCP endpoint lists its tools to a client with a valid token.
# M8: a work request goes from queued to finished through the connector API.
# M9: go vet and go test in connector/; the built connector takes a queued
#     request to finished with a harmless test command.

echo "accept: ok"
