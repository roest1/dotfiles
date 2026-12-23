#!/usr/bin/env bash
# shellcheck disable=SC2154  # model, effort, used, ... are set by the jq eval
# shellcheck disable=SC2153  # IW_PUBLIC, ... are set by icon(), through printf -v
# Claude Code status line (claude/settings.json, `statusLine`; to install it on its own,
# README.md beside this file):
#
#   laptop · Opus 5.5 high · 🌎 dotfiles main 🛡️ #217 · ▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉│▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉▉ 177k/400k/1M · weekly (42% all, 18% fable) · resets 2d 15h
#
# The bar is elastic: it takes whatever the line has left once the other segments and their
# " · " separators are placed, so the limits end flush right and the spacing stays even.
# It is always one line: when it is too narrow, pieces go rather than wrap to a second, in
# this order: the Fable figure, the reset times, the bar's spare cells (24 down to 10), the
# limits, the host, the repo and branch, the bar. Nothing that has gone comes back at a
# narrower width.
# The status row under it is a line of its own and drops its own pieces.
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
# Antigravity CLI (agy) runs it too: its input is nearly Claude Code's, marked
# "product": "antigravity". There the limits are agy's own `quota` (Gemini's 5-hour and
# weekly buckets, or the third-party ones for a model that is not Gemini), never the Claude
# usage fetch and never the taps; the width is its `terminal_width`, since it sets no
# COLUMNS; "working" is its `agent_state`; and the bar has no auto-compact mark. agy runs
# the command on changes, not every second, so idle there means no animation. It sends no
# repo owner and name, so no GitHub markers either.
#
# Taps: when Claude Code's `rate_limits` CHANGE (not every tick), each executable in
# ~/.config/dotfiles/statusline.d/ is started in the background with this run's input JSON
# on stdin, its output discarded. That is how a plugin takes the plan's usage elsewhere
# without a second status line; with none installed it costs nothing. Same footing as
# ~/.config/dotfiles/bashrc.d/.
#
# Cost per run: one jq, no git (HEAD is read from the file), no other forks, plus a detached
# usage fetch at most every 5 minutes and a detached GitHub fetch (statusline-github.sh) at
# most once a minute per repo and branch, and for the status row a detached `git status`
# (`statusline.sh --git`) at most every 3 seconds. A host, folder or branch name that is not
# plain ASCII costs a `wc` each (width, below). Never fails. Needs jq.
# The width Claude Code passed, taken before anything else runs: bash 5 re-reads the window
# size after every external command (checkwinsize) whenever it has a terminal, and would
# overwrite COLUMNS with the terminal's own width.
cols=${COLUMNS:-120}
shopt -u checkwinsize

# `statusline.sh --git <worktree> <out file>`: the status row's working-tree counts, run
# detached by the line itself (below), never by Claude Code. One `git status`, as the
# prompt's, with --no-optional-locks so it never takes index.lock from under a commit
# Claude is making. Writes, atomically:
#   staged|unstaged|untracked|unmerged|ahead|behind|commit|written epoch
if [[ "${1-}" == --git ]]; then
  out=$(git -C "${2:?}" --no-optional-locks status --porcelain=v2 --branch 2>/dev/null) || exit 0
  s=0 u=0 n=0 m=0 a=0 b=0 oid=
  while IFS= read -r l; do
    case "$l" in
      '# branch.oid '*) oid=${l#'# branch.oid '} ;;
      '# branch.ab '*) a=${l#'# branch.ab +'}; a=${a%% *}; b=${l##* -} ;;
      '1 '* | '2 '*) [[ "${l:2:1}" == . ]] || (( ++s )); [[ "${l:3:1}" == . ]] || (( ++u )) ;;
      '? '*) (( ++n )) ;;
      'u '*) (( ++m )) ;;
    esac
  done <<<"$out"
  [[ "$oid" =~ ^[0-9a-f]{40}$ ]] || oid=
  printf '%d|%d|%d|%d|%d|%d|%s|%d\n' "$s" "$u" "$n" "$m" "$a" "$b" "$oid" "$EPOCHSECONDS" \
    >"${3:?}.$$" 2>/dev/null && mv -f "$3.$$" "$3"
  exit 0
fi

