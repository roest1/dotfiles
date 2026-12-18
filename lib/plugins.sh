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

# What one line of the plugins file says: LINE_NAME, LINE_URL and LINE_DIR, with
# LINE_OFF 1 when it is commented out. Fails with 1 on a line that names nothing,
# and with 2 on a live line that cannot be read. A commented line has to look like
# a plugin in full, url included, or it is prose.
plugins_line() {
  local line="${1#"${1%%[![:space:]]*}"}" extra
  LINE_NAME="" LINE_URL="" LINE_DIR="" LINE_OFF=0
  [[ "$line" != '##'* ]] || return 1
  if [[ "$line" == '#'* ]]; then LINE_OFF=1 line="${line#\#}"; fi
  read -r LINE_NAME LINE_URL LINE_DIR extra <<<"${line%%#*}"
  [[ -n "$LINE_NAME" ]] || return 1
  if [[ -z "$LINE_URL" || -n "$extra" ]] || ! plugins_is_name "$LINE_NAME" ||
    { (( LINE_OFF )) && ! plugins_is_url "$LINE_URL"; }; then
    LINE_NAME=""
    return $(( LINE_OFF ? 1 : 2 ))
  fi
  LINE_DIR="${LINE_DIR:-$DOTFILES_PLUGIN_HOME/$LINE_NAME}"
  LINE_DIR="${LINE_DIR/#\~/$HOME}"
}

# A name is a file name twice over: sections.<name> beside the plugins file, and
# the clone's default directory. So letters, digits, `.`, `-` and `_`, as repo
# names are (`.github`), but never `.` or `..`, which would name the directory
# itself or its parent.
plugins_is_name() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+$ && "$1" != . && "$1" != .. ]]
}

# ssh://, https:// and the like, user@host:path, host:path with a host from
# ~/.ssh/config, or a path on this machine. The host starts with a letter, so a
# time of day in a comment is not one.
plugins_is_url() {
  [[ "$1" == *://?* || "$1" == ?*@?*:?* || "$1" == /?* || "$1" =~ ^[A-Za-z][A-Za-z0-9._-]*:. ]]
}

# One record per plugin: name<TAB>url<TAB>dir. Comments and blank lines are
# skipped the way deps.conf's are; a malformed line warns on stderr and is
# skipped rather than guessed at.
plugins_list() {
  [[ -f "$DOTFILES_PLUGINS_FILE" ]] || return 0
  local raw rc
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    rc=0; plugins_line "$raw" || rc=$?
    if (( rc == 2 )); then
      echo "warning: $DOTFILES_PLUGINS_FILE: cannot read '$raw' (want: name url [dir])" >&2
    elif (( rc == 0 && ! LINE_OFF )); then
      printf '%s\t%s\t%s\n' "$LINE_NAME" "$LINE_URL" "$LINE_DIR"
    fi
  done < "$DOTFILES_PLUGINS_FILE"
}

# Clone what is missing. Never pulls: `make install` does not pull this repo
# either, and updating is a separate, deliberate step (`make update`, lib/update.sh).
#
# `early` is lib/picker.sh's, which clones before the install so it can ask which
# of the plugin's sections to run. It writes no sections file, because that is the
# answer, and is quiet about a failure: the install tries again and says so.
plugins_fetch() {
  local name url dir early="${1:-}"
  while IFS=$'\t' read -r name url dir; do
    if [[ -d "$dir/.git" ]]; then
      continue
    elif [[ -e "$dir" ]]; then
      [[ -z "$early" ]] || continue
      echo "  ⚠️  plugin $name: $dir exists and is not a git clone — skipped"
      continue
    fi
    echo "  ➡️  cloning plugin $name -> ${dir/#$HOME/\~}"
    install_ui_pause
    local clone_rc=0
    git clone --quiet "$url" "$dir" 2>/dev/null || clone_rc=$?
    if [[ -z "$early" && -f "$dir/deps.conf" ]]; then
      machine_sync_sections "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$name" "$name"
    fi
    install_ui_resume
    if (( clone_rc != 0 )) && [[ -z "$early" ]]; then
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
