#!/usr/bin/env bash
set -euo pipefail

#####################################################################
# install.sh
#
# Symlinks config into place, driven entirely by the `link` lines in
# deps.conf. Safe to re-run — skips correct links, replaces dead ones,
# and backs up anything else it would overwrite to
# ~/.dotfiles_backup/<timestamp>/<its path under $HOME>.
#
# Symlinks ONLY. No packages, no sudo, no network — which makes this
# the right entry point on a locked-down machine where you can't
# install anything but still want your config.
#
# Usage:
#   ./install.sh              # every section in deps.conf
#   ./install.sh bash         # one section
#   ./install.sh bash nvim    # several
#
# Tool installation is `make install` — see `make help`.
#####################################################################

DOTFILES_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKUP_DIR="$HOME/.dotfiles_backup/$(date +%Y%m%d_%H%M%S)"

# shellcheck source=lib/link.sh
source "$DOTFILES_DIR/lib/link.sh"

# What the manifest's paths are relative to: this repo, or a plugin's clone
# when lib/plugins.sh runs this with MANIFEST_FILE pointing into one. Links,
# orphan pruning and the hooks below all follow it, never DOTFILES_DIR.
ROOT="$MANIFEST_ROOT"

# Named sections are validated and used as given; with none named this falls
# back to the machine's own set (see manifest_scope). Naming one always wins,
# so `./install.sh claude` still links Claude on a machine that opted out of it.
if (( $# )); then
  manifest_validate_sections "$@"
fi
if ! manifest_scope_into "$@"; then
  echo "Nothing to do."
  exit 0
fi
# Copied into this script's own name rather than referenced as MANIFEST_SCOPE
# throughout: the rest of the file reads better for it, and the copy is safe
# because the call above returns non-zero on an empty scope, so this is never
# an empty-array expansion under `set -u` (which bash 3.2 errors on).
SECTIONS=("${MANIFEST_SCOPE[@]}")

echo ""
link_prepare_submodules "$ROOT"

echo "Linking from $ROOT"
echo "Sections: ${SECTIONS[*]}"
echo "-------------------------------------------"

# --- Walk the manifest's link lines --------------------------------

current=""
linked_any=0
while IFS=$'\t' read -r section src dest; do
  [[ -z "$section" ]] && continue
  if [[ "$section" != "$current" ]]; then
    current="$section"
    echo ""
    echo "[$section]"
  fi
  link_file "$ROOT/$src" "$dest" "$ROOT" "$BACKUP_DIR"
  linked_any=1
done < <(manifest_lines link "${SECTIONS[@]}")

[[ $linked_any -eq 0 ]] && echo "  (nothing to link)"

# After linking, not before: an orphan is defined by the manifest's current
# contents, and this way a link that was just re-pointed is already correct
# rather than looking briefly stale.
prune_orphans "$ROOT" "${SECTIONS[@]}"

link_setup_githooks "$ROOT"

# --- Summary -------------------------------------------------------

echo ""
echo "-------------------------------------------"

if [[ -d "$BACKUP_DIR" ]]; then
  echo "Backed up existing files to: $BACKUP_DIR"
fi

echo "Done! Restart your shell or run: reload"
echo ""
