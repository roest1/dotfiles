#!/usr/bin/env bash
# ─── Plugins: other repos run through this engine ────────────────────────────
#
# A plugin is a git repo with its own deps.conf in this repo's format, plus any
# <section>/deps.sh it needs. Nothing here knows what a plugin contains: it
# clones the repo and runs the same install.sh / run.sh / status.sh over its
# manifest, with MANIFEST_FILE pointing into the clone. So a plugin's link,
# tool and post lines mean exactly what they mean here.
#
# Which plugins a machine uses is MACHINE-LOCAL, for the reason
# ~/.config/dotfiles/sections is: this repo is public, and the list names
# private repos. It lives in $HOME, never in the work tree:
#
#   ~/.config/dotfiles/plugins
#     # name   git-url                              [clone dir]
#     roest    git@github.com:roest1/roest.git      ~/roest
#
# The clone dir defaults to ~/.local/share/dotfiles/plugins/<name>, which suits
# a plugin you only consume. Give a path for one you edit.
#
# Which of a plugin's sections a machine runs is machine-local too, in
# ~/.config/dotfiles/sections.<name>, with the same rules as the core's
# ~/.config/dotfiles/sections (lib/manifest.sh). `make install` and `make link`
# write it and keep it complete (lib/machine.sh).
#
# The core works with ZERO plugins: no file means no plugins, and a plugin that
# cannot be cloned -- no access, no network -- is skipped with a message, never
# fatal. A friend installing this repo must not trip over a repo they cannot
# read.
#
#   plugins_fetch          clone any listed plugin that is not cloned yet
#   plugins_run <verb>     link | install | check | status, over every clone

HERE_PLUGINS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_CORE="$(cd "$HERE_PLUGINS/.." && pwd)"
# shellcheck source=./tty.sh
source "$HERE_PLUGINS/tty.sh"
# shellcheck source=./machine.sh
source "$HERE_PLUGINS/machine.sh"
DOTFILES_PLUGINS_FILE="${DOTFILES_PLUGINS_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/plugins}"
DOTFILES_PLUGIN_SECTIONS="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/sections"
DOTFILES_PLUGIN_HOME="${DOTFILES_PLUGIN_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/dotfiles/plugins}"

# One record per plugin: name<TAB>url<TAB>dir. Comments and blank lines are
# skipped the way deps.conf's are; a malformed line warns on stderr and is
# skipped rather than guessed at.
plugins_list() {
  [[ -f "$DOTFILES_PLUGINS_FILE" ]] || return 0
  local raw line name url dir extra
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw%%#*}"
    read -r name url dir extra <<<"$line"
    [[ -z "$name" ]] && continue
    if [[ -z "$url" || -n "$extra" || ! "$name" =~ ^[A-Za-z0-9_-]+$ ]]; then
      echo "warning: $DOTFILES_PLUGINS_FILE: cannot read '$raw' (want: name url [dir])" >&2
      continue
    fi
    dir="${dir:-$DOTFILES_PLUGIN_HOME/$name}"
    dir="${dir/#\~/$HOME}"
    printf '%s\t%s\t%s\n' "$name" "$url" "$dir"
  done < "$DOTFILES_PLUGINS_FILE"
}

# Clone what is missing. Never pulls: `make install` does not pull this repo
# either, and updating is a separate, deliberate step.
plugins_fetch() {
  local name url dir
  while IFS=$'\t' read -r name url dir; do
    if [[ -d "$dir/.git" ]]; then
      continue
    elif [[ -e "$dir" ]]; then
      echo "  ⚠️  plugin $name: $dir exists and is not a git clone — skipped"
      continue
    fi
    echo "  ➡️  cloning plugin $name -> ${dir/#$HOME/\~}"
    install_ui_pause
    local clone_rc=0
    git clone --quiet "$url" "$dir" 2>/dev/null || clone_rc=$?
    if [[ -f "$dir/deps.conf" ]]; then
      machine_sync_sections "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$name" "$name"
    fi
    install_ui_resume
    if (( clone_rc != 0 )); then
      echo "  ↷  plugin $name: could not clone $url (no access, or offline) — skipped"
    fi
  done < <(plugins_list)
}

# Run one verb over every cloned plugin, each in its own subshell so one
# plugin's MANIFEST_FILE can never leak into the next or back into the core.
#
# DOTFILES_SECTIONS_FILE points at the plugin's OWN file, sections.<name>: the
# core's names core sections, and read against a plugin's manifest it would
# select none of them (see lib/manifest.sh). To skip a plugin, comment its line out.
plugins_run() {
  local verb="$1" name url dir rc=0
  local own_ui=0

  # Standalone callers (`make plugins`, CI tests) invoke `plugins_run install`
  # without `Makefile`'s `install:` having initialized DOTFILES_RUN_DIR. Own
  # the run directory here so every plugin shares one log and final summary.
  if [[ "$verb" == install && ( -z "${DOTFILES_RUN_DIR:-}" || ! -d "${DOTFILES_RUN_DIR:-}" ) ]]; then
    # shellcheck source=./install_ui.sh
    source "$DOTFILES_CORE/lib/install_ui.sh"
    install_ui_init
    own_ui="$INSTALL_UI_CREATED"
  elif [[ "$verb" == status && ! -d "${DOTFILES_STATUS_DIR:-}" ]]; then
    # shellcheck source=./status.sh
    source "$DOTFILES_CORE/lib/status.sh"
    status_ui_init
    own_ui="$STATUS_UI_CREATED"
  fi

  while IFS=$'\t' read -r name url dir; do
    [[ -d "$dir" ]] || continue
    if [[ ! -f "$dir/deps.conf" ]]; then
      echo "  ⚠️  plugin $name: no deps.conf in ${dir/#$HOME/\~} — skipped"
      continue
    fi
    if [[ "$verb" != install && "$verb" != status ]]; then
      echo ""
      echo "═══ plugin: $name (${dir/#$HOME/\~}) ═══"
    fi
    (
      export MANIFEST_FILE="$dir/deps.conf" DOTFILES_SECTIONS_FILE="$DOTFILES_PLUGIN_SECTIONS.$name"
      case "$verb" in
        link)    bash "$DOTFILES_CORE/install.sh" ;;
        install) export DOTFILES_REPO_LABEL="plugin: $name" DOTFILES_FETCH_SUBMODULES=1
                 bash -c 'source "$0/lib/run.sh" && run_install' "$DOTFILES_CORE" ;;
        check)   bash -c 'source "$0/lib/run.sh" && run_check' "$DOTFILES_CORE" ;;
        status)  export DOTFILES_REPO_LABEL="plugin: $name"
                 bash -c 'source "$0/lib/status.sh" && status_all' "$DOTFILES_CORE" ;;
        *)       echo "plugins_run: unknown verb $verb" >&2; exit 2 ;;
      esac
    ) || rc=1
  done < <(plugins_list)

  if (( own_ui )) && [[ "$verb" == status ]]; then
    status_render || rc=1
    status_ui_cleanup
  elif (( own_ui )); then
    install_ui_render_summary || rc=1
    install_ui_cleanup
  fi
  return $rc
}
