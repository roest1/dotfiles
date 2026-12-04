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

# shellcheck source=lib/manifest.sh
source "$DOTFILES_DIR/lib/manifest.sh"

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

# --- Helpers -------------------------------------------------------

link_file() {
  local src="$1"
  local dest="$2"

  if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
    echo "  ok $dest"
    return
  fi

  # A source that is not there would still back up whatever is at $dest and
  # leave a link to nothing, which prune_orphans then deletes: the real file
  # ends up in a backup folder and nothing replaces it. An unchecked-out
  # submodule is the ordinary way to get here.
  if [[ ! -e "$src" ]]; then
    echo "  ⚠️  ${src#"$ROOT"/} does not exist — $dest left alone"
    return
  fi

  # A link to nothing holds nothing, so it is replaced, not backed up. Moving
  # this clone is the ordinary way to get here: every link then points at the
  # old path, and backing each one up buried the move under a backup folder
  # of dead links that looked like lost files.
  if [[ -L "$dest" && ! -e "$dest" ]]; then
    local old
    old="$(readlink "$dest")"
    rm -f "$dest"
    ln -s "$src" "$dest"
    echo "  relinked $dest -> $src (it pointed at $old, which is gone)"
    return
  fi

  # The backup keeps the path under $HOME (or under / for a destination
  # outside it). Flattened to the file name, ~/.config/git/config and
  # ~/.ssh/config both became "config", and the second overwrote the first.
  if [[ -e "$dest" || -L "$dest" ]]; then
    local saved
    if [[ "$dest" == "$HOME"/* ]]; then
      saved="$BACKUP_DIR/${dest#"$HOME"/}"
    else
      saved="$BACKUP_DIR/${dest#/}"
    fi
    mkdir -p "$(dirname "$saved")"
    mv "$dest" "$saved"
    echo "  backed up $dest -> $saved"
  fi

  mkdir -p "$(dirname "$dest")"
  ln -s "$src" "$dest"
  echo "  linked $dest -> $src"
}

# Remove symlinks this repo left behind that it no longer declares.
#
# Renaming a config file breaks the old link in a way nothing else notices:
# ~/.bash_roest_theme still exists, still looks like a working dotfile, and
# points at a repo path that is gone. It isn't in the manifest any more, so the
# link loop never walks it — leaving the old and new names side by side in
# $HOME, which is exactly the mess a rename is supposed to avoid.
#
# Deliberately NOT a list of retired names. The test is structural: a symlink
# that points INTO this repo and whose target no longer exists is an orphan of
# this repo, whatever it was once called. That stays correct for the next
# rename without anyone remembering to update it — and it cannot touch a link
# that still resolves, or one pointing anywhere else.
#
# Scope comes from the manifest too: only directories this repo actually links
# into are scanned, one level deep, so it can never wander through $HOME.
prune_orphans() {
  local dirs=$'\n'
  local section src dest dir link target header=0

  while IFS=$'\t' read -r section src dest; do
    dir="$(dirname "$dest")"
    [[ "$dirs" == *$'\n'"$dir"$'\n'* ]] || dirs+="$dir"$'\n'
  done < <(manifest_lines link "${SECTIONS[@]}")

  while IFS= read -r dir; do
    [[ -z "$dir" || ! -d "$dir" ]] && continue
    # Both globs, because the interesting ones are dotfiles. A pattern that
    # matches nothing stays literal and fails the -L test, so no nullglob.
    for link in "$dir"/* "$dir"/.*; do
      [[ -L "$link" ]] || continue
      target="$(readlink "$link")"
      [[ "$target" == "$ROOT"/* ]] || continue
      [[ -e "$target" ]] && continue
      if [[ $header -eq 0 ]]; then
        echo ""
        echo "[orphaned links]"
        header=1
      fi
      rm -f "$link"
      echo "  pruned $link (target gone: $target)"
    done
  done <<< "$dirs"

  return 0
}

echo ""
# --- Submodules ----------------------------------------------------
#
# Before linking, because link lines may point into a submodule (ps1/). The
# rule (only submodules NOT checked out) is in lib/submodules.sh, which the
# post-merge hook shares.
#
# Fetching needs the network, so only `make install` asks for it
# (DOTFILES_FETCH_SUBMODULES=1); `make link` promises none and only says what
# is missing. submodule.recurse makes a later `git pull` move each checkout
# to the commit the pull pinned, which is how a bump reaches a machine.
# Repo-local, and allowed to fail, for the reasons the hooks block gives.
if [[ -f "$ROOT/.gitmodules" ]] && command -v git >/dev/null 2>&1; then
  if [[ "$(git -C "$ROOT" config --local --get submodule.recurse 2>/dev/null)" != true ]]; then
    git -C "$ROOT" config --local submodule.recurse true 2>/dev/null || true
  fi
  # shellcheck source=lib/submodules.sh
  source "$DOTFILES_DIR/lib/submodules.sh"
  if [[ "${DOTFILES_FETCH_SUBMODULES:-}" == 1 ]]; then
    submodules_checkout_missing "$ROOT"
  else
    while IFS= read -r sub; do
      echo "  ⚠️  submodule $sub is not checked out — run \`make install\` (needs network)"
    done < <(submodules_missing "$ROOT")
  fi
fi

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
  link_file "$ROOT/$src" "$dest"
  linked_any=1
done < <(manifest_lines link "${SECTIONS[@]}")

[[ $linked_any -eq 0 ]] && echo "  (nothing to link)"

# After linking, not before: an orphan is defined by the manifest's current
# contents, and this way a link that was just re-pointed is already correct
# rather than looking briefly stale.
prune_orphans

# --- Git hooks -----------------------------------------------------
#
# .githooks/ is tracked, so the pre-commit secret guard arrives with a clone
# instead of being something every machine has to remember to set up. Git
# ignores tracked hooks unless core.hooksPath points at them.
#
# Repo-local config, never --global: this hook is about THIS repo's rules, and
# a global hooksPath would silently replace the hooks of every other repo on
# the machine.
# Every git call here is allowed to fail without taking install.sh with it. A
# `.git` directory is not sufficient for git to accept the repo: under a CI
# container, or anywhere the work tree is owned by another user, git rejects it
# for dubious ownership and `config --local` exits 128. Linking your dotfiles
# must not fail because a hook could not be registered.
#
# Only where the repo HAS a .githooks directory: a plugin may not, and pointing
# hooksPath at a directory that does not exist silently disables its hooks.
if [[ -d "$ROOT/.git" && -d "$ROOT/.githooks" ]] && command -v git >/dev/null 2>&1; then
  current="$(git -C "$ROOT" config --local --get core.hooksPath 2>/dev/null || true)"
  if [[ "$current" != ".githooks" ]]; then
    echo ""
    echo "[git hooks]"
    if git -C "$ROOT" config --local core.hooksPath .githooks 2>/dev/null; then
      echo "  set core.hooksPath -> .githooks"
    else
      echo "  skipped — git declined this work tree (ownership?)"
      echo "  The secret guard is not active here. CI still checks it."
    fi
  fi
fi

# --- Summary -------------------------------------------------------

echo ""
echo "-------------------------------------------"

if [[ -d "$BACKUP_DIR" ]]; then
  echo "Backed up existing files to: $BACKUP_DIR"
fi

echo "Done! Restart your shell or run: reload"
echo ""
