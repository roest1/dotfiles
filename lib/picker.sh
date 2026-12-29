#!/usr/bin/env bash
# ─── Which sections and plugins this machine gets, asked in the terminal ─────
#
# A screen over ~/.config/dotfiles/sections, sections.<plugin> and plugins, so
# nobody has to open them in an editor. `make install` and `make link` open it
# when there is something to decide: a first install, or a section this machine's
# file does not name yet. `make config` opens it any time. bootstrap.sh opens it
# before the GitHub login that a plugin added here may need.
#
# It decides nothing by itself. Rows come from lib/manifest.sh and lib/plugins.sh,
# and the answers are saved by lib/machine.sh as the same commented and
# uncommented lines a person would write. No second reader, no new file.
#
# - Nothing is written before the Enter that saves. While something new has not had
#   the cursor on it, Enter goes there instead. Esc and Ctrl-C stop the whole `make`.
# - No terminal, no question: the files are completed as if this did not exist.
# - In bash, although this repo's screens are Rust TUIs: those are built by
#   [theme], in the install this runs before.
#
#   picker_install          ask if needed, clone new plugins, ask about those
#   picker_link             ask if needed; no network
#   picker_config           ask
#   picker_ask_if_needed    the question alone, for bootstrap.sh
#   picker_first_install    has this machine never chosen?
#   picker_offer_theme      offer `theme` after a first install
#
# Tests: tools/test-picker.sh, on a PTY.

HERE_PICKER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./plugins.sh
source "$HERE_PICKER/plugins.sh"
PICKER_CORE_CONF="$DOTFILES_CORE/deps.conf"

# ─── When to ask ─────────────────────────────────────────────────────────────

# Both ends, because it reads keys from one and draws on the other. Under
# `curl | bash` stdin is the script, so bootstrap.sh hands its terminal over.
picker_terminal() { [[ -t 0 && -t 1 && "${TERM:-dumb}" != dumb ]]; }

picker_first_install() {
  [[ -n "${DOTFILES_FIRST_INSTALL:-}" ]] ||
    [[ -n "$DOTFILES_SECTIONS_FILE" && ! -e "$DOTFILES_SECTIONS_FILE" ]]
}

# _picker_unnamed <deps.conf> <sections file>: is a section missing from the file?
_picker_unnamed() {
  # shellcheck disable=SC2034  # read by manifest_sections
  local MANIFEST_FILE="$1" DOTFILES_SECTIONS_FILE="$2" s
  [[ -n "$DOTFILES_SECTIONS_FILE" ]] || return 1
  sections_read
  while IFS= read -r s; do
    [[ "$SECTIONS_ON$SECTIONS_OFF" == *" $s "* ]] || return 0
  done < <(manifest_sections)
  return 1
}

picker_needed() {
  local name dir
  _picker_unnamed "$PICKER_CORE_CONF" "$DOTFILES_SECTIONS_FILE" && return 0
  while IFS=$'\t' read -r name _ dir; do
    [[ -f "$dir/deps.conf" ]] || continue
    _picker_unnamed "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$name" && return 0
  done < <(plugins_list 2>/dev/null)
  return 1
}

# ─── The rows ────────────────────────────────────────────────────────────────
#
# Parallel arrays, one entry a row. Everything a frame shows is worked out here,
# once, so a key press forks nothing.
#
#   R_KIND   head | gap | section | star | plugin | add
#   R_SCOPE  "" for this repo, or the plugin the row belongs to
#   R_ON     the box now        R_WAS  the box as the file has it
#   R_INFO   the panel's lines: label<TAB>value

_picker_row() { # kind scope name desc on new [info]
  R_KIND+=("$1") R_SCOPE+=("$2") R_NAME+=("$3") R_DESC+=("$4")
  R_ON+=("$5") R_WAS+=("$5") R_NEW+=("$6") R_INFO+=("${7:-}")
}

# _picker_tools <section>: what it needs, grouped by what installs it. For a ||
# chain that is the first provider, the one tried first.
_picker_tools() {
  local want="$1" section spec cmd label found=0 l
  local here="" pkg="" mise="" uv="" cargo="" manual=""
  while IFS=$'\t' read -r section spec cmd _; do
    [[ "$section" == "$want" ]] || continue
    found=1
    if command -v "$cmd" >/dev/null 2>&1; then here+=", $cmd"; continue; fi
    case "${spec%%||*}" in
      pkg) pkg+=", $cmd" ;; mise) mise+=", $cmd" ;; uv) uv+=", $cmd" ;;
      cargo) cargo+=", $cmd" ;; *) manual+=", $cmd" ;;
    esac
  done <<<"$PICKER_TOOLS"
  REPLY=""
  for label in "already here:$here" "dnf, with sudo:$pkg" "mise:$mise" "uv:$uv" "cargo:$cargo" "own installer:$manual"; do
    l="${label#*:}"
    [[ -z "$l" ]] || REPLY+="${label%%:*}"$'\t'"${l#, }"$'\n'
  done
  (( found )) || REPLY="tools"$'\t'"none, only config"$'\n'
}