# `statusline.sh --df <out file>`: how full the filesystem under Claude Code's temp folder is,
# or /tmp's when that is fuller, since a sandboxed command can still be handed a $TMPDIR
# there. Run detached by the line itself (below), never by Claude Code. Writes, atomically:
#   percent|written epoch
if [[ "${1-}" == --df ]]; then
  p=0
  while read -r v; do v=${v//[!0-9]/}; [[ -n "$v" ]] && (( v > p )) && p=$v; done \
    < <(df --output=pcent "${CLAUDE_CODE_TMPDIR:-/tmp}" /tmp 2>/dev/null)
  printf '%d|%d\n' "$p" "$EPOCHSECONDS" >"${2:?}.$$" 2>/dev/null && mv -f "$2.$$" "$2"
  exit 0
fi

# `statusline.sh --setup`: what the line needs outside its own folder, run by whoever installs
# it (claude/deps.sh in roest1/dotfiles; the README beside this file), never by Claude Code.
# This line draws the branch's pull request, so Claude Code's own PR badge under it would
# show the same number twice: it turns that off. The switch is `prStatusFooterEnabled` in
# Claude Code's global config, ~/.claude.json ($CLAUDE_CONFIG_DIR/.claude.json when that is
# set), which is not a settings.json key and is ignored there.
#
# That file is Claude Code's own state and it rewrites it while it runs, so: nothing is
# written when the key is already false; only that key changes, jq keeping the rest as the
# same JSON (it may write a character the file had escaped, such as an em dash, as the
# character itself); the
# file is replaced in one rename, keeping its mode; and a file that is not a JSON object is
# left alone. A session saving from an older copy of the file can turn the badge back on,
# and running this again turns it off again. One line says what happened; exit 1 on failure.
if [[ "${1-}" == --setup ]]; then
  f="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
  say() { printf "status line: Claude Code's PR badge %s\n" "$1"; }
  command -v jq >/dev/null 2>&1 || { say "is still on: turning it off needs jq"; exit 1; }
  [[ -L "$f" ]] && f=$(readlink -f "$f")
  if [[ -s "$f" ]]; then
    jq -e '.prStatusFooterEnabled == false' "$f" >/dev/null 2>&1 && { say "was already off"; exit 0; }
    jq -e 'type == "object"' "$f" >/dev/null 2>&1 || { say "is still on: $f is not a JSON object"; exit 1; }
  fi
  tmp=$(mktemp "$f.XXXXXX" 2>/dev/null) || { say "is still on: cannot write beside $f"; exit 1; }
  if [[ -s "$f" ]]; then
    jq '.prStatusFooterEnabled = false' "$f" >"$tmp" 2>/dev/null && chmod --reference="$f" "$tmp"
  else
    printf '{\n  "prStatusFooterEnabled": false\n}\n' >"$tmp"  # mktemp's 0600, as Claude Code's
  fi && mv -f "$tmp" "$f" && { say "is off ($f)"; exit 0; }
  rm -f "$tmp"; say "is still on: could not write $f"; exit 1
fi

command -v jq >/dev/null 2>&1 || { printf 'status line: needs jq\n'; exit 0; }
in=$(cat)
self="$(readlink -f "${BASH_SOURCE[0]}")"; here=${self%/*}
rt="${XDG_RUNTIME_DIR:-/tmp}/claude-statusline"
taps="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/statusline.d"

vars=$(jq -r '
  def n: if type == "number" then floor else 0 end;
  def win: if . == null then "" else "\(.used_percentage | n) \(.resets_at | n)" end;
  # agy: a quota bucket as "used% resets_at", from the fraction left and an ISO time.
  def quota: if (.remaining_fraction | type) != "number" then "" else
    "\((1 - .remaining_fraction) * 100 + 0.5 | n) \(.reset_time // ""
      | (try (sub("\\.[0-9]+"; "") | fromdateiso8601) catch 0) | n)" end;
  (.product == "antigravity") as $agy
  | (if (.model.display_name // "" | test("^gemini"; "i")) then "gemini" else "3p" end) as $b
  | (if $agy then .model.effort // "" else "" end) as $me
  | "agy=\(if $agy then 1 else "" end)",
  "tw=\(.terminal_width | n)",
  "busy_now=\(if $agy then (.agent_state // "" | IN("", "idle", "initializing") | not) else false end)",
  "model=\(.model.display_name // ""
    | if $me != "" then sub(" \\([^)]*\\)$"; "") else . end | @sh)",
  "effort=\(.effort.level // $me | @sh)",
  "thinking=\(.thinking.enabled // true)",
  "fast=\(.fast_mode // false)",
  "dir=\(.workspace.current_dir // .cwd // "" | @sh)",
  "sid=\(if $agy then "agy-\(.conversation_id // "")" else .session_id // "none" end
    | gsub("[^A-Za-z0-9-]"; "") | @sh)",
  "transcript=\(if $agy then "" else .transcript_path // "" end | @sh)",
  "used=\(.context_window.total_input_tokens | n)",
  "size=\(.context_window.context_window_size | n)",
  "rl=\(if $agy then {} else .rate_limits // {} end | tojson | @sh)",
  "five=\(if $agy then .quota["\($b)-5h"] // {} | quota else .rate_limits.five_hour | win end | @sh)",
  "week=\(if $agy then .quota["\($b)-weekly"] // {} | quota else .rate_limits.seven_day | win end | @sh)",
  "repo_host=\(.workspace.repo.host // "" | @sh)",
  "repo_path=\(.workspace.repo // {} | if .owner and .name then "\(.owner)/\(.name)" else "" end | @sh)",
  "pr_num=\(.pr.number // "" | tostring | @sh)",
  "pr_state=\(.pr.review_state // "" | @sh)",
  "pr_kind=\(.pr.kind // "" | @sh)",
  "pr_url=\(.pr.url // "" | gsub("[^!-~]"; "") | @sh)"
' <<<"$in" 2>/dev/null) || { printf 'status line: bad input\n'; exit 0; }
eval "$vars"; sid=${sid:-none}
# agy sets no COLUMNS and sends its width instead.
[[ -n "$agy" ]] && (( tw > 0 )) && cols=$tw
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
# The prompt's palette (roest1/PS1): host 75, path 110, branch 215; dim greys for chrome.
E=$'\e'; OFF="${E}[0m"
fg() { printf -v "$1" '%s[38;2;%d;%d;%dm' "$E" "$2" "$3" "$4"; }
C_HOST="${E}[38;5;75m"; C_PATH="${E}[38;5;110m"; C_BRANCH="${E}[38;5;215m"; C_DIM="${E}[38;5;242m"; C_SEP="${E}[38;5;238m"
C_UNLIT="${E}[38;5;237m"; C_PAST="${E}[38;5;235m"; C_WARN="${E}[38;5;214m"; C_HOT="${E}[1;38;5;203m"
C_FAINT="${E}[38;5;239m"; C_MARK="${E}[38;5;248m"; SEP=" $C_SEP·$OFF "
# Every glyph here is one WezTerm draws itself (▉ and │, block and box drawing) or that
# every font the claude lane can pick carries (·). Arrows like ↻ are in 4 of 23 installed
# monospace fonts; a fallback one overlaps the next cell, so the reset time is in words.
CELL=▉

# The GitHub markers, named as roest1/PS1 names them, under this script's own prefix:
# STATUSLINE_ICON_<NAME> replaces one and empty hides it; STATUSLINE_ICON_<NAME>_W gives
# its width in columns, when not ASCII and not one double-width emoji (a Nerd Font icon is
# usually 1). Set them in settings.json's `env`, which Claude Code passes to this script.
# PR is the pull request number's prefix, so empty hides the number. 🛡️ is two characters
# (the shield and U+FE0F, which makes it draw as an emoji) and two columns.
icon() {  # <out var> <width out var> <NAME> <default>
  local n="STATUSLINE_ICON_$3" wn="STATUSLINE_ICON_$3_W" v w c
  v=${!n-$4}; w=${!wn-}
  if [[ ! "$w" =~ ^[0-9]+$ ]]; then c=${#v}; local LC_ALL=C; (( c == ${#v} )) && w=$c || w=2; fi
  printf -v "$1" '%s' "$v"; printf -v "$2" '%s' "$w"
}
icon I_PUBLIC IW_PUBLIC PUBLIC 🌎; icon I_PRIVATE IW_PRIVATE PRIVATE 🔒
icon I_PROTECTED IW_PROTECTED PROTECTED 🛡️; icon I_PR IW_PR PR '#'
icon I_AHEAD IW_AHEAD AHEAD 🔼; icon I_BEHIND IW_BEHIND BEHIND 🔽
icon I_CI_PASS IW_CI_PASS CI_PASS ✅; icon I_CI_FAIL IW_CI_FAIL CI_FAIL ❌; icon I_CI_RUN IW_CI_RUN CI_RUN ⏳
# ⚠️ is U+26A0 and U+FE0F. Bare U+26A0 is text style, one column or two by font, so the
# line's width would be a guess; with U+FE0F it is an emoji, two, as 🛡️ is.
icon I_TMP IW_TMP TMP ⚠️
# The status row in the prompt's colours: staged, unstaged, untracked, conflicted, CI.
C_STAGED="${E}[38;5;150m"; C_UNSTAGED="${E}[38;5;203m"; C_UNTRACKED="${E}[38;5;180m"
C_CI="${E}[38;5;250m"
# A pull request's number in the colour of its review state, as Claude Code's own badge
# does: pending in the yellow of its "auto mode on", the rest from the prompt's palette.
fg C_PR_PENDING 255 193 7
C_PR_APPROVED="${E}[38;5;150m"; C_PR_CHANGES="${E}[38;5;203m"; C_PR_DRAFT="$C_DIM"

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

# 75112 -> 75k, 1000000 -> 1M, 1048576 (agy's) -> 1M, 1500000 -> 1.5M
tok() {
  local v=$2
  if (( v >= 1000000 )); then
    (( v % 1000000 / 100000 )) && printf -v "$1" '%d.%dM' $(( v / 1000000 )) $(( v % 1000000 / 100000 )) || printf -v "$1" '%dM' $(( v / 1000000 ))
  elif (( v >= 1000 )); then printf -v "$1" '%dk' $(( (v + 500) / 1000 ))
  else printf -v "$1" '%d' "$v"; fi
}

# ─── where: the repo holding the cwd and its branch, from .git without forking git ─────
# The columns a name takes: an emoji or a CJK character is one character and two columns, and
# a line counted short is one Claude Code cuts. `wc -L` knows, and is asked only when the name
# is not plain ASCII. The larger of the two counts wins, so without a UTF-8 locale, or a wc
# that has -L, the answer is never below the character count.
width() {  # <out var> <text>
  local c=0
  [[ "$2" == *[![:ascii:]]* ]] && c=$(wc -L <<<"$2" 2>/dev/null) && c=${c//[!0-9]/}
  (( ${c:-0} > ${#2} )) || c=${#2}
  printf -v "$1" '%d' "$c"
}

where=; where_w=0 ref=  # ref: the branch's name, empty while detached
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
  where="$C_PATH$name$OFF"; width where_w "$name"
  if [[ -n "$gd" ]] && read -r head <"$gd/HEAD" 2>/dev/null; then
    if [[ "$head" == "ref: refs/heads/"* ]]; then br=${head#ref: refs/heads/} ref=$br; else br="@${head:0:7}"; fi
    # Mid-operation, git's own word for it, as the prompt spells it.
    op=
    if [[ -d "$gd/rebase-merge" || -d "$gd/rebase-apply" ]]; then op="|REBASE"
    elif [[ -f "$gd/MERGE_HEAD" ]]; then op="|MERGING"
    elif [[ -f "$gd/CHERRY_PICK_HEAD" ]]; then op="|CHERRY-PICKING"; fi
    where+=" $C_BRANCH$br$OFF${op:+$C_HOT$op$OFF}"; width br_w "$br"; where_w=$(( where_w + 1 + br_w + ${#op} ))
  fi
fi

# ─── the working tree, for the status row ───────────────────────────────────────────────
# `statusline.sh --git` (top of this file), started detached when its answer is 3 seconds
# old, so the row trails the tree by a few seconds and this run forks nothing for it.
# STATUSLINE_GIT_ROW=0 turns the row off, and with it every `git status`.
g_s=0 g_u=0 g_n=0 g_m=0 g_a=0 g_b=0 g_sha='' g_at=0 have_git=0
ci_s='' ci_t='' ci_sym='' ci_run='' ci_skip='' ci_exp=0  # set with the GitHub markers
if [[ -n "${top-}" && "${STATUSLINE_GIT_ROW:-1}" != 0 ]] && command -v git >/dev/null 2>&1; then
  wk=${top//\//%}; wf="$rt/git/${wk//[^A-Za-z0-9._%-]/_}"
  [[ -f "$wf" ]] && IFS='|' read -r g_s g_u g_n g_m g_a g_b g_sha g_at <"$wf"
  for v in g_s g_u g_n g_m g_a g_b g_at; do [[ "${!v}" =~ ^[0-9]+$ ]] || printf -v "$v" 0; done
  [[ "$g_sha" =~ ^[0-9a-f]{40}$ ]] || g_sha=
  (( g_at > 0 )) && have_git=1
  if (( EPOCHSECONDS - g_at >= 3 )); then
    gt=0; [[ -f "$wf.try" ]] && read -r gt <"$wf.try"
    [[ "$gt" =~ ^[0-9]+$ ]] || gt=0
    if (( EPOCHSECONDS - gt >= 3 )); then
      [[ -d "$rt/git" ]] || mkdir -p "$rt/git" 2>/dev/null
      printf '%d\n' "$EPOCHSECONDS" 2>/dev/null >"$wf.try"
      setsid -f bash "$self" --git "$top" "$wf" </dev/null >/dev/null 2>&1
    fi
  fi
fi

# ─── the repo's GitHub markers: 🌎 dotfiles main 🛡️ #217 ───────────────────────────────
# Where the prompt puts them (roest1/PS1): visibility before the name, protection and the
# pull request after the branch. The answers come from statusline-github.sh, started
# detached at most once a minute per repo and branch, and read back here with `read`, so
# drawing them forks nothing. The pull request prefers Claude Code's own `pr`, which is
# fresher, and falls back to the fetched one. Without that file, or gh, there are none.
if [[ -n "$where" && -n "$repo_host" && -n "$repo_path" && -f "$here/statusline-github.sh" ]]; then
  gk="$repo_host%$repo_path#$ref"; gk=${gk//\//%}; gk=${gk//[^A-Za-z0-9._%#-]/_}
  gf="$rt/gh/$gk" g_vis='' g_prot='' g_num='' g_state='' g_exp=0
  [[ -f "$gf" ]] && IFS='|' read -r g_vis g_prot g_num g_state g_exp <"$gf"
  [[ "$g_exp" =~ ^[0-9]+$ ]] || g_exp=0
  # The commit's Actions, for the status row: asked with the rest, and as soon as a commit
  # the row has not seen arrives (still at most once a minute).
  if [[ -n "$g_sha" ]]; then
    rk="$repo_host%$repo_path"; rk=${rk//\//%}; rk=${rk//[^A-Za-z0-9._%#-]/_}
    [[ -f "$rt/gh/ci#$rk#$g_sha" ]] \
      && IFS='|' read -r ci_s ci_t ci_sym ci_run ci_skip ci_exp <"$rt/gh/ci#$rk#$g_sha"
    [[ "$ci_exp" =~ ^[0-9]+$ ]] || ci_exp=0
  fi
  if (( EPOCHSECONDS > g_exp )) || { [[ -n "$g_sha" ]] && (( EPOCHSECONDS > ci_exp )); }; then
    gt=0; [[ -f "$gf.try" ]] && read -r gt <"$gf.try"
    [[ "$gt" =~ ^[0-9]+$ ]] || gt=0
    if (( EPOCHSECONDS - gt >= 60 )); then
      [[ -d "$rt/gh" ]] || mkdir -p "$rt/gh" 2>/dev/null
      printf '%d\n' "$EPOCHSECONDS" 2>/dev/null >"$gf.try"
      setsid -f bash "$here/statusline-github.sh" "$rt" "$repo_host" "$repo_path" "$ref" "$g_sha" \
        </dev/null >/dev/null 2>&1
    fi
  fi
  case "$g_vis" in
    public) [[ -n "$I_PUBLIC" ]] && { where="$I_PUBLIC $where"; where_w=$(( where_w + IW_PUBLIC + 1 )); } ;;
    private|internal) [[ -n "$I_PRIVATE" ]] && { where="$I_PRIVATE $where"; where_w=$(( where_w + IW_PRIVATE + 1 )); } ;;
  esac
  [[ "$g_prot" == 1 && -n "$I_PROTECTED" && -n "$ref" ]] \
    && { where+=" $I_PROTECTED"; where_w=$(( where_w + IW_PROTECTED + 1 )); }
  if [[ ! "$pr_num" =~ ^[0-9]+$ && "$g_num" =~ ^[0-9]+$ ]]; then
    pr_num=$g_num pr_state=$g_state pr_kind='' pr_url="https://$repo_host/$repo_path/pull/$g_num"
  fi
fi
# The number is a link (OSC 8, which Claude Code passes through): Ctrl+click opens the PR.
# Only with statusline-github.sh installed, whose setup (--setup) turns Claude Code's own
# badge off: without it, that badge is the PR number, and drawing it here would repeat it.
if [[ -n "$where" && "$pr_num" =~ ^[0-9]+$ && -n "$I_PR" && -f "$here/statusline-github.sh" ]]; then
  case "$pr_state" in
    approved) c=$C_PR_APPROVED ;; changes_requested) c=$C_PR_CHANGES ;;
    draft) c=$C_PR_DRAFT ;; *) c=$C_PR_PENDING ;;
  esac
  # A GitLab merge request is !12 there, so it is here.
  p=$I_PR pw=$IW_PR; [[ "$pr_kind" == mr && "$p" == '#' ]] && p='!'
  t="$p$pr_num"
  [[ -n "$pr_url" ]] && t="${E}]8;;$pr_url"$'\a'"$t${E}]8;;"$'\a'
  where+=" $c$t$OFF"; where_w=$(( where_w + 1 + pw + ${#pr_num} ))
fi

# ─── host: which machine this session runs on ───────────────────────────────────────────
# The name the prompt shows (its \h): up to the first dot, from the HOSTNAME bash sets itself,
# so no fork. STATUSLINE_HOST in settings.json's `env` replaces it, and empty hides it.
host=${STATUSLINE_HOST-${HOSTNAME%%.*}}; width host_w "$host"
[[ -n "$host" ]] && host="$C_HOST$host$OFF"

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
# Both are Claude's: agy's limits came in with its input.
if [[ -z "$agy" ]] && (( EPOCHSECONDS - try >= 300 )) && [[ -f "$here/statusline-usage.sh" ]]; then
  printf '%d\n' "$EPOCHSECONDS" 2>/dev/null >"$rt/usage.try"
  setsid -f bash "$here/statusline-usage.sh" "$rt" </dev/null >/dev/null 2>&1
fi
if [[ -z "$agy" && -f "$rt/usage" ]] && read -r ua uat uf _ useen <"$rt/usage" \
   && [[ "$ua" =~ ^[0-9]+$ && "$useen" =~ ^[0-9]+$ ]] && (( EPOCHSECONDS - useen < 900 )); then
  [[ "$uat" =~ ^[0-9]+$ ]] || uat=${week#* }
  week="$ua ${uat:-0}"
  [[ "$uf" =~ ^[0-9]+$ ]] && fable=$uf
fi
# R_FULL with Fable, R_SHORT without, R_MIN without the reset times either.
R_FULL='' RF_W=0 R_SHORT='' RS_W=0 R_MIN='' RM_W=0
add() {  # <R var> <width var> <segment> <width>
  [[ -n "${!1}" ]] && { printf -v "$1" '%s%s' "${!1}" "$SEP"; printf -v "$2" '%d' $(( ${!2} + 3 )); }
  printf -v "$1" '%s%s' "${!1}" "$3"; printf -v "$2" '%d' $(( ${!2} + $4 ))
}
if [[ -n "$five" ]]; then
  seg L LW 5-hour "${five% *}" "${five#* }"; add R_FULL RF_W "$L" "$LW"; add R_SHORT RS_W "$L" "$LW"
  seg L LW 5-hour "${five% *}" 0; add R_MIN RM_W "$L" "$LW"
fi
if [[ -n "$week" ]]; then
  seg L LW weekly "${week% *}" "${week#* }"; add R_SHORT RS_W "$L" "$LW"
  [[ -n "$fable" ]] && seg L LW weekly "${week% *}" "${week#* }" "$fable"
  add R_FULL RF_W "$L" "$LW"
  seg L LW weekly "${week% *}" 0; add R_MIN RM_W "$L" "$LW"
fi

# ─── the context bar ────────────────────────────────────────────────────────────────────
(( size > 0 )) || size=200000
compact=
# agy does not say where it compacts, so its mark is the window's end.
if [[ -n "$agy" ]]; then compact=$size
elif [[ -n "${CLAUDE_CODE_AUTO_COMPACT_WINDOW-}" ]]; then
  v=${CLAUDE_CODE_AUTO_COMPACT_WINDOW,,}
  if [[ "$v" =~ ^([0-9]+)k$ ]]; then compact=$(( BASH_REMATCH[1] * 1000 ))
  elif [[ "$v" =~ ^([0-9]+)m$ ]]; then compact=$(( BASH_REMATCH[1] * 1000000 ))
  elif [[ "$v" =~ ^[0-9]+$ ]]; then (( v <= 1000 )) && compact=$(( v * 1000 )) || compact=$v; fi
fi
[[ -n "$compact" ]] || { (( size >= 1000000 )) && compact=400000 || compact=$size; }
(( compact > size )) && compact=$size

# Its label, "177k/400k/1M": used, the mark, the window. Used is padded to the mark's width
# so the label never changes length. In agy the mark is the window, so it is "312k/1M".
tok U "$used"; tok T "$compact"; tok M "$size"
(( ${#U} < ${#T} )) && printf -v U '%*s' ${#T} "$U"
if [[ -n "$agy" ]]; then
  TAIL="$C_FAINT/$M" LABEL_W=$(( 1 + ${#U} + 1 + ${#M} ))
else
  TAIL="$C_DIM/$T$C_FAINT/$M" LABEL_W=$(( 1 + ${#U} + 1 + ${#T} + 1 + ${#M} ))
fi

# Animation state, eased once per run whatever the bar's length: the fill in thousandths of
# the window, the busy countdown, the sheen's step.
f="$rt/$sid" shown=0 busy=0 sw=-1 was=''
[[ -f "$f" ]] && read -r shown busy sw was <"$f"
[[ "$was" == pm && "$shown" =~ ^[0-9]+$ && "$busy" =~ ^[0-9]+$ && "$sw" =~ ^-?[0-9]+$ ]] || { shown=0 busy=0 sw=-1; }
target=$(( used * 1000 / size ))
if (( shown < target )); then shown=$(( shown + (target - shown + 2) / 3 ))
elif (( shown > target )); then shown=$(( shown - (shown - target + 2) / 3 )); fi
# A turn is running while the transcript keeps changing; hold "busy" for 4 ticks.
# agy says so itself (agent_state), and its transcript path is shared by every session.
if [[ "$busy_now" == true ]] || [[ -n "$transcript" && "$transcript" -nt "$f" ]]; then busy=4; elif (( busy > 0 )); then busy=$(( busy - 1 )); fi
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
  BAR="$s$OFF $c$U$TAIL$OFF"
}

# ─── layout ─────────────────────────────────────────────────────────────────────────────
# Claude Code's docs ask for lines at least 4 columns narrower than the terminal, and it
# indents the status line 2, so lines end 2 short of the edge: the same margin both sides.
# Plans are tried in order; the first whose bar gets MIN cells or more wins, and the bar
# then takes the whole of what its line has left. Every plan is one line. A line one column
# too wide is not wrapped by Claude Code but cut with "…", and it is redrawn at the new width
# within a second of a resize, so the cut is what shows for that second, never a split.
# Right alignment, for the status row, is spaces: Claude Code draws the line itself, so the
# cursor jump the prompt's right side uses would not survive. Each line starts with an SGR
# reset, so one that begins with padding is not trimmed.
# agy draws its status line from column 0, so for agy each line starts with the 2 columns
# itself. Its own `statusLine.padding` adds rows, not columns (agy 1.6.3, seen 2026-12-23).
[[ "$cols" =~ ^[0-9]+$ ]] && (( cols > 0 )) || cols=120
avail=$(( cols - 4 ))
INDENT=''; [[ -n "$agy" ]] && INDENT='  '
head='' head_w=0
for s in who where; do
  v=${!s}; vw="${s}_w"; [[ -n "$v" ]] || continue
  (( ${!vw} <= avail )) || continue
  [[ -n "$head" ]] && { head+=$SEP; head_w=$(( head_w + 3 )); }
  head+=$v; head_w=$(( head_w + ${!vw} ))
done
(( head_w > avail )) && head="$who" head_w=$who_w
# The host goes in front, and is the first of the three to go.
bare=$head bare_w=$head_w
[[ -n "$host" ]] && (( host_w + 3 + head_w <= avail )) \
  && head="$host${head:+$SEP$head}" head_w=$(( host_w + (head_w > 0 ? 3 + head_w : 0) ))
room() {  # <left width> <right width>: sets n, the bar's cells on a line holding both
  n=$(( avail - 1 - LABEL_W ))
  (( $1 > 0 )) && n=$(( n - $1 - 3 ))
  (( $2 > 0 )) && n=$(( n - $2 - 3 ))
}
right_line() {  # <segment> <width>: the segment flush right on a line of its own
  local pad; printf -v pad '%*s' $(( avail - $2 )) ''; printf '%s%s%s\n' "$OFF$INDENT" "$pad" "$1"
}
# ─── the temp folder: "tmp 84% full" on the status row ─────────────────────────────────
# Agents leave build trees in Claude Code's temp folder. Where that is a tmpfs it is RAM,
# and a full one fills swap until the machine stalls (bash/bashrc, CLAUDE_CODE_TMPDIR).
# `statusline.sh --df` (top of this file), started detached when its answer is 30 seconds
# old, so this run forks nothing for it. Shown from 80%, which leaves room to clear it
# before a build in flight takes the rest; STATUSLINE_TMP_WARN moves that. Red from 90%.
tmp_p=0 tmp_at=0 tmp_row=''
tf="$rt/df"
[[ -f "$tf" ]] && IFS='|' read -r tmp_p tmp_at <"$tf"
[[ "$tmp_p" =~ ^[0-9]+$ ]] || tmp_p=0; [[ "$tmp_at" =~ ^[0-9]+$ ]] || tmp_at=0
(( tmp_p >= ${STATUSLINE_TMP_WARN:-80} )) && tmp_row=1
if (( EPOCHSECONDS - tmp_at >= 30 )); then
  tt=0; [[ -f "$tf.try" ]] && read -r tt <"$tf.try"
  [[ "$tt" =~ ^[0-9]+$ ]] || tt=0
  if (( EPOCHSECONDS - tt >= 30 )); then
    printf '%d\n' "$EPOCHSECONDS" 2>/dev/null >"$tf.try"
    setsid -f bash "$self" --df "$tf" </dev/null >/dev/null 2>&1
  fi
fi

# ─── the status row: 1 unmerged  2 staged  1 unstaged  3 untracked  🔼2 🔽1  [11/11 ✅ 22h] ─
# The prompt's right side (roest1/PS1), on a line of its own, flush right: the same words,
# colours, order and two-space gaps. When it is wider than the line, pieces go in the
# prompt's order: untracked, unstaged, staged, ahead/behind, CI, unmerged. The temp
# folder's warning comes first and goes last: it is the one that can stall the machine.
ROW=''
if (( have_git )) || [[ -n "$ci_t" || -n "$tmp_row" ]]; then
  declare -A rs=() rw=()
  cnt() {  # <slot> <count> <word> <colour>
    (( $2 > 0 )) || return 0
    rs[$1]="$4$2 $3$OFF"; rw[$1]=$(( ${#2} + 1 + ${#3} ))
  }
  if (( have_git )); then
    cnt unmerged "$g_m" unmerged "$C_HOT"; cnt staged "$g_s" staged "$C_STAGED"
    cnt unstaged "$g_u" unstaged "$C_UNSTAGED"; cnt untracked "$g_n" untracked "$C_UNTRACKED"
    # Both arrows at once is the diverged signal, one space apart: one fact.
    s='' w=0
    (( g_a > 0 )) && s="$I_AHEAD$g_a" w=$(( IW_AHEAD + ${#g_a} ))
    (( g_b > 0 )) && { [[ -n "$s" ]] && s+=' ' w=$(( w + 1 )); s+="$I_BEHIND$g_b" w=$(( w + IW_BEHIND + ${#g_b} )); }
    [[ -n "$s" ]] && rs[sync]=$s rw[sync]=$w
  fi
  if [[ "$ci_s" =~ ^[0-9]+$ && "$ci_t" =~ ^[0-9]+$ ]]; then
    case "$ci_sym" in fail) i=$I_CI_FAIL iw=$IW_CI_FAIL ;; run) i=$I_CI_RUN iw=$IW_CI_RUN ;; *) i=$I_CI_PASS iw=$IW_CI_PASS ;; esac
    age=''
    if [[ "$ci_run" =~ ^[0-9]+$ ]]; then
      a=$(( EPOCHSECONDS - ci_run ))
      if (( a < 60 )); then age=now; elif (( a < 3600 )); then age="$(( a / 60 ))m"
      elif (( a < 86400 )); then age="$(( a / 3600 ))h"; elif (( a < 604800 )); then age="$(( a / 86400 ))d"
      else age="$(( a / 604800 ))w"; fi
    fi
    sk=''; [[ "$ci_skip" =~ ^[1-9][0-9]*$ ]] && sk=" ($ci_skip skipped)"
    t="$ci_s/$ci_t"
    rs[ci]="${C_CI}[$t $OFF$i$C_CI$sk${age:+ $age}]$OFF"
    rw[ci]=$(( 1 + ${#t} + 1 + iw + ${#sk} + ${age:+1 + }${#age} + 1 ))
  fi
  if [[ -n "$tmp_row" ]]; then
    c=$C_WARN; (( tmp_p >= 90 )) && c=$C_HOT
    rs[tmp]="${c}${I_TMP:+$I_TMP }tmp $tmp_p% full$OFF"; rw[tmp]=$(( ${I_TMP:+IW_TMP + 1 + }4 + ${#tmp_p} + 6 ))
  fi
  order=(tmp unmerged staged unstaged untracked sync ci)
  for drop in '' untracked unstaged staged sync ci unmerged tmp; do
    [[ -n "$drop" ]] && unset "rs[$drop]" "rw[$drop]"
    ROW='' ROW_W=0
    for k in "${order[@]}"; do
      [[ -n "${rs[$k]-}" ]] || continue
      [[ -n "$ROW" ]] && { ROW+='  '; ROW_W=$(( ROW_W + 2 )); }
      ROW+=${rs[$k]}; ROW_W=$(( ROW_W + rw[$k] ))
    done
    (( ROW_W <= avail )) && break
  done
  (( ROW_W <= avail )) || ROW=''
fi

plan=0
for try in 1 2 3 4 5 6 7; do
  case $try in
    1) R=$R_FULL; MIN=24; room "$head_w" "$RF_W" ;;
    2) R=$R_SHORT; room "$head_w" "$RS_W" ;;
    3) R=$R_MIN; room "$head_w" "$RM_W" ;;
    4) MIN=10 ;;
    5) R=''; room "$head_w" 0 ;;
    6) head=$bare head_w=$bare_w; room "$head_w" 0 ;;
    7) head=$who head_w=$who_w; room "$head_w" 0 ;;
  esac
  (( n >= MIN )) && { plan=$try; break; }
done
(( n > 400 )) && n=400
if (( plan == 0 )); then
  [[ -n "$head" ]] && printf '%s%s\n' "$OFF$INDENT" "$head"
else
  bar "$n"
  printf '%d %d %d pm\n' "$shown" "$busy" "$sw" 2>/dev/null >"$f"
  printf '%s%s%s%s\n' "$OFF$INDENT" "${head:+$head$SEP}" "$BAR" "${R:+$SEP$R}"
fi
[[ -n "$ROW" ]] && right_line "$ROW" "$ROW_W"
exit 0
