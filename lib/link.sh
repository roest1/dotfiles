#!/usr/bin/env bash
# ─── Shared symlink engine ───────────────────────────────────────────────────
#
# Single implementation of linking, backups, orphan pruning, submodule checkout,
# and repo-local git hook registration. Sourced by both `install.sh` (standalone
# `make link` / `./install.sh`) and `lib/run.sh` (`make install`).
#
# Every mutating step in `link_file` checks its own exit status (`|| return 1`)
# rather than relying on `set -e`: `lib/run.sh` runs without `set -e` so one
# failure does not stop other sections, and an unchecked `mv` during backup
# would otherwise fall through and create a symlink INSIDE an existing folder
# while printing both "backed up" and "linked".

HERE_LINK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./manifest.sh
source "$HERE_LINK/manifest.sh"

# Link one repo file into place.
#
# Usage: link_file <src> <dest> [root] [backup_dir]
# Returns 0 on ok / skipped-missing-src / linked / relinked, 1 on I/O failure.
link_file() {
  local src="$1"
  local dest="$2"
  local root="${3:-$MANIFEST_ROOT}"
  local backup_dir="${4:-${BACKUP_DIR:-$HOME/.dotfiles_backup/$(date +%Y%m%d_%H%M%S)}}"

  if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
    echo "  ok $dest"
    return 0
  fi

  # A source that is not there would still back up whatever is at $dest and
  # leave a link to nothing, which prune_orphans then deletes: the real file
  # ends up in a backup folder and nothing replaces it. An unchecked-out
  # submodule is the ordinary way to get here.
  if [[ ! -e "$src" ]]; then
    echo "  ⚠️  ${src#"$root"/} does not exist — $dest left alone"
    return 0
  fi

  # A link to nothing holds nothing, so it is replaced, not backed up. Moving
  # this clone is the ordinary way to get here: every link then points at the
  # old path, and backing each one up buried the move under a backup folder
  # of dead links that looked like lost files.
  if [[ -L "$dest" && ! -e "$dest" ]]; then
    local old
    old="$(readlink "$dest")"
    if ! rm -f "$dest"; then
      echo "  ❌ failed to remove dead link $dest"
      return 1
    fi
    if ! ln -s "$src" "$dest"; then
      echo "  ❌ failed to link $dest -> $src"
      return 1
    fi
    echo "  relinked $dest -> $src (it pointed at $old, which is gone)"
    return 0
  fi

  # The backup keeps the path under $HOME (or under / for a destination
  # outside it). Flattened to the file name, ~/.config/git/config and
  # ~/.ssh/config both became "config", and the second overwrote the first.
  if [[ -e "$dest" || -L "$dest" ]]; then
    local saved
    if [[ "$dest" == "$HOME"/* ]]; then
      saved="$backup_dir/${dest#"$HOME"/}"
    else
      saved="$backup_dir/${dest#/}"
    fi
    if ! mkdir -p "$(dirname "$saved")"; then
      echo "  ❌ failed to create backup directory for $dest"
      return 1
    fi
    if ! mv "$dest" "$saved"; then
      echo "  ❌ failed to back up $dest -> $saved"
      return 1
    fi
    echo "  backed up $dest -> $saved"
  fi

  if ! mkdir -p "$(dirname "$dest")"; then
    echo "  ❌ failed to create parent directory for $dest"
    return 1
  fi
  if ! ln -s "$src" "$dest"; then
    echo "  ❌ failed to link $dest -> $src"
    return 1
  fi
  echo "  linked $dest -> $src"
  return 0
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
#
# Usage: prune_orphans <root> [section...]
prune_orphans() {
  local root="$1"; shift
  local dirs=$'\n'
  local dest dir link target header=0 rc=0

  while IFS=$'\t' read -r _ _ dest; do
    [[ -z "$dest" ]] && continue
    dir="$(dirname "$dest")"
    [[ "$dirs" == *$'\n'"$dir"$'\n'* ]] || dirs+="$dir"$'\n'
  done < <(manifest_lines link "$@")

  while IFS= read -r dir; do
    [[ -z "$dir" || ! -d "$dir" ]] && continue
    # Both globs, because the interesting ones are dotfiles. A pattern that
    # matches nothing stays literal and fails the -L test, so no nullglob.
    for link in "$dir"/* "$dir"/.*; do
      [[ -L "$link" ]] || continue
      target="$(readlink "$link")"
      [[ "$target" == "$root"/* ]] || continue
      [[ -e "$target" ]] && continue
      if [[ $header -eq 0 ]]; then
        echo ""
        echo "[orphaned links]"
        header=1
      fi
      if rm -f "$link"; then
        echo "  pruned $link (target gone: $target)"
      else
        echo "  ❌ failed to prune $link"
        rc=1
      fi
    done
  done <<< "$dirs"

  return "$rc"
}

# Before linking, because link lines may point into a submodule (ps1/). The
# rule (only submodules NOT checked out) is in lib/submodules.sh, which the
# post-merge hook shares.
#
# Fetching needs the network, so only `make install` asks for it
# (DOTFILES_FETCH_SUBMODULES=1); `make link` promises none and only says what
# is missing. submodule.recurse makes a later `git pull` move each checkout
# to the commit the pull pinned, which is how a bump reaches a machine.
# Repo-local, and allowed to fail, for the reasons the hooks block gives.
link_prepare_submodules() {
  local root="$1"
  [[ -f "$root/.gitmodules" ]] && command -v git >/dev/null 2>&1 || return 0

  if [[ "$(git -C "$root" config --local --get submodule.recurse 2>/dev/null)" != true ]]; then
    git -C "$root" config --local submodule.recurse true 2>/dev/null || true
  fi
  # shellcheck source=./submodules.sh
  source "$HERE_LINK/submodules.sh"
  if [[ "${DOTFILES_FETCH_SUBMODULES:-}" == 1 ]]; then
    submodules_checkout_missing "$root"
  else
    local sub
    while IFS= read -r sub; do
      [[ -n "$sub" ]] || continue
      echo "  ⚠️  submodule $sub is not checked out — run \`make install\` (needs network)"
    done < <(submodules_missing "$root")
  fi
}

# .githooks/ is tracked, so the pre-commit secret guard arrives with a clone
# instead of being something every machine has to remember to set up. Git
# ignores tracked hooks unless core.hooksPath points at them.
#
# Repo-local config, never --global: this hook is about THIS repo's rules, and
# a global hooksPath would silently replace the hooks of every other repo on
# the machine. Every git call here is allowed to fail (dubious ownership in CI).
# Only where the repo HAS a .githooks directory: a plugin may not.
link_setup_githooks() {
  local root="$1"
  [[ -d "$root/.git" && -d "$root/.githooks" ]] && command -v git >/dev/null 2>&1 || return 0

  local current
  current="$(git -C "$root" config --local --get core.hooksPath 2>/dev/null || true)"
  if [[ "$current" != ".githooks" ]]; then
    echo ""
    echo "[git hooks]"
    if git -C "$root" config --local core.hooksPath .githooks 2>/dev/null; then
      echo "  set core.hooksPath -> .githooks"
    else
      echo "  skipped — git declined this work tree (ownership?)"
      echo "  The secret guard is not active here. CI still checks it."
    fi
  fi
}
