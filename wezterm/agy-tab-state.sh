#!/usr/bin/env bash
# wezterm/agy-tab-state.sh — Antigravity CLI (`agy`) `title` command
#
# Reads agy's live session JSON on stdin, prints a plain pane title to stdout
# (which agy sends to the terminal), and publishes the session's state to
# wezterm's tab as the `agent_state` user var (OSC 1337 SetUserVar).
#
# Configure in ~/.gemini/antigravity-cli/settings.json (automated by
# `agy-tab-state.sh --setup`, called from wezterm/deps.sh on `make install`):
#
#   "title": {
#     "type": "command",
#     "command": "~/.config/wezterm/agy-tab-state.sh"
#   }
#
# State mapping (first match wins):
#   waiting     tool_confirmation_pending, any subagent waiting, authenticating,
#               or error — needs attention right now, outranking working
#   asking      agent_state == "reviewing" (plan / artifact review)
#   working     any active agent_state (working, tool_use, thinking, ...)
#   background  idle with task_count > 0 or any subagent running
#   complete    idle with nothing in flight (and initializing at startup)
#
# Why a `title` command rather than hooks.json or statusLine:
#   - agy's hooks.json has no Notification / permission-prompt event, so hooks
#     alone cannot detect `waiting`.
#   - `title` stays live even when /statusline is off or moved to its own repo.
#   - agy re-runs `title` on every state transition (including Esc / cancel), so
#     no transcript watcher is needed to retire stale claims.
#
# Where the user var goes: agy reads stdout for the title and strips control
# characters from it, so the OSC 1337 sequence is written directly to the
# pane's pty (the first ancestor whose fd 1, 2, or 0 is /dev/pts/*).
# AGY_TAB_TTY overrides that, for tests. It never fails: 30 consecutive errors
# would make agy disable the command for the session.

# `agy-tab-state.sh --setup`: wire the `title` command into agy's
# ~/.gemini/antigravity-cli/settings.json (AGY_SETTINGS_FILE overrides for
# tests). Why a JSON edit rather than symlinking settings.json into this repo:
# agy saves settings by atomic rename (0600), which replaces a symlink with a
# regular file on the first /model, /effort, /config, or "Always allow" write,
# and settings.json holds machine-local choices. Mirrors statusline.sh --setup.
if [[ "${1-}" == --setup ]]; then
  f="${AGY_SETTINGS_FILE:-$HOME/.gemini/antigravity-cli/settings.json}"
  # shellcheck disable=SC2088  # literal ~: agy expands a leading ~ in settings.json
  cmd='~/.config/wezterm/agy-tab-state.sh'
  say() { printf 'agy tab state: %s\n' "$1"; }
  if [[ -z "${AGY_SETTINGS_FILE-}" && ! -e "$f" ]] && ! command -v agy >/dev/null 2>&1; then
    exit 0
  fi
  command -v jq >/dev/null 2>&1 || { say "cannot wire $f without jq"; exit 1; }
  [[ -L "$f" ]] && f=$(readlink -f "$f")
  if [[ -s "$f" ]]; then
    jq -e 'type == "object"' "$f" >/dev/null 2>&1 || { say "leaving $f alone (not a JSON object)"; exit 1; }
    cur=$(jq -r 'if (.title | type) == "object" then .title.command // "" else "" end' "$f" 2>/dev/null)
    if [[ "$cur" == "$cmd" ]]; then
      say "title command already configured ($f)"
      exit 0
    elif [[ -n "$cur" ]]; then
      say "title command already points to $cur ($f) — leaving it alone"
      exit 0
    fi
  fi
  mkdir -p "${f%/*}" 2>/dev/null || { say "cannot create ${f%/*}"; exit 1; }
  tmp=$(mktemp "$f.XXXXXX" 2>/dev/null) || { say "cannot write beside $f"; exit 1; }
  if [[ -s "$f" ]]; then
    jq --arg cmd "$cmd" '.title = {"type": "command", "command": $cmd}' "$f" >"$tmp" 2>/dev/null \
      && chmod --reference="$f" "$tmp"
  else
    jq -n --arg cmd "$cmd" '{"title": {"type": "command", "command": $cmd}}' >"$tmp" 2>/dev/null
  fi && mv -f "$tmp" "$f" && { say "configured title command ($f)"; exit 0; }
  rm -f "$tmp"; say "could not write $f"; exit 1
fi

input=$(cat 2>/dev/null)

state=complete
title=agy
sid=

if command -v jq >/dev/null 2>&1; then
  parsed=$(jq -r '
    def clean: gsub("[\\r\\n\\t]+"; " ") | gsub("^ +| +$"; "");
    (.agent_state // "") as $as
    | (.subagents // []) as $subs
    | (
        if (.tool_confirmation_pending == true)
           or ($subs | any(.status == "waiting"))
           or ($as == "authenticating")
           or ($as == "error") then
          "waiting"
        elif $as == "reviewing" then
          "asking"
        elif ($as | IN("", "idle", "initializing") | not) then
          "working"
        elif ((.task_count // 0) > 0)
             or ($subs | any(.status == "running")) then
          "background"
        else
          "complete"
        end
      ) as $state
    | (
        (.conversation_title // "" | clean) as $ct
        | if $ct != "" then $ct
          else
            (.workspace.current_dir // .cwd // "") as $raw_dir
            | ($raw_dir | sub("/+$"; "")) as $dir
            | if $raw_dir == "" then "agy"
              elif $dir == "" then "/"
              elif ($dir | contains("/")) then ($dir | split("/") | last)
              else $dir
              end
          end
      ) as $title
    | "state=\($state | @sh)",
      "title=\($title | @sh)",
      "sid=\(.conversation_id // .session_id // "" | gsub("[^A-Za-z0-9-]"; "") | @sh)"
  ' <<<"$input" 2>/dev/null) && eval "$parsed"
fi

# Always print the title for agy's OSC 0/2 window title.
printf '%s\n' "${title:-agy}"

tty=${AGY_TAB_TTY:-}
p=$PPID n=0
while [ -z "$tty" ] && [ "${p:-0}" -gt 1 ] && [ $n -lt 6 ]; do
  for fd in 1 2 0; do
    t=$(readlink "/proc/$p/fd/$fd" 2>/dev/null)
    case "$t" in /dev/pts/*) tty=$t; break ;; esac
  done
  [ -n "$tty" ] && break
  # Field 4 of /proc/<pid>/stat is the parent; cut after the ")" that ends
  # the command name, which may itself hold spaces.
  p=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f2) n=$((n + 1))
done
[ -n "$tty" ] || exit 0

# Deduplicate per session + tty: agy invokes `title` on token/quota ticks too,
# so only emit OSC 1337 when the mapped state actually changes on this pane.
dir="${XDG_RUNTIME_DIR:-/tmp}/agent-tab-state"
key="agy-${sid:-nosid}-${tty//\//_}"
last_file="$dir/$key"
last=$(cat "$last_file" 2>/dev/null)
if [ "$last" != "$state" ]; then
  mkdir -p "$dir" 2>/dev/null && printf '%s' "$state" >"$last_file" 2>/dev/null
  printf '\033]1337;SetUserVar=agent_state=%s\007' "$(printf '%s' "$state" | base64 -w0)" \
    >"$tty" 2>/dev/null
fi

exit 0