# _picker_sections <deps.conf> <sections file> <scope>
_picker_sections() {
  # shellcheck disable=SC2034  # read by manifest_sections and manifest_lines
  local MANIFEST_FILE="$1" DOTFILES_SECTIONS_FILE="$2" scope="$3"
  local PICKER_TOOLS about s desc on new has=0 file="${2/#$HOME/\~}"
  [[ -f "$2" ]] && has=1
  PICKER_TOOLS="$(manifest_lines tool)"
  about=$'\n'"$(manifest_about)"$'\n'
  sections_read
  while IFS= read -r s; do
    on=0 new=0 desc=""
    if [[ "$SECTIONS_ON" == *" $s "* ]]; then on=1
    elif [[ "$SECTIONS_OFF" != *" $s "* ]]; then
      new="$has"
      [[ "$SECTIONS_NEW" != on ]] || on=1
      # A plugin with no file was just added, so all of it is new here.
      [[ -z "$scope" || "$P_FIRST" == 1 ]] || new=1
    fi
    [[ "$about" != *$'\n'"$s"$'\t'* ]] || { desc="${about#*$'\n'"$s"$'\t'}"; desc="${desc%%$'\n'*}"; }
    _picker_tools "$s"
    _picker_row section "$scope" "$s" "$desc" "$on" "$new" "$REPLY"
  done < <(manifest_sections)
  on=0; [[ "$SECTIONS_NEW" != on ]] || on=1
  _picker_row star "$scope" '*' "Sections ${scope:-dotfiles} adds later start ticked" "$on" 0 \
    "in the file"$'\t'"the * line of $file"$'\n'"what it does"$'\t'"You are still asked about a new section. Its box starts as this one is, and with no terminal to ask on, this decides."$'\n'
}

_picker_load() {
  R_KIND=() R_SCOPE=() R_NAME=() R_DESC=() R_ON=() R_WAS=() R_NEW=() R_INFO=()
  # Set to the empty string there is no file, and every section of this repo runs
  # (lib/manifest.sh): nothing to choose, and nowhere to keep it.
  if [[ -n "$DOTFILES_SECTIONS_FILE" ]]; then
    _picker_row head "" dotfiles "" 0 0
    _picker_sections "$PICKER_CORE_CONF" "$DOTFILES_SECTIONS_FILE" ""
    _picker_row gap "" "" "" 0 0
  fi
  _picker_row head "" plugins "" 0 0

  # Live lines first, so a name that is both on and commented out is one row, on.
  local raw pass seen=" " on info
  for pass in 0 1; do
    [[ -f "$DOTFILES_PLUGINS_FILE" ]] || break
    while IFS= read -r raw || [[ -n "$raw" ]]; do
      plugins_line "$raw" || continue
      [[ "$LINE_OFF" == "$pass" && "$seen" != *" $LINE_NAME "* ]] || continue
      seen+="$LINE_NAME "
      on=$(( ! LINE_OFF ))
      info="clone"$'\t'"${LINE_DIR/#$HOME/\~}"$'\n'
      if [[ -f "$LINE_DIR/deps.conf" ]]; then
        _picker_row plugin "$LINE_NAME" "$LINE_NAME" "$LINE_URL" "$on" 0 "$info"
        _picker_sections "$LINE_DIR/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$LINE_NAME" "$LINE_NAME"
      else
        info+="sections"$'\t'"asked about once \`make install\` has cloned it"$'\n'
        _picker_row plugin "$LINE_NAME" "$LINE_NAME" "$LINE_URL" "$on" 0 "$info"
      fi
    done < "$DOTFILES_PLUGINS_FILE"
  done
  _picker_row add "" "+ add a plugin" "" 0 0 \
    "a plugin"$'\t'"another repo with its own deps.conf, installed by dotfiles"$'\n'
}

