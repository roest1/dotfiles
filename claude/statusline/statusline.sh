#!/usr/bin/env bash
# shellcheck disable=SC2154  # model, effort, used, ... are set by the jq eval
# Claude Code status line (claude/settings.json, `statusLine`; to install it on its own,
# README.md beside this file):
#
#   Opus 5.5 high · dotfiles main · ▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉│▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉ 177k/400k/1M · weekly (42% all, 18% fable) · resets 2d 15h
#
# The bar is elastic: it takes whatever the line has left once the other segments and their
# " · " separators are placed, so the limits end flush right and the spacing stays even.
# When the line is too narrow, pieces go in this order (the prompt's fitting pass, roest1/PS1,
# does the same): the Fable figure, then the bar moves to a line of its own, then the limits.
# The width is $COLUMNS, which Claude Code sets on every run from the pty, so WezTerm's
# reader-mode gutters (wezterm.lua, window_padding) already narrow it.
#
# The bar is the whole context window (1M on Fable, Opus 5.5, Sonnet 5+). The │ is the
# auto-compact mark: CLAUDE_CODE_AUTO_COMPACT_WINDOW when set (the variable Claude Code itself
# reads, and this script inherits its environment), else 400k on a 1M window, else the window
# itself. Its cells are ▉, a full-height block WezTerm draws itself, so they are the same in
# every font; the eighth it leaves empty is the gap between segments. Lit cells are coloured by
# where they sit, cool to hot toward the mark. Cells past the mark are darker: auto mode never
# gets there.
#
# Animation, at statusLine.refreshInterval (1s): when the fill changes it eases to the new
# value over a few ticks instead of jumping, and while the transcript is being written (a
# turn is running) a sheen walks along the lit cells. The fill is kept in thousandths of the
# window, not cells, so the bar changing length does not restart it. Per-session state lives
# in $XDG_RUNTIME_DIR (tmpfs), so ticking writes nothing to disk.
#
# Claude Code does not send the status line the permission mode or any per-model weekly
# limit (checked against 2.1.340's input). The weekly figures come from statusline-usage.sh
# instead, which asks the endpoint /usage reads; see that file for what it costs and risks.
#
# Taps: when Claude Code's `rate_limits` CHANGE (not every tick), each executable in
# ~/.config/dotfiles/statusline.d/ is started in the background with this run's input JSON
# on stdin, its output discarded. That is how a plugin takes the plan's usage elsewhere
# without a second status line; with none installed it costs nothing. Same footing as
# ~/.config/dotfiles/bashrc.d/.
#
# Cost per run: one jq, no git (HEAD is read from the file), no other forks, plus a detached
# usage fetch at most every 5 minutes. Never fails. Needs jq.
# The width Claude Code passed, taken before anything else runs: bash 5 re-reads the window
# size after every external command (checkwinsize) whenever it has a terminal, and would
# overwrite COLUMNS with the terminal's own width.
cols=${COLUMNS:-120}
shopt -u checkwinsize
command -v jq >/dev/null 2>&1 || { printf 'status line: needs jq\n'; exit 0; }
in=$(cat)
here="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
rt="${XDG_RUNTIME_DIR:-/tmp}/claude-statusline"
taps="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/statusline.d"

