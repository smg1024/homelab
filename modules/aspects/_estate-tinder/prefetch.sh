#!/usr/bin/env bash
set -euo pipefail
pin="$(dirname "$0")/source.json"
rev=$(jq -er '.rev | select(test("^[0-9a-f]{40}$"))' "$pin")
tree=$(mktemp -d)
trap 'rm -rf "$tree"' EXIT
gh api "repos/smg1024/estate-tinder/tarball/$rev" | tar -xz --strip-components=1 -C "$tree"
if [[ $(nix hash path "$tree") != "$(jq -er .sha256 "$pin")" ]]; then
  echo "Unexpected estate-tinder source hash" >&2
  exit 1
fi
nix store add --name source "$tree"
