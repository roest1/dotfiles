#!/usr/bin/env bash
# ─── This machine's files in ~/.config/dotfiles ──────────────────────────────
#
#   sections            which of this repo's sections run here
#   sections.<plugin>   which of a plugin's sections run here
#   plugins             which plugins this machine uses
#   theme.conf          fonts, colors and icons (`theme` writes the picks)
#
# They are machine-local, so a pull cannot update them. This does, in `make
# install`, `make link` and `make config`, under one rule for all four:
#
#   A line that starts with ## is dotfiles' and is rewritten every time.
#   Every other line is the machine's, and is kept exactly as it is.
#
# So a section someone commented out stays out and a font someone picked stays
# picked, while a section or a theme key that is new in the repo shows up.
#
# Nothing here decides what gets installed. lib/manifest.sh reads a missing name
# the same way this writes it, so a read-only $HOME costs the tidy file and
# nothing else.

HERE_MACHINE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./manifest.sh
source "$HERE_MACHINE/manifest.sh"
DOTFILES_MACHINE_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles"

# _machine_write <file> <text> [in-place]   returns 1 when the file is unchanged
#
# The new text goes to <file>.new first, so a full disk costs the update and not
# the file: nothing else knows a plugin's url. Then a rename, which is whole or
# not at all. in-place is for theme.conf, which wezterm watches by inode: the
# copy is removed only once the file holds all of it. One still there is from a
# write that broke off halfway, and is left for a person to compare.
_machine_write() {
  local file="$1" text="$2" mode="${3:-}" real new show="${1/#$HOME/\~}"
  [[ -f "$file" && "$(<"$file")" == "$text" ]] && return 1
  real="$(readlink -m "$file")" new="$(readlink -m "$file").new"

  if [[ "$mode" == in-place && -e "$new" ]]; then
    echo "  ⚠️  $show.new is left from a write that broke off. Keep the better of it and $show, then delete it" >&2
    return 1
  fi
  if [[ -e "$real" && ! -w "$real" ]] ||
    ! { mkdir -p "$(dirname "$real")" && printf '%s\n' "$text" >"$new" && [[ "$(<"$new")" == "$text" ]]; } 2>/dev/null; then
    rm -f "$new" 2>/dev/null
    echo "  ⚠️  could not write $show, left as it was" >&2
    return 1
  fi
  if [[ "$mode" == in-place ]]; then
    if { cat "$new" >"$real"; } 2>/dev/null; then rm -f "$new"; return 0; fi
  else
    [[ ! -e "$real" ]] || chmod --reference="$real" "$new"
    mv -f "$new" "$real" 2>/dev/null && return 0
  fi
  echo "  ⚠️  could not finish writing $show; the whole text is in $show.new" >&2
  return 1
}

# The machine's own lines of $1: everything but ## lines, without the blank
# lines they leave at the top. The headers `dots` and `theme` wrote until
# 2026-12 had a single #, and say things that are no longer true, so a file that
# has one loses exactly those lines.
_machine_own_lines() {
  [[ -f "$1" ]] || return 0
  awk '
    NR == FNR { old[$0]; next }
    FNR == 1 && /^# Which sections `make` sweeps on THIS machine/ { dots = 1 }
    /^[[:space:]]*##/ || (($0 in old) && ($0 != "#" || dots)) { next }
    !seen && /^[[:space:]]*$/ { next }
    { seen = 1; print }
  ' <(_machine_old_headers) "$1"
}
_machine_old_headers() {
  cat <<'OLD'
# Which sections `make` sweeps on THIS machine. Written by `dots`.
# Machine-local: not in git, not linked, not in deps.conf — same
# footing as ~/.bash_local.
#
# A commented line is a section this machine skips. Naming one
# explicitly still wins: `make install claude` installs it whether or
# not it is ticked here, which is what makes this a preference rather
# than a wall.
# DELETE THIS FILE to go back to following deps.conf, which is not the
# same as ticking everything: with the file present, a section added
# to deps.conf later arrives switched OFF, because this file lists the
# sections it knew about. Without it, every section is always in.
# Written by `theme`. Machine-local: not in git, not linked, not in
# deps.conf — same footing as ~/.bash_local.
# Read by wezterm/wezterm.lua and nvim/lua/external/theme.lua. Delete this
# file to get the defaults.
OLD
}

