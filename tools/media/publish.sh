#!/usr/bin/env bash
#####################################################################
# publish.sh <folder> <file>...
#
#   tools/media/publish.sh pr-204 ~/.cache/dotfiles/media/tabs.gif
#
# Adds the files to <folder>/ on the orphan `screenshots` branch, pushes it, and
# prints a Markdown link to each, pinned to that commit. The work tree and the
# index are not touched. This repo is public: look at every file first.
#####################################################################
set -euo pipefail

(($# >= 2)) || { echo "usage: publish.sh <folder> <file>..." >&2; exit 2; }
folder="${1%/}"
shift
files=()
[[ "$folder" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "publish.sh: bad folder name '$folder'" >&2; exit 2; }
for f in "$@"; do
  [[ -f "$f" ]] || { echo "publish.sh: no file $f" >&2; exit 2; }
  files+=("$(realpath "$f")")
done

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
git fetch -q --no-recurse-submodules origin screenshots
parent="$(git rev-parse FETCH_HEAD)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_INDEX_FILE="$tmp/index"
git read-tree "$parent"
for f in "${files[@]}"; do
  blob="$(git hash-object -w "$f")"
  git update-index --add --cacheinfo "100644,$blob,$folder/$(basename "$f")"
done
tree="$(git write-tree)"
if [[ "$tree" == "$(git rev-parse "$parent^{tree}")" ]]; then
  commit="$parent"
else
  commit="$(git commit-tree "$tree" -p "$parent" -m "$folder: $(printf '%s\n' "${files[@]##*/}" | paste -sd ' ')")"
  # Not forced: if someone pushed in between, this fails and can be run again.
  git push -q origin "$commit:refs/heads/screenshots"
fi

repo="$(git remote get-url origin | sed -E 's|^.*github\.com[:/]||; s|\.git$||')"
for f in "${files[@]}"; do
  n="$(basename "$f")"
  echo "![${n%.*}](https://github.com/$repo/blob/$commit/$folder/$n?raw=true)"
done