# The rows on show, as indexes: a plugin that is off hides its sections.
_picker_visible() {
  local i off=" "
  P_VIS=()
  for (( i = 0; i < ${#R_KIND[@]}; i++ )); do
    if [[ "${R_KIND[i]}" == plugin && "${R_ON[i]}" == 0 ]]; then off+="${R_NAME[i]} "; fi
    [[ "${R_KIND[i]}" != plugin && -n "${R_SCOPE[i]}" && "$off" == *" ${R_SCOPE[i]} "* ]] || P_VIS+=("$i")
  done
}

# Sets P_LEFT, how many new rows on show the cursor has not been on, and P_NEXT,
# the place in P_VIS of the next one, going round from the bottom to the top.
#
# None on a first install: everything is new there, so nothing is marked as new,
# and a stop at each row would be a stop at the whole list.
_picker_unseen() {
  local n at count=${#P_VIS[@]}
  P_LEFT=0 P_NEXT=-1
  [[ "$P_FIRST" == 0 ]] || return 0
  for (( n = 1; n < count; n++ )); do
    at=$(( (P_CUR + n) % count ))
    [[ "${R_NEW[P_VIS[at]]}" == 1 && -z "${P_SEEN[P_VIS[at]]:-}" ]] || continue
    P_LEFT=$(( P_LEFT + 1 ))
    (( P_NEXT >= 0 )) || P_NEXT=$at
  done
}

# ─── Drawing ─────────────────────────────────────────────────────────────────

_picker_size() {
  local size
  size="$(stty size 2>/dev/null)" || size="24 80"
  P_ROWS="${size%% *}" P_COLS="${size##* }"
  # A terminal nobody has sized reports 0 0.
  [[ "$P_ROWS" =~ ^[1-9][0-9]*$ ]] || P_ROWS=24
  [[ "$P_COLS" =~ ^[1-9][0-9]*$ ]] || P_COLS=80
}

_picker_cut() { # text width -> REPLY
  REPLY="$1"
  if (( ${#REPLY} > $2 )); then
    if (( $2 > ${#P_DOTS} )); then REPLY="${REPLY:0:$2 - ${#P_DOTS}}$P_DOTS"; else REPLY=""; fi
  fi
}

# Adds label and value to P_PANEL, the value wrapped at words beside the label.
_picker_panel_add() {
  local label="$1" rest="$2" width=$(( P_COLS - 20 )) line
  (( width > 76 )) && width=76
  (( width > 10 )) || width=10
  while [[ -n "$rest" ]]; do
    line="$rest"
    if (( ${#rest} > width )); then
      line="${rest:0:width + 1}"
      if [[ "$line" == *' '* ]]; then line="${line% *}"; else line="${rest:0:width}"; fi
    fi
    rest="${rest:${#line}}" rest="${rest# }"
    printf -v line '  %s%-15s%s %s' "$TTY_GRAY" "$label" "$TTY_OFF" "$line"
    P_PANEL+=("$line")
    label=""
  done
}

_picker_panel() {
  local i="$1" label value
  P_PANEL=()
  if [[ "${R_KIND[i]}" == section && "${R_WAS[i]}" == 1 && "${R_ON[i]}" == 0 && "${R_NEW[i]}" == 0 && "$P_FIRST" == 0 ]]; then
    _picker_panel_add "switched off" "Nothing is uninstalled. What it installed stays until you remove it."
  fi
  if (( ${#R_DESC[i]} > P_DESC_W )); then _picker_panel_add "what it is" "${R_DESC[i]}"; fi
  while IFS=$'\t' read -r label value; do
    [[ -z "$label" ]] || _picker_panel_add "$label" "$value"
  done <<<"${R_INFO[i]}"
}

_picker_rule() { # title -> REPLY
  local n=$(( P_COLS - ${#1} - 6 )) line=""
  (( n < 94 )) || n=94
  while (( n-- > 0 )); do line+="$P_DASH"; done
  REPLY="$TTY_BOLD$P_DASH$P_DASH$P_DASH $1 $line$TTY_NORM"
}

_picker_line() { # row cursor? -> REPLY
  local i="$1" cur="$2" ind="" ptr="  " box tick="" name desc="" tag="" c="" dc="" b="" w
  case "${R_KIND[i]}" in
    gap) REPLY=""; return ;;
    head) REPLY=" $TTY_BOLD$TTY_INFO${R_NAME[i]}$TTY_OFF$TTY_NORM"; return ;;
  esac
  if [[ "$cur" == 1 ]]; then ptr="$TTY_BOLD$TTY_ACCENT$P_PTR$TTY_OFF$TTY_NORM " b="$TTY_BOLD"; fi
  if [[ "${R_KIND[i]}" == add ]]; then
    REPLY=" $ptr  $b$TTY_GRAY${R_NAME[i]}$TTY_OFF$TTY_NORM"; return
  fi
  [[ -z "${R_SCOPE[i]}" || "${R_KIND[i]}" == plugin ]] || ind="  "
  if [[ "${R_ON[i]}" == 1 ]]; then tick=X c="$TTY_OK"
  elif [[ "$cur" == 1 ]]; then c="$TTY_GRAY" dc="$TTY_GRAY"
  else c="$TTY_FAINT" dc="$TTY_FAINT"; fi
  box="[ ${tick:- } ]"
  _picker_cut "${R_NAME[i]}" $(( P_NAME_W - ${#ind} )); name="$REPLY"
  w="$P_DESC_W"
  if [[ "${R_NEW[i]}" == 1 ]]; then tag="$TTY_BOLD${TTY_NA}new$TTY_OFF$TTY_NORM " w=$(( w - 4 )); fi
  _picker_cut "${R_DESC[i]}" "$w"; desc="$REPLY"
  printf -v REPLY ' %s%s%s%s %s%-*s%s%s %s%s%s%s' "$ptr" "$ind" "$c" "$box" "$b" \
    $(( P_NAME_W - ${#ind} )) "$name" "$TTY_NORM" "$TTY_OFF" "$tag" "$dc" "$desc" "$TTY_OFF"
}

# One whole frame, printed in one go. Every line is cut to the width, and
# auto-wrap is off as well, so no line can take two rows.
_picker_draw() {
  local out="$TTY_HOME" n list panel_h i row top_pad
  local nl="$TTY_EL"$'\n'
  row="${P_VIS[P_CUR]}"
  if [[ "$P_MODE" == add ]]; then _picker_panel_form; else _picker_panel "$row"; fi
  # 6 rows are the title, the two "more" lines, and the keys with a gap above.
  # The panel takes 7 when the list fits beside that. On a smaller screen it takes
  # what this row needs, so the list is not scrolled for the sake of blank lines.
  panel_h=$(( P_ROWS - 6 - ${#P_VIS[@]} ))
  (( panel_h > ${#P_PANEL[@]} )) || panel_h=$(( ${#P_PANEL[@]} + 1 ))
  (( panel_h >= 4 )) || panel_h=4
  (( panel_h <= 7 )) || panel_h=7
  (( P_ROWS - panel_h >= 10 )) || panel_h=$(( P_ROWS - 10 ))
  (( panel_h >= 0 )) || panel_h=0
  [[ "$P_MODE" != add ]] || (( panel_h >= 4 )) || panel_h=4
  list=$(( P_ROWS - panel_h - 6 ))
  (( list >= 1 )) || list=1
  (( list <= ${#P_VIS[@]} )) || list=${#P_VIS[@]}

  # Keep the cursor on show, with the heading above the first row of a group.
  top_pad=$(( P_CUR > 0 ? P_CUR - 1 : 0 ))
  (( P_TOP <= top_pad )) || P_TOP=$top_pad
  (( P_CUR < P_TOP + list )) || P_TOP=$(( P_CUR - list + 1 ))
  (( P_TOP <= ${#P_VIS[@]} - list )) || P_TOP=$(( ${#P_VIS[@]} - list ))

  _picker_cut "$P_TITLE" $(( P_COLS - 2 ))
  out+=" $TTY_BOLD$TTY_ACCENT$REPLY$TTY_OFF$TTY_NORM$nl"
  if (( P_TOP > 0 )); then out+="   $TTY_GRAY$P_UP $P_TOP more$TTY_OFF"; fi
  out+="$nl"
  for (( n = P_TOP; n < P_TOP + list; n++ )); do
    _picker_line "${P_VIS[n]}" $(( n == P_CUR && ${#P_MODE} == 0 ))
    out+="$REPLY$nl"
  done
  i=$(( ${#P_VIS[@]} - P_TOP - list ))
  if (( i > 0 )); then out+="   $TTY_GRAY$P_DOWN $i more$TTY_OFF"; fi
  out+="$nl"
  if (( panel_h > 0 )); then
    if [[ "$P_MODE" == add ]]; then _picker_rule "add a plugin"
    elif [[ "${R_KIND[row]}" == add ]]; then _picker_rule "plugins"
    else _picker_rule "${R_NAME[row]}"; fi
    out+="$REPLY$nl"
    for (( i = 0; i < panel_h - 1; i++ )); do out+="${P_PANEL[i]:-}$nl"; done
  fi
  _picker_keys "${R_KIND[row]}"
  printf '%s%s%s%s%s' "$TTY_NOWRAP" "$out$TTY_EL"$'\n' "$REPLY$TTY_EL" "$TTY_ED" "$TTY_WRAP"
}

_picker_keys() { # kind -> REPLY
  local k pair sep="   " enter="$P_VERB" short="${P_VERB##* }" space="on/off" move="$P_UP$P_DOWN"
  local -a pairs
  if [[ "$P_MODE" == add ]]; then
    pairs=("enter:next" "esc:back to the list")
  else
    if [[ "$1" == add ]]; then space="type one in"; fi
    if (( P_LEFT > 0 )); then enter="next new ($P_LEFT left)" short="next new"; fi
    pairs=("$move:move" "space:$space" "enter:$enter" "esc:stop, nothing changed")
    (( P_COLS >= 78 )) || pairs=("$move:move" "space:$space" "enter:$short" "esc:stop") sep="  "
    (( P_COLS >= 52 )) || pairs=("${pairs[@]:1}")
  fi
  k=" "
  for pair in "${pairs[@]}"; do
    k+="$TTY_BOLD${pair%%:*}$TTY_NORM $TTY_GRAY${pair#*:}$TTY_OFF$sep"
  done
  REPLY="${k%"$sep"}"
}

# ─── Keys ────────────────────────────────────────────────────────────────────

# Sets P_KEY to a key's name, or to the character typed. `tick` is half a second
# with no key, when the window may have been resized.
#
# An arrow arrives as Esc and then more, so a lone Esc is one that nothing
# follows. 0.2s, because over ssh the rest can arrive late, and an arrow must
# never be taken for the key that stops the install.
_picker_key() {
  local k rest="" rc=0
  IFS= read -rsN1 -t 0.5 k || rc=$?
  if (( rc > 128 )); then P_KEY=tick; return; fi
  if (( rc )); then P_KEY=eof; return; fi
  case "$k" in
    $'\n' | $'\r') P_KEY=enter; return ;;
    ' ') P_KEY=space; return ;;
    $'\x7f' | $'\b') P_KEY=backspace; return ;;
    $'\t') P_KEY=down; return ;;
    $'\x03') P_KEY=ctrl-c; return ;;
    $'\e') ;;
    *) P_KEY="$k"; return ;;
  esac
  IFS= read -rsN1 -t 0.2 k || { P_KEY=esc; return; }
  P_KEY=other
  [[ "$k" == '[' || "$k" == O ]] || return 0
  while IFS= read -rsN1 -t 0.2 k; do
    rest+="$k"
    [[ "$k" != [A-Za-z~] ]] || break
  done
  case "$rest" in
    A) P_KEY=up ;; B) P_KEY=down ;; H | 1~) P_KEY=home ;; F | 4~) P_KEY=end ;;
    5~) P_KEY=pgup ;; 6~) P_KEY=pgdn ;;
  esac
}

# Move the cursor by $1 rows, past headings and gaps, staying put at the ends.
_picker_move() {
  local step=$(( $1 < 0 ? -1 : 1 )) left=$(( $1 < 0 ? -$1 : $1 )) at="$P_CUR"
  while (( left > 0 )); do
    at=$(( at + step ))
    (( at >= 0 && at < ${#P_VIS[@]} )) || break
    case "${R_KIND[P_VIS[at]]}" in head | gap) continue ;; esac
    P_CUR="$at" left=$(( left - 1 ))
  done
}

# ─── Adding a plugin ─────────────────────────────────────────────────────────
#
# Three fields, and the url fills in the other two.

_picker_panel_form() {
  local n label value mark
  P_PANEL=()
  for n in 0 1 2; do
    label="${P_LABELS[n]}" value="${P_FIELDS[n]}" mark=""
    # The end of a long value, where the typing happens.
    (( ${#value} <= P_COLS - 21 )) || value="${value: -$(( P_COLS - 21 ))}"
    [[ "$n" != "$P_FIELD" ]] || mark="$TTY_BOLD${TTY_ACCENT}_$TTY_OFF$TTY_NORM"
    printf -v value '  %s%-15s%s %s%s' "$TTY_GRAY" "$label" "$TTY_OFF" "$value" "$mark"
    P_PANEL+=("$value")
  done
  _picker_cut "$P_NOTE" $(( P_COLS - 3 ))
  [[ -z "$P_NOTE" ]] || P_PANEL+=("  $TTY_NA$REPLY$TTY_OFF")
}

_picker_has_plugin() {
  local i
  for (( i = 0; i < ${#R_KIND[@]}; i++ )); do
    [[ "${R_KIND[i]}" == plugin && "${R_NAME[i]}" == "$1" ]] && return 0
  done
  return 1
}

_picker_add() {
  local P_MODE=add P_FIELD=0 P_NOTE="" value
  local -a P_LABELS=("git url" "name" "clone to") P_FIELDS=("" "" "")
  while :; do
    _picker_draw
    _picker_key
    case "$P_KEY" in
      tick) _picker_size ;;
      eof | ctrl-c) return 1 ;;
      esc) return 0 ;;
      backspace) P_FIELDS[P_FIELD]="${P_FIELDS[P_FIELD]%?}" ;;
      enter)
        P_NOTE="" value="${P_FIELDS[P_FIELD]}"
        case "$P_FIELD" in
          0)
            plugins_is_url "$value" || { P_NOTE="That is not a git url. Like git@github.com:you/repo.git"; continue; }
            value="${value%/}" value="${value##*[/:]}" value="${value%.git}"
            P_FIELDS[1]="${value//[!A-Za-z0-9._-]/-}"
            ;;
          1)
            plugins_is_name "$value" || { P_NOTE="Letters, digits, ., - and _ only"; continue; }
            ! _picker_has_plugin "$value" || { P_NOTE="There is a plugin with that name already"; continue; }
            P_FIELDS[2]="${DOTFILES_PLUGIN_HOME/#$HOME/\~}/$value"
            ;;
          2)
            [[ "$value" =~ ^~?/. ]] || { P_NOTE="Give the whole path, starting with ~ or /"; continue; }
            _picker_added "${P_FIELDS[1]}" "${P_FIELDS[0]}" "$value"
            return 0
            ;;
        esac
        P_FIELD=$(( P_FIELD + 1 ))
        ;;
      # The file splits its lines on spaces and ends them at a #.
      space | '#') P_NOTE="No spaces or # here" ;;
      [[:print:]]) P_FIELDS[P_FIELD]+="$P_KEY" P_NOTE="" ;;
    esac
  done
}

# The new row goes above "+ add a plugin", which is always last. Its line is kept
# in P_ADDED until Enter. With a clone already there, its sections are asked about
# now: no clone is coming that would open the screen again.
_picker_added() {
  local last=$(( ${#R_KIND[@]} - 1 )) dir="${3/#\~/$HOME}" info add_info i
  add_info="${R_INFO[last]}"
  unset "R_KIND[last]" "R_SCOPE[last]" "R_NAME[last]" "R_DESC[last]" "R_ON[last]" "R_WAS[last]" "R_NEW[last]" "R_INFO[last]"
  info="clone"$'\t'"$3"$'\n'
  if [[ -f "$dir/deps.conf" ]]; then
    _picker_row plugin "$1" "$1" "$2" 1 1 "$info"
    _picker_sections "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$1" "$1"
  else
    info+="sections"$'\t'"asked about once \`make install\` has cloned it"$'\n'
    _picker_row plugin "$1" "$1" "$2" 1 1 "$info"
  fi
  _picker_row add "" "+ add a plugin" "" 0 0 "$add_info"
  if [[ "$3" == "${DOTFILES_PLUGIN_HOME/#$HOME/\~}/$1" ]]; then P_ADDED+=("$1  $2"); else P_ADDED+=("$1  $2  $3"); fi
  _picker_visible
  for (( i = 0; i < ${#P_VIS[@]}; i++ )); do
    [[ "${P_VIS[i]}" != "$last" ]] || P_CUR=$i
  done
}

# ─── The screen ──────────────────────────────────────────────────────────────

_picker_open() {
  P_STTY="$(stty -g)" || return 1
  # Only `exit` in these, and the cleaning up on EXIT: `read` puts back the
  # terminal modes it found when it is broken off, after the trap has run.
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  trap '_picker_close' EXIT
  # No signal keys, so Ctrl-C is a key like Esc and stops things the same way. As
  # a signal it would reach make and bootstrap.sh at the same moment, and in a
  # test that left the terminal with no echo. Not -isig: bash's `read` turns isig
  # back on. It also means no Ctrl-Z, which would drop to a shell on this screen.
  stty -echo -icanon intr undef quit undef susp undef
  printf '%s%s' "$TTY_ENTER_APP" "$TTY_HIDE"
}

_picker_close() {
  [[ -n "$P_STTY" ]] || return 0
  printf '%s%s' "$TTY_WRAP" "$TTY_LEAVE_APP"
  stty "$P_STTY" 2>/dev/null
  P_STTY=""
  trap - INT TERM HUP EXIT
}

_picker_stopped() { echo "  Stopped. Nothing was changed${P_AFTER:+, and nothing was $P_AFTER}."; }

# _picker_ask <enter's label> <what did not happen, if stopped>
#
# Fails with 1 on Esc, Ctrl-C, and a terminal that went away, and with 2 when the
# choices could not be saved.
_picker_ask() {
  local P_VERB="$1" P_AFTER="$2"
  local P_STTY="" P_KEY="" P_MODE="" P_TITLE="" P_TOP=0 P_CUR=0 P_ROWS P_COLS P_NAME_W=16 P_DESC_W P_FIRST=0 P_LEFT=0 P_NEXT=-1
  local P_DOTS=… P_DASH=─ P_PTR=❯ P_UP=↑ P_DOWN=↓
  local -a P_VIS=() P_PANEL=() P_ADDED=() P_SEEN=()
  local -a R_KIND R_SCOPE R_NAME R_DESC R_ON R_WAS R_NEW R_INFO
  local i new=0 at=-1 answer=1

  # ${#x} counts characters only in a UTF-8 locale, so anywhere else the screen
  # is ASCII, and its widths are right.
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *UTF-8* | *utf-8* | *UTF8* | *utf8*) ;;
    *) P_DOTS=... P_DASH=- P_PTR='>' P_UP=up P_DOWN=down ;;
  esac
  [[ "$P_UP" != up ]] || P_UP="up " P_DOWN=down

  [[ -z "$DOTFILES_SECTIONS_FILE" || -f "$DOTFILES_SECTIONS_FILE" ]] || P_FIRST=1
  _picker_load
  _picker_visible
  for (( i = 0; i < ${#P_VIS[@]}; i++ )); do
    if [[ "${R_NEW[P_VIS[i]]}" == 1 ]]; then new=$(( new + 1 )); (( at >= 0 )) || at=$i; fi
    (( ${#R_NAME[P_VIS[i]]} < P_NAME_W )) || P_NAME_W=$(( ${#R_NAME[P_VIS[i]]} + 1 ))
  done
  (( P_NAME_W <= 24 )) || P_NAME_W=24
  if (( at >= 0 )); then P_CUR=$at; else P_CUR=0; _picker_move 1; fi
  case "$P_FIRST$new" in
    1*) P_TITLE="dotfiles — what should this machine get?" ;;
    00) P_TITLE="dotfiles — what this machine gets" ;;
    01) P_TITLE="dotfiles — 1 new section" ;;
    *) P_TITLE="dotfiles — $new new sections" ;;
  esac

  _picker_open || return 1
  _picker_size
  while :; do
    P_DESC_W=$(( P_COLS - P_NAME_W - 11 ))
    (( P_DESC_W >= 0 )) || P_DESC_W=0
    P_SEEN[P_VIS[P_CUR]]=1
    _picker_unseen
    _picker_draw
    _picker_key
    case "$P_KEY" in
      tick) _picker_size ;;
      up | k) _picker_move -1 ;;
      down | j) _picker_move 1 ;;
      pgup) _picker_move -10 ;;
      pgdn) _picker_move 10 ;;
      home) _picker_move -999 ;;
      end) _picker_move 999 ;;
      space)
        i="${P_VIS[P_CUR]}"
        if [[ "${R_KIND[i]}" == add ]]; then
          _picker_add || break
        else
          R_ON[i]=$(( ! R_ON[i] ))
          _picker_visible
        fi
        ;;
      enter)
        if (( P_LEFT > 0 )); then P_CUR=$P_NEXT; else answer=0; break; fi
        ;;
      esc | ctrl-c | eof) break ;;
    esac
  done
  _picker_close
  if (( answer )); then _picker_stopped; return 1; fi
  _picker_save
}

# ─── Saving ──────────────────────────────────────────────────────────────────

# The scope's answers, as the space-padded lists lib/machine.sh takes.
_picker_answers() { # scope -> P_YES P_NO
  local i
  P_YES=" " P_NO=" "
  for (( i = 0; i < ${#R_KIND[@]}; i++ )); do
    [[ "${R_KIND[i]}" == section || "${R_KIND[i]}" == star ]] || continue
    [[ "${R_SCOPE[i]}" == "$1" ]] || continue
    if [[ "${R_ON[i]}" == 1 ]]; then P_YES+="${R_NAME[i]} "; else P_NO+="${R_NAME[i]} "; fi
  done
}

# _picker_check <deps.conf> <sections file>: does the file say what was chosen?
_picker_check() {
  # shellcheck disable=SC2034  # read by manifest_enabled
  local MANIFEST_FILE="$1" DOTFILES_SECTIONS_FILE="$2" s
  [[ -f "$2" ]] || return 1
  sections_read
  while IFS= read -r s; do
    if [[ "$SECTIONS_ON" == *" $s "* ]]; then [[ "$P_YES" == *" $s "* ]] || return 1
    else [[ "$P_NO" == *" $s "* ]] || return 1; fi
  done < <(manifest_sections)
}

# Each file is read back, because going on to install something else than what
# was just chosen is worse than stopping.
_picker_save() {
  local P_YES P_NO i on=" " off=" " add="" line name dir bad="" got=""
  local -a names
  for (( i = 0; i < ${#R_KIND[@]}; i++ )); do
    [[ "${R_KIND[i]}" == plugin ]] || continue
    if [[ "${R_ON[i]}" == 1 ]]; then on+="${R_NAME[i]} "; else off+="${R_NAME[i]} "; fi
  done
  for line in ${P_ADDED[@]+"${P_ADDED[@]}"}; do
    [[ "$off" != *" ${line%% *} "* ]] || line="# $line"
    add+="${add:+$'\n'}$line"
  done

  if [[ -n "$DOTFILES_SECTIONS_FILE" ]]; then
    _picker_answers ""
    # Not `for name in $P_YES`: the * in it would become the files in this folder.
    read -ra names <<<"$P_YES"
    for name in ${names[@]+"${names[@]}"}; do [[ "$name" == '*' ]] || got+="${got:+, }$name"; done
    machine_sync_sections "$PICKER_CORE_CONF" "$DOTFILES_SECTIONS_FILE" "" "$P_YES" "$P_NO"
    _picker_check "$PICKER_CORE_CONF" "$DOTFILES_SECTIONS_FILE" || bad="$DOTFILES_SECTIONS_FILE"
  else
    got="every section of dotfiles"
  fi

  machine_sync_plugins "$DOTFILES_PLUGINS_FILE" "$on" "$off" "$add"
  line=" "
  while IFS=$'\t' read -r name _ dir; do
    line+="$name "
    [[ -f "$dir/deps.conf" ]] || continue
    _picker_answers "$name"
    machine_sync_sections "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$name" "$name" "$P_YES" "$P_NO"
    _picker_check "$dir/deps.conf" "$DOTFILES_PLUGIN_SECTIONS.$name" || bad="$DOTFILES_PLUGIN_SECTIONS.$name"
  done < <(plugins_list)
  for name in $on; do [[ "$line" == *" $name "* ]] || bad="$DOTFILES_PLUGINS_FILE"; done
  for name in $off; do [[ "$line" != *" $name "* ]] || bad="$DOTFILES_PLUGINS_FILE"; done
  machine_sync_theme "$DOTFILES_MACHINE_DIR/theme.conf"

  if [[ -n "$bad" ]]; then
    echo "  ❌ your choices could not be saved in ${bad/#$HOME/\~}${P_AFTER:+, so nothing was $P_AFTER}" >&2
    return 2
  fi
  for name in $on; do got+="${got:+, }plugin $name"; done
  echo "  ➡️  saved. This machine gets ${got:-nothing}. Change it with: make config"
}

# ─── Entry points ────────────────────────────────────────────────────────────
#
# 130 when stopped, the status of a command ended by Ctrl-C.

picker_ask_if_needed() { # [enter's label] [what did not happen]
  if picker_terminal && picker_needed; then
    _picker_ask "${1:-save and install}" "${2:-installed}" || return 130
  fi
}

# A plugin's sections can be read only once it is cloned. So the clone comes
# first, then that question, and only then the install, which can then be left
# alone.
picker_install() {
  picker_ask_if_needed "save and install" installed || return
  if picker_terminal && _picker_uncloned; then
    plugins_fetch early
    picker_ask_if_needed "save and install" installed || return
  fi
  machine_sync
}

_picker_uncloned() {
  local dir
  while IFS=$'\t' read -r _ _ dir; do
    [[ -d "$dir/.git" ]] || return 0
  done < <(plugins_list 2>/dev/null)
  return 1
}

picker_link() {
  picker_ask_if_needed "save and link" linked || return
  machine_sync
}

# Stopping is a fine way to leave this one, so it is not a failure. Not saving is.
picker_config() {
  if picker_terminal && [[ -n "$DOTFILES_SECTIONS_FILE" ]]; then
    _picker_ask "save" "" || [[ $? == 1 ]]
  else
    machine_sync
  fi
}

# `theme` is built by [theme], so it can be offered only after the install.
picker_offer_theme() {
  local answer
  picker_terminal && command -v theme >/dev/null 2>&1 || return 0
  [[ " $(manifest_enabled 2>/dev/null | tr '\n' ' ') " == *" theme "* ]] || return 0
  printf '\n  Pick fonts and colors now? This opens theme, which you can run any time. [Y/n] '
  IFS= read -r answer || { echo ""; return 0; }
  [[ "$answer" =~ ^[[:space:]]*([Yy]([Ee][Ss])?)?[[:space:]]*$ ]] || return 0
  theme || true
}