# _machine_flip <reader> <lines> <on> <off>
#
# The machine's own lines with the named ones switched on or off, by adding or
# removing the # and nothing else, so a note behind a name stays. <on> and <off>
# are space-padded lists, like SECTIONS_ON. <reader> is sections_line or
# plugins_line.
#
# Of several commented lines with one name, the first is the one that comes back,
# and the one the picker shows. So a plugin's line that is switched off moves above
# an older commented line of that name, or its url would be lost to the old one.
_machine_flip() {
  local reader="$1" lines="$2" on="$3" off="$4" raw live=" " was i
  local -a out=() old=() # old: the name on a line that was commented already
  while IFS= read -r raw; do
    if "$reader" "$raw" && (( ! LINE_OFF )); then live+="$LINE_NAME "; fi
  done <<<"$lines"
  while IFS= read -r raw; do
    was=""
    if "$reader" "$raw"; then
      (( ! LINE_OFF )) || was="$LINE_NAME"
      if (( ! LINE_OFF )) && [[ "$off" == *" $LINE_NAME "* ]]; then
        raw="# $raw"
        for (( i = 0; i < ${#out[@]}; i++ )); do
          [[ "$reader" == plugins_line && "${old[i]}" == "$LINE_NAME" ]] || continue
          out=("${out[@]:0:i}" "$raw" "${out[@]:i}") old=("${old[@]:0:i}" "" "${old[@]:i}")
          continue 2
        done
      elif (( LINE_OFF )) && [[ "$on" == *" $LINE_NAME "* && "$live" != *" $LINE_NAME "* ]]; then
        raw="${raw/\#/}" raw="${raw# }"
        live+="$LINE_NAME "
      fi
    fi
    out+=("$raw") old+=("$was")
  done <<<"$lines"
  printf '%s\n' "${out[@]}"
}

# machine_sync_sections <deps.conf> <sections file> [plugin] [on] [off]
#
# <on> and <off> are the picker's answers, space-padded lists of section names
# and *. They go into the same single write, so a file is never left complete but
# without the answers. With them nothing is printed: the picker says it.
#
# A file with no * line is from before 2026-12, or written by hand to narrow a
# machine (`printf '%s\n' bash nvim > sections`). Its contract was "exactly
# these names", so what it leaves out is added commented and the * line is too:
# syncing never turns on something a machine was running without.
machine_sync_sections() {
  # shellcheck disable=SC2034  # read by manifest_sections
  local MANIFEST_FILE="$1" DOTFILES_SECTIONS_FILE="$2" plugin="${3:-}" on="${4:-}" off="${5:-}"
  [[ -n "$DOTFILES_SECTIONS_FILE" ]] || return 0
  local file="$DOTFILES_SECTIONS_FILE" had=0 mark="" own added="" text s
  [[ -f "$file" ]] && had=1

  sections_read
  own="$(_machine_own_lines "$file")"
  [[ "$SECTIONS_NEW" == on ]] || mark="# "
  [[ -n "$SECTIONS_NEW" && "$had" == 1 ]] || own="$mark*${own:+$'\n'$own}"

  while IFS= read -r s; do
    [[ "$SECTIONS_ON$SECTIONS_OFF" == *" $s "* ]] && continue
    own+=$'\n'"$mark$s"
    added+="${added:+, }$s"
  done < <(manifest_sections)
  [[ -z "$on$off" ]] || own="$(_machine_flip sections_line "$own" "$on" "$off")"

  text="## Which sections of ${plugin:-dotfiles} this machine installs. \`make config\` is a
## screen for it. Or edit it here: dotfiles rewrites only the ## lines, and adds a
## section this list is missing.
##
##   name     on
##   # name   off
##   *        a section added to ${plugin:-dotfiles} later arrives on. Make it \"# *\" and
##            it arrives off. At a terminal, \`make install\` asks first.
##
## To skip a section, comment its line out. DELETING THE LINE DOES NOT SKIP IT:
## the name comes back, on or off as the * line says."
  [[ -n "$plugin" ]] || text+="
## \`make install <name>\` installs a section even when it is off here."

  _machine_write "$file" "$text"$'\n\n'"$own" || return 0
  [[ -z "$on$off" ]] || return 0
  if (( ! had )); then
    echo "  ➡️  wrote ${file/#$HOME/\~}: every section is on"
  elif [[ -n "$added" ]]; then
    echo "  ➡️  ${file/#$HOME/\~}: added $added ($([[ -n "$mark" ]] && echo "off, uncomment to install" || echo on))"
  fi
}

# No names to add: which plugins exist is nowhere but in this file, because the
# list names private repos and this repo is public. <on>, <off> and <add>, whole
# lines, are the picker's answers.
#
# machine_sync_plugins <plugins file> [on] [off] [add]
machine_sync_plugins() {
  local file="$1" on="${2:-}" off="${3:-}" add="${4:-}" own text
  own="$(_machine_own_lines "$file")"
  [[ -z "$on$off" ]] || own="$(_machine_flip plugins_line "$own" "$on" "$off")"
  [[ -z "$add" ]] || own+="${own:+$'\n'}$add"
  text="## The plugins this machine uses: other repos installed by dotfiles' engine.
## \`make config\` is a screen for it. Or edit it here: dotfiles rewrites only the
## ## lines.
##
##   name   git-url   [clone dir]
##
## To drop a plugin, comment its line out. A DELETED LINE IS GONE: this file is
## the only place that knows the url, so dotfiles cannot put it back.
## Which of a plugin's sections run here is in sections.<name>, beside this file."
  _machine_write "$file" "$text${own:+$'\n\n'$own}" || true
}

# Every key a reader takes, with the reader's default. tools/test-machine.sh
# compares this list with wezterm.lua, nvim's theme.lua and theme-tui.
machine_theme_defaults() {
  cat <<'KEYS'
shell.font = 0xProto Nerd Font
shell.colors = rose-pine
shell.opacity = 1
nvim.ui.font = 0xProto Nerd Font
nvim.ui.colors = dracula
nvim.ui.transparent = true
nvim.editor.font = JetBrainsMono Nerd Font
nvim.editor.colors = onedark
nvim.editor.transparent = true
claude.font = 0xProto Nerd Font
icons = material
KEYS
}

# A key the machine has not set is listed behind ##, with its default, and not
# written live. A live line is a pick: it would hold the machine to today's
# default when the repo's changes, as four of them did on 2026-12-04.
machine_sync_theme() {
  local file="$1" own unset="" line key text
  own="$(_machine_own_lines "$file")"
  while IFS= read -r line; do
    key="${line%% =*}"
    grep -qE "^[[:space:]]*${key//./\\.}[[:space:]]*=[[:space:]]*[^[:space:]]" <<<"$own" && continue
    unset+="
##   $line"
  done < <(machine_theme_defaults)
  text="## This machine's fonts, colors and icons. \`theme\` writes the picks; edit it by
## hand if you like. dotfiles rewrites only the ## lines."
  if [[ -n "$unset" ]]; then
    text+="
##
## Not set here, so these follow dotfiles' defaults. To set one, write it below
## without the ##. An nvim.editor key left out follows an nvim.ui key you set.
##$unset"
  fi
  _machine_write "$file" "$text${own:+$'\n\n'$own}" in-place || true
}

# Everything, for the core and each plugin already cloned (plugins_fetch does a
# fresh clone's). Needs lib/plugins.sh, which sources this file.
machine_sync() {
  machine_sync_sections "$HERE_MACHINE/../deps.conf" "$DOTFILES_SECTIONS_FILE"
  machine_sync_plugins "$DOTFILES_PLUGINS_FILE"
  machine_sync_theme "$DOTFILES_MACHINE_DIR/theme.conf"
  local name dir
  while IFS=$'\t' read -r name _ dir; do
    [[ -f "$dir/deps.conf" ]] || continue
    machine_sync_sections "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$name" "$name"
  done < <(plugins_list)
}
