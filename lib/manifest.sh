#!/usr/bin/env bash
# ─── deps.conf parser ────────────────────────────────────────────────────────
#
# The manifest is the single source of truth for what this repo links and
# installs. Everything else (install.sh, the Makefile, check) reads it through
# here, so adding a program is a section in deps.conf and nothing else.
#
# Deliberately a plain `read` loop, not a config library: the file has to stay
# greppable, diff-friendly, and parseable on a machine where the only thing you
# can count on is bash.
#
# Usage:
#   source lib/manifest.sh
#   manifest_sections                       # section names, in file order
#   manifest_lines <kind> [section...]      # kind = link|tool|post
#
# manifest_lines emits one record per line, fields tab-separated. With no
# section filter it emits every section's lines.
#
# Every section is visible wherever this file is read. There is no per-section
# platform filter and no `platform` line type: every target is Fedora or RHEL.

MANIFEST_FILE="${MANIFEST_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/deps.conf}"

# The repo a manifest's paths are relative to: link sources, <section>/deps.sh
# hooks, and the cwd of `post` commands. It is the manifest's own directory,
# which for this repo is the repo root -- and for a plugin (lib/plugins.sh) is
# the plugin's clone, which is what lets one engine run both.
# shellcheck disable=SC2034  # read by install.sh, run.sh and status.sh
MANIFEST_ROOT="$(cd "$(dirname "$MANIFEST_FILE")" && pwd)"

# List section names in the order they appear.
manifest_sections() {
  local raw line

  [[ -f "$MANIFEST_FILE" ]] || { echo "manifest not found: $MANIFEST_FILE" >&2; return 1; }

  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue

    [[ "$line" =~ ^\[([A-Za-z0-9_-]+)\] ]] && printf '%s\n' "${BASH_REMATCH[1]}"
  done < "$MANIFEST_FILE"
  # Otherwise the status is the last line's failed match, and a caller under
  # `set -e -o pipefail` stops on a list that was read in full.
  return 0
}