vars=$(jq -r '
  def n: if type == "number" then floor else 0 end;
  def win: if . == null then "" else "\(.used_percentage | n) \(.resets_at | n)" end;
  "model=\(.model.display_name // "" | @sh)",
  "effort=\(.effort.level // "" | @sh)",
  "thinking=\(.thinking.enabled // true)",
  "fast=\(.fast_mode // false)",
  "dir=\(.workspace.current_dir // .cwd // "" | @sh)",
  "sid=\(.session_id // "none" | gsub("[^A-Za-z0-9-]"; "") | @sh)",
  "transcript=\(.transcript_path // "" | @sh)",
  "used=\(.context_window.total_input_tokens | n)",
  "size=\(.context_window.context_window_size | n)",
  "rl=\(.rate_limits // {} | tojson | @sh)",
  "five=\(.rate_limits.five_hour | win | @sh)",
  "week=\(.rate_limits.seven_day | win | @sh)"
' <<<"$in" 2>/dev/null) || { printf 'status line: bad input\n'; exit 0; }
eval "$vars"; sid=${sid:-none}
mkdir -p "$rt" 2>/dev/null

# ─── taps, only when the plan's numbers change ──────────────────────────────────────────
if [[ "$rl" != "{}" && -d "$taps" ]]; then
  last=; [[ -f "$rt/rate-limits" ]] && read -r -d '' last <"$rt/rate-limits"
  if [[ "$rl" != "${last%$'\n'}" ]]; then
    printf '%s\n' "$rl" 2>/dev/null >"$rt/rate-limits"
    for t in "$taps"/*; do
      [[ -f "$t" && -x "$t" ]] && (printf '%s' "$in" | "$t" >/dev/null 2>&1 &)
    done
  fi
fi

# ─── colour ─────────────────────────────────────────────────────────────────────────────
# The prompt's palette (roest1/PS1): path 110, branch 215; dim greys for chrome.
E=$'\e'; OFF="${E}[0m"
fg() { printf -v "$1" '%s[38;2;%d;%d;%dm' "$E" "$2" "$3" "$4"; }
C_PATH="${E}[38;5;110m"; C_BRANCH="${E}[38;5;215m"; C_DIM="${E}[38;5;242m"; C_SEP="${E}[38;5;238m"
C_UNLIT="${E}[38;5;237m"; C_PAST="${E}[38;5;235m"; C_WARN="${E}[38;5;214m"; C_HOT="${E}[1;38;5;203m"
C_FAINT="${E}[38;5;239m"; C_MARK="${E}[38;5;248m"; SEP=" $C_SEP·$OFF "
# Every glyph here is one WezTerm draws itself (▉ and │, block and box drawing) or that
# every font the claude lane can pick carries (·). Arrows like ↻ are in 4 of 23 installed
# monospace fonts; a fallback one overlaps the next cell, so the reset time is in words.
CELL=▉

# The heat ramp, permille 0..1000: blue 110, purple 141, orange 215, red 203.
STOPS=(0 135 175 215  333 175 135 255  666 255 175 95  1000 255 95 95)
# heat <out var> <permille> [sheen]: the ramp's colour there, lifted toward white for the sheen.
heat() {
  local p=$2 i r g b
  (( p < 0 )) && p=0; (( p > 1000 )) && p=1000
  for (( i = 4; i < ${#STOPS[@]}; i += 4 )); do
    (( p <= STOPS[i] )) || continue
    local p0=${STOPS[i-4]} span=$(( STOPS[i] - STOPS[i-4] )) t
    t=$(( (p - p0) * 1000 / span ))
    r=$(( STOPS[i-3] + (STOPS[i+1] - STOPS[i-3]) * t / 1000 ))
    g=$(( STOPS[i-2] + (STOPS[i+2] - STOPS[i-2]) * t / 1000 ))
    b=$(( STOPS[i-1] + (STOPS[i+3] - STOPS[i-1]) * t / 1000 ))
    break
  done
  if [[ -n ${3-} ]]; then r=$(( r + (255 - r) * 6 / 10 )); g=$(( g + (255 - g) * 6 / 10 )); b=$(( b + (255 - b) * 6 / 10 )); fi
  fg "$1" "$r" "$g" "$b"
}

# 75112 -> 75k, 1000000 -> 1M
tok() {
  local v=$2
  if (( v >= 1000000 )); then
    (( v % 1000000 )) && printf -v "$1" '%d.%dM' $(( v / 1000000 )) $(( v % 1000000 / 100000 )) || printf -v "$1" '%dM' $(( v / 1000000 ))
  elif (( v >= 1000 )); then printf -v "$1" '%dk' $(( (v + 500) / 1000 ))
  else printf -v "$1" '%d' "$v"; fi
}

# ─── where: the repo holding the cwd and its branch, from .git without forking git ─────
where=; where_w=0
if [[ -n "$dir" ]]; then
  d=$dir top='' gd=''
  while [[ -n "$d" ]]; do
    if [[ -d "$d/.git" ]]; then top=$d gd=$d/.git; break
    elif [[ -f "$d/.git" ]]; then
      read -r _ gd <"$d/.git"; [[ "$gd" == /* ]] || gd=$d/$gd; top=$d; break
    fi
    d=${d%/*}
  done
  name=${top:-$dir}; name=${name##*/}; [[ -z "$name" ]] && name=/
  where="$C_PATH$name$OFF"; where_w=${#name}
  if [[ -n "$gd" ]] && read -r head <"$gd/HEAD" 2>/dev/null; then
    if [[ "$head" == "ref: refs/heads/"* ]]; then br=${head#ref: refs/heads/}; else br="@${head:0:7}"; fi
    # Mid-operation, git's own word for it, as the prompt spells it.
    op=
    if [[ -d "$gd/rebase-merge" || -d "$gd/rebase-apply" ]]; then op="|REBASE"
    elif [[ -f "$gd/MERGE_HEAD" ]]; then op="|MERGING"
    elif [[ -f "$gd/CHERRY_PICK_HEAD" ]]; then op="|CHERRY-PICKING"; fi
    where+=" $C_BRANCH$br$OFF${op:+$C_HOT$op$OFF}"; where_w=$(( where_w + 1 + ${#br} + ${#op} ))
  fi
fi

# ─── who: model and thinking effort ─────────────────────────────────────────────────────
who=$model; who_w=${#model}
note=$effort
[[ "$thinking" == false ]] && note+="${note:+ }no-think"
[[ "$fast" == true ]] && note+="${note:+ }fast"
[[ -n "$note" ]] && { who+=" $C_DIM$note$OFF"; who_w=$(( who_w + 1 + ${#note} )); }

# ─── plan limits ────────────────────────────────────────────────────────────────────────
# "weekly (42% all, 18% fable) · resets 2d 15h", and without Fable "weekly 42% · resets
# 2d 15h". Percents are coloured on the same heat ramp as the bar.
pct() { local c; heat c $(( $2 * 10 )); printf -v "$1" '%s%d%%%s' "$c" "$2" "$OFF"; }
until_() {  # <out var> <resets_at>: "2d 15h", "4h 5m", "34m", or nothing
  local secs=$(( $2 - EPOCHSECONDS )) v=''
  if (( $2 > 0 && secs > 0 )); then
    if (( secs >= 86400 )); then v="$(( secs / 86400 ))d $(( secs % 86400 / 3600 ))h"
    elif (( secs >= 3600 )); then v="$(( secs / 3600 ))h $(( secs % 3600 / 60 ))m"
    else v="$(( (secs + 59) / 60 ))m"; fi
  fi
  printf -v "$1" '%s' "$v"
}
# seg <out var> <out width var> <label> <pct> <resets_at> [fable pct]
seg() {
  local p f left s plain
  pct p "$4"; until_ left "$5"
  if [[ -n ${6-} ]]; then
    pct f "$6"
    s="$C_DIM$3 ($OFF$p$C_DIM all, $OFF$f$C_DIM fable)$OFF"; plain="$3 ($4% all, $6% fable)"
  else
    s="$C_DIM$3$OFF $p"; plain="$3 $4%"
  fi
  [[ -n "$left" ]] && { s+="$SEP${C_DIM}resets $left$OFF"; plain+=" · resets $left"; }
  printf -v "$1" '%s' "$s"; printf -v "$2" '%d' "${#plain}"
}
# The weekly limits from the usage endpoint (statusline-usage.sh), asked at most every 5
# minutes in the background, and used while under 15 minutes old: then both percents come
# from that one answer, so they agree. Claude Code's own `seven_day` is the fallback. Both
# limits reset together today (checked 2026-12-09), so one "resets" covers both.
fable=
try=0; [[ -f "$rt/usage.try" ]] && read -r try <"$rt/usage.try"
[[ "$try" =~ ^[0-9]+$ ]] || try=0
if (( EPOCHSECONDS - try >= 300 )) && [[ -f "$here/statusline-usage.sh" ]]; then
  printf '%d\n' "$EPOCHSECONDS" 2>/dev/null >"$rt/usage.try"
  setsid -f bash "$here/statusline-usage.sh" "$rt" </dev/null >/dev/null 2>&1
fi
if [[ -f "$rt/usage" ]] && read -r ua uat uf _ useen <"$rt/usage" \
   && [[ "$ua" =~ ^[0-9]+$ && "$useen" =~ ^[0-9]+$ ]] && (( EPOCHSECONDS - useen < 900 )); then
  [[ "$uat" =~ ^[0-9]+$ ]] || uat=${week#* }
  week="$ua ${uat:-0}"
  [[ "$uf" =~ ^[0-9]+$ ]] && fable=$uf
fi
# R_FULL with Fable, R_SHORT without; the same when there is no Fable figure.
R_FULL='' RF_W=0 R_SHORT='' RS_W=0
if [[ -n "$five" ]]; then
  seg s5 w5 5-hour "${five% *}" "${five#* }"
  R_FULL=$s5 RF_W=$w5 R_SHORT=$s5 RS_W=$w5
fi
if [[ -n "$week" ]]; then
  seg sw ww weekly "${week% *}" "${week#* }"
  sf=$sw wf=$ww
  [[ -n "$fable" ]] && seg sf wf weekly "${week% *}" "${week#* }" "$fable"
  if [[ -n "$R_FULL" ]]; then
    R_FULL+="$SEP$sf" RF_W=$(( RF_W + 3 + wf )) R_SHORT+="$SEP$sw" RS_W=$(( RS_W + 3 + ww ))
  else
    R_FULL=$sf RF_W=$wf R_SHORT=$sw RS_W=$ww
  fi
fi

# ─── the context bar ────────────────────────────────────────────────────────────────────
(( size > 0 )) || size=200000
compact=
if [[ -n "${CLAUDE_CODE_AUTO_COMPACT_WINDOW-}" ]]; then
  v=${CLAUDE_CODE_AUTO_COMPACT_WINDOW,,}
  if [[ "$v" =~ ^([0-9]+)k$ ]]; then compact=$(( BASH_REMATCH[1] * 1000 ))
  elif [[ "$v" =~ ^([0-9]+)m$ ]]; then compact=$(( BASH_REMATCH[1] * 1000000 ))
  elif [[ "$v" =~ ^[0-9]+$ ]]; then (( v <= 1000 )) && compact=$(( v * 1000 )) || compact=$v; fi
fi
[[ -n "$compact" ]] || { (( size >= 1000000 )) && compact=400000 || compact=$size; }
(( compact > size )) && compact=$size

# Its label, "177k/400k/1M": used, the mark, the window. Used is padded to the mark's width
# so the label never changes length.
tok U "$used"; tok T "$compact"; tok M "$size"
(( ${#U} < ${#T} )) && printf -v U '%*s' ${#T} "$U"
LABEL_W=$(( 1 + ${#U} + 1 + ${#T} + 1 + ${#M} ))

# Animation state, eased once per run whatever the bar's length: the fill in thousandths of
# the window, the busy countdown, the sheen's step.
f="$rt/$sid" shown=0 busy=0 sw=-1 was=''
[[ -f "$f" ]] && read -r shown busy sw was <"$f"
[[ "$was" == pm && "$shown" =~ ^[0-9]+$ && "$busy" =~ ^[0-9]+$ && "$sw" =~ ^-?[0-9]+$ ]] || { shown=0 busy=0 sw=-1; }
target=$(( used * 1000 / size ))
if (( shown < target )); then shown=$(( shown + (target - shown + 2) / 3 ))
elif (( shown > target )); then shown=$(( shown - (shown - target + 2) / 3 )); fi
# A turn is running while the transcript keeps changing; hold "busy" for 4 ticks.
if [[ -n "$transcript" && "$transcript" -nt "$f" ]]; then busy=4; elif (( busy > 0 )); then busy=$(( busy - 1 )); fi
if (( busy > 0 )); then sw=$(( sw + 1 )); else sw=-1; fi

# bar <cells>: sets BAR, cells + 1 (the mark) + LABEL_W columns wide.
bar() {
  local w=$1 lit mark i c sh s='' at=-1
  lit=$(( (shown * w + 500) / 1000 )); (( used > 0 && lit == 0 )) && lit=1
  (( target >= 999 )) && lit=$w
  mark=$(( (compact * w + size / 2) / size ))
  # The sheen: one cell lifted toward white, a step a tick along the lit cells, then a rest.
  (( sw >= 0 && lit >= 2 )) && at=$(( sw % (lit + 4) ))
  local m1=$(( mark > 1 ? mark - 1 : 1 ))
  for (( i = 0; i < w; i++ )); do
    if (( i == mark )); then
      if (( used * 10 >= compact * 9 )); then s+="$C_HOT│"
      elif (( used * 4 >= compact * 3 )); then s+="$C_WARN│"
      else s+="$C_MARK│"; fi
    fi
    if (( i < lit )); then
      sh=; (( i == at )) && sh=s
      heat c $(( i < mark ? i * 1000 / m1 : 1000 )) $sh
      s+="$c$CELL"
    elif (( i < mark )); then s+="$C_UNLIT$CELL"
    else s+="$C_PAST$CELL"; fi
  done
  (( mark >= w )) && s+="$C_MARK│"
  heat c $(( used * 1000 / compact ))
  BAR="$s$OFF $c$U$C_DIM/$T$C_FAINT/$M$OFF"
}

# ─── layout ─────────────────────────────────────────────────────────────────────────────
# Claude Code's docs ask for lines at least 4 columns narrower than the terminal, and it
# indents the status line 2, so lines end 2 short of the edge: the same margin both sides.
# Plans are tried in order; the first whose bar gets MIN cells or more wins, and the bar
# then takes the whole of what its line has left. Right alignment, when the limits sit on a
# line of their own, is spaces: Claude Code draws the line itself, so the cursor jump the
# prompt's right side uses would not survive. Each line starts with an SGR reset, so one
# that begins with padding is not trimmed.
[[ "$cols" =~ ^[0-9]+$ ]] && (( cols > 0 )) || cols=120
avail=$(( cols - 4 ))
head='' head_w=0
for s in who where; do
  v=${!s}; vw="${s}_w"; [[ -n "$v" ]] || continue
  (( ${!vw} <= avail )) || continue
  [[ -n "$head" ]] && { head+=$SEP; head_w=$(( head_w + 3 )); }
  head+=$v; head_w=$(( head_w + ${!vw} ))
done
(( head_w > avail )) && head="$who" head_w=$who_w
room() {  # <left width> <right width>: sets n, the bar's cells on a line holding both
  n=$(( avail - 1 - LABEL_W ))
  (( $1 > 0 )) && n=$(( n - $1 - 3 ))
  (( $2 > 0 )) && n=$(( n - $2 - 3 ))
}
right_line() {  # <segment> <width>: the segment flush right on a line of its own
  local pad; printf -v pad '%*s' $(( avail - $2 )) ''; printf '%s%s%s\n' "$OFF" "$pad" "$1"
}
MIN=24
plan=0
for try in 1 2 3 4 5 6; do
  case $try in
    1) room "$head_w" "$RF_W" ;;
    2) room "$head_w" "$RS_W" ;;
    3) room 0 "$RF_W" ;;
    4) room 0 "$RS_W" ;;
    5) room 0 0 ;;
    6) room 0 0; MIN=10 ;;
  esac
  (( n >= MIN )) && { plan=$try; break; }
done
(( n > 400 )) && n=400
if (( plan == 0 )); then
  [[ -n "$head" ]] && printf '%s%s\n' "$OFF" "$head"
  exit 0
fi
bar "$n"
printf '%d %d %d pm\n' "$shown" "$busy" "$sw" 2>/dev/null >"$f"
R=$R_FULL
(( plan == 2 || plan == 4 )) && R=$R_SHORT
case $plan in
  1|2) printf '%s%s%s%s\n' "$OFF" "${head:+$head$SEP}" "$BAR" "${R:+$SEP$R}" ;;
  3|4) [[ -n "$head" ]] && printf '%s%s\n' "$OFF" "$head"
       printf '%s%s%s\n' "$OFF" "$BAR" "${R:+$SEP$R}" ;;
  *)   [[ -n "$head" ]] && printf '%s%s\n' "$OFF" "$head"
       printf '%s%s\n' "$OFF" "$BAR"
       if [[ -n "$R_FULL" ]] && (( RF_W <= avail )); then right_line "$R_FULL" "$RF_W"
       elif [[ -n "$R_SHORT" ]] && (( RS_W <= avail )); then right_line "$R_SHORT" "$RS_W"; fi ;;
esac
exit 0
