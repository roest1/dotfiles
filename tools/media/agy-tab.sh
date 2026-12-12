#!/usr/bin/env bash
# agy-tab.sh <tab name> <seconds> <state>...
#
# Stands in for an Antigravity CLI (`agy`) session in a recording: it walks
# through the states, holding each one, and stays on the last. Invoked via a
# temporary copy of bash named `agy` (see tools/media/clips/agy-tabs.sh) so
# wezterm's foreground_process_name ends in `/agy`, exercising the real
# `is_agy_pane()` matcher alongside the real `wezterm/agy-tab-state.sh`.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AGY_TAB_TTY="$(tty)"
export AGY_TAB_TTY

name=$1 hold=$2
shift 2

emit() { # <json payload>
  local title
  title=$(printf '%s' "$1" | "$ROOT/wezterm/agy-tab-state.sh")
  printf '\033]0;%s\007' "$title"
}
say() { printf '\033[2J\033[3;4H\033[1m%s\033[0m\033[5;4H%s' "$1" "$2"; }

state() {
  local sid="media-agy-$$"
  case $1 in
    working)
      say "Working" "Antigravity is running."
      emit "$(jq -nc --arg s "$sid" --arg t "$name" '{conversation_id:$s,conversation_title:$t,agent_state:"working"}')"
      ;;
    asking)
      say "Asking" "Antigravity is waiting on your review."
      emit "$(jq -nc --arg s "$sid" --arg t "$name" '{conversation_id:$s,conversation_title:$t,agent_state:"reviewing"}')"
      ;;
    waiting)
      say "Waiting" "Antigravity needs your permission."
      emit "$(jq -nc --arg s "$sid" --arg t "$name" '{conversation_id:$s,conversation_title:$t,agent_state:"tool_use",tool_confirmation_pending:true}')"
      ;;
    background)
      say "Background" "The turn is over, but a background task is still running."
      emit "$(jq -nc --arg s "$sid" --arg t "$name" '{conversation_id:$s,conversation_title:$t,agent_state:"idle",task_count:1}')"
      ;;
    complete)
      say "Complete" "Antigravity is done."
      emit "$(jq -nc --arg s "$sid" --arg t "$name" '{conversation_id:$s,conversation_title:$t,agent_state:"idle"}')"
      ;;
    *) echo "agy-tab.sh: no state '$1'" >&2 && exit 2 ;;
  esac
}

printf '\033[?25l'
for s in "$@"; do
  state "$s"
  sleep "$hold"
done
while :; do sleep 3600; done