# One record per section that describes itself: name<TAB>description. The text is
# the first sentence of the `# [name] — ...` comment above the section, which may
# run over several lines. The picker (lib/picker.sh) shows it.
manifest_about() {
  local raw name="" text=""
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    if [[ "$raw" =~ ^#\ \[([A-Za-z0-9_-]+)\]\ (—|-)\ +(.*)$ ]]; then
      name="${BASH_REMATCH[1]}" text="${BASH_REMATCH[3]}"
    elif [[ -n "$name" && "$raw" =~ ^#\ +([^#[:space:]].*)$ ]]; then
      text+=" ${BASH_REMATCH[1]}"
    elif [[ -n "$name" ]]; then
      text+="."
    fi
    [[ -n "$name" && "$text " == *". "* ]] || continue
    text="$text "
    text="${text%%. *}"
    printf '%s\t%s\n' "$name" "${text^}"
    name=""
  done < "$MANIFEST_FILE"
}

# ─── This machine's sections ─────────────────────────────────────────────────
#
# deps.conf is the CATALOGUE: everything this repo knows how to install, the
# same on every machine, in git. This file is the per-machine SUBSET — the
# laptop with no wezterm, the server with no nvim, the box that does not want
# a Rust toolchain — and it is deliberately not in the work tree.
#
# That placement is the whole point, and it is the argument ~/.bash_local
# already settles. "Toggling is commenting" is true of deps.conf and it is why
# this file has to exist: commenting a line there is a TRACKED EDIT, so a
# machine-local preference becomes a diff you carry forever or commit by
# accident. Outside the tree git cannot see it — it cannot be committed, cannot
# leak one machine's choices into another's checkout, and cannot be deleted by
# someone rewriting .gitignore. Inside the tree it would be protected only by a
# rule that `git add -f` overrides.
#
# One name a line. A commented name is off: the same idiom as deps.conf, because
# there is no second one worth learning. A name that is in neither form is
# decided by the `*` line, which stands for every section the file does not name:
#
#   *      on. A section added to deps.conf later arrives on.
#   # *    off. The machine runs what it names and nothing arrives unasked.
#   (no * line)   off, as `# *`. That is a file from before 2026-12, or one
#          written by hand to narrow a machine, and both meant "exactly these".
#
# So deleting a name does not skip it where `*` is live. No file at all is every
# section. `make install` and `make link` write the file and keep it complete
# (lib/machine.sh); nothing here depends on their having run.
#
# `-` rather than `:-`: set to the EMPTY string, there is no file, so every
# section runs. lib/plugins.sh sets it per plugin, to sections.<name> beside this
# one -- this file names core sections, and read against a plugin's manifest it
# would skip all of the plugin's.
DOTFILES_SECTIONS_FILE="${DOTFILES_SECTIONS_FILE-${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/sections}"

# Sort the file's lines into SECTIONS_ON and SECTIONS_OFF (space-padded lists, so
# " $name " matches whole names), SECTIONS_NEW (on, off, or empty with no * line)
# and SECTIONS_BAD (live lines that cannot be a name). A comment of more than one
# word is prose, and ## lines are lib/machine.sh's.
# shellcheck disable=SC2034  # read by lib/machine.sh too
sections_read() {
  SECTIONS_ON=" " SECTIONS_OFF=" " SECTIONS_NEW="" SECTIONS_BAD=()
  if [[ ! -f "$DOTFILES_SECTIONS_FILE" ]]; then SECTIONS_NEW=on; return 0; fi

  local raw
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    sections_line "$raw" || continue
    if [[ "$LINE_NAME" == '*' ]]; then
      if (( ! LINE_OFF )); then SECTIONS_NEW=on; elif [[ -z "$SECTIONS_NEW" ]]; then SECTIONS_NEW=off; fi
    elif [[ "$LINE_NAME" == *[[:space:]]* ]]; then
      SECTIONS_BAD+=("$LINE_NAME")
    elif (( LINE_OFF )); then
      SECTIONS_OFF+="$LINE_NAME "
    else
      SECTIONS_ON+="$LINE_NAME "
    fi
  done < "$DOTFILES_SECTIONS_FILE"
}

# What one line of the file says: LINE_NAME, and LINE_OFF 1 when it is commented
# out. Fails on a line that names nothing. A live line of several words is
# returned, for the warning. lib/machine.sh flips lines through this too, so what
# it flips and what is read here cannot differ.
sections_line() {
  local line="${1#"${1%%[![:space:]]*}"}"
  LINE_NAME="" LINE_OFF=0
  if [[ "$line" == '#'* ]]; then LINE_OFF=1 line="${line#\#}"; fi
  line="${line%%#*}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [[ -n "$line" ]] || return 1
  [[ "$LINE_OFF" == 0 || "$line" != *[[:space:]]* ]] || return 1
  LINE_NAME="$line"
}

# This machine's sections, in deps.conf's order.
manifest_enabled() {
  local s all=" " name
  sections_read
  while IFS= read -r s; do
    all+="$s "
    if [[ "$SECTIONS_ON" == *" $s "* ]]; then
      printf '%s\n' "$s"
    elif [[ "$SECTIONS_NEW" == on && "$SECTIONS_OFF" != *" $s "* ]]; then
      printf '%s\n' "$s"
    fi
  done < <(manifest_sections)

  # A name that is not in the manifest is a typo, and a typo that silently
  # installs nothing is the failure this file exists to prevent. Said on stderr
  # so it cannot land in a pipe CI greps; the names that ARE real still run.
  local -a live
  read -ra live <<<"$SECTIONS_ON"
  for name in ${live[@]+"${live[@]}"} ${SECTIONS_BAD[@]+"${SECTIONS_BAD[@]}"}; do
    [[ "$all" == *" $name "* ]] && continue
    echo "warning: $DOTFILES_SECTIONS_FILE names '$name', which is not a section in deps.conf" >&2
  done
}

# The sections a command should act on: the ones asked for, or this machine's
# set when none were.
#
# Naming a section explicitly always wins. Opting out of [claude] is a
# statement about the default sweep, not a lock — `make install claude` still
# installs it, which is what makes the file a preference rather than a wall.
manifest_scope() {
  if (( $# )); then
    printf '%s\n' "$@"
  else
    manifest_enabled
  fi
}

# Fill MANIFEST_SCOPE with the scope, and say whether there is anything in it.
#
# The empty case is the trap this exists for. `manifest_lines tool` with no
# section arguments means EVERY section — that is what makes a bare
# `make install` work — so a sections file with everything commented out would
# expand to no arguments and quietly install the lot. Exactly backwards.
# Callers check the return rather than the array length, so the mistake is
# impossible to make twice.
#
#   manifest_scope_into "$@" || return 0
#   run_something ${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"}
#
# A FIXED GLOBAL rather than `local -n dest`, and a read loop rather than
# `mapfile`. Both are bash 4+, and this was written while macOS's /bin/bash 3.2
# was a CI target, where both failed outright (`local: -n: invalid option`,
# `mapfile: command not found`). macOS is gone (docs/decisions/macos.md); the
# shape stays because every target still has to be shellcheck-clean and a
# global plus a read loop is the version that is.
#
# A global is the honest trade. The alternative that keeps a caller-named
# array on 3.2 is eval, which turns a caller's variable name into code.
MANIFEST_SCOPE=()
manifest_scope_into() {
  MANIFEST_SCOPE=()
  local _line
  while IFS= read -r _line; do
    [[ -n "$_line" ]] || continue
    MANIFEST_SCOPE+=("$_line")
  done < <(manifest_scope "$@")

  (( ${#MANIFEST_SCOPE[@]} )) && return 0
  echo "no sections enabled in $DOTFILES_SECTIONS_FILE — comment a line back in," >&2
  echo "or delete the file to get every section" >&2
  return 1
}

# NOT `manifest_sections | grep -qxF "$1"`. Callers run under `set -o pipefail`
# (install.sh, and the Makefile recipes), where that spelling is a race: `grep
# -q` exits the moment it matches, manifest_sections takes SIGPIPE still
# writing, and pipefail reports 141 for the pipeline — so a section that IS
# present reads as absent. It depends on whether the producer finishes before
# the consumer leaves, which is why it passed on one CI runner and failed on
# two. Process substitution has no pipeline status to poison.
manifest_has_section() {
  local name
  while IFS= read -r name; do
    [[ "$name" == "$1" ]] && return 0
  done < <(manifest_sections)
  return 1
}

# manifest_lines <kind> [section...]
#
# Emits tab-separated records for the requested kind:
#   link  ->  <section>\t<repo-path>\t<dest>
#   tool  ->  <section>\t<provider>\t<command>\t<package>
#   post  ->  <section>\t<command line>
#
# Commented lines are skipped — that IS the toggle mechanism, so it must be
# the first thing this loop does and must never be worked around.
manifest_lines() {
  local want_kind="$1"; shift
  local -a want_sections=("$@")
  local section="" kind a b c rest

  [[ -f "$MANIFEST_FILE" ]] || { echo "manifest not found: $MANIFEST_FILE" >&2; return 1; }

  while IFS= read -r raw || [[ -n "$raw" ]]; do
    # strip trailing inline comments, then surrounding whitespace
    local line="${raw%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue

    # section header
    if [[ "$line" =~ ^\[([A-Za-z0-9_-]+)\]$ ]]; then
      section="${BASH_REMATCH[1]}"
      continue
    fi

    # filter by requested sections
    if [[ ${#want_sections[@]} -gt 0 ]]; then
      local match=0 s
      for s in "${want_sections[@]}"; do [[ "$s" == "$section" ]] && match=1; done
      [[ $match -eq 1 ]] || continue
    fi

    read -r kind a b c rest <<<"$line"
    [[ "$kind" == "$want_kind" ]] || continue

    case "$kind" in
      link)
        # expand ~ in the destination
        printf '%s\t%s\t%s\n' "$section" "$a" "${b/#\~/$HOME}"
        ;;
      tool)
        # provider command [package]; package defaults to command
        printf '%s\t%s\t%s\t%s\n' "$section" "$a" "$b" "${c:-$b}"
        ;;
      post)
        # everything after `post` is the command line
        printf '%s\t%s\n' "$section" "$(echo "$a $b $c $rest" | sed 's/[[:space:]]*$//')"
        ;;
    esac
  done < "$MANIFEST_FILE"
}

# Validate that requested sections exist; print a useful error if not.
manifest_validate_sections() {
  local s rc=0
  for s in "$@"; do
    if manifest_has_section "$s"; then
      continue
    fi

    echo "Unknown section: $s" >&2
    echo "Available: $(manifest_sections | tr '\n' ' ')" >&2
    rc=1
  done
  return $rc
}
