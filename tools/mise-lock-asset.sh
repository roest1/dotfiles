#!/usr/bin/env bash
# Print the download URL and sha256 that mise.lock records for one tool on one
# platform, as "<url> <sha256>", for CI steps that install a pinned tool
# without mise. Reading the lock instead of hard-coding a version means a
# Renovate bump is what CI tests: the neovim step once kept testing 0.12.4
# after the pin moved to 0.12.7, because its version was written in ci.yml.
#
#   tools/mise-lock-asset.sh stylua
#   tools/mise-lock-asset.sh aqua:neovim/neovim linux-x64
#
# Fails, printing why, when the lock has no URL or no sha256 for the pair.
set -euo pipefail

key="${1:?usage: $0 <mise.lock tool key> [platform, default linux-x64]}"
platform="${2:-linux-x64}"
lock="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/mise.lock"

# The section header as mise writes it: [tools.stylua."platforms.linux-x64"],
# or with a quoted key, [tools."aqua:neovim/neovim"."platforms.linux-x64"].
case "$key" in
  *[!A-Za-z0-9_-]*) header="[tools.\"$key\".\"platforms.$platform\"]" ;;
  *) header="[tools.$key.\"platforms.$platform\"]" ;;
esac

read -r url sha < <(awk -v h="$header" '
  $0 == h { f = 1; next }
  /^\[/ { f = 0 }
  f && /^url = "/ { u = $0; sub(/^url = "/, "", u); sub(/"$/, "", u) }
  f && /^checksum = "sha256:/ { c = $0; sub(/^checksum = "sha256:/, "", c); sub(/"$/, "", c) }
  END { print u, c }
' "$lock") || true

if [[ -z "${url:-}" || -z "${sha:-}" ]]; then
  echo "mise.lock has no url and sha256 for $key on $platform ($header)" >&2
  exit 1
fi
echo "$url $sha"
