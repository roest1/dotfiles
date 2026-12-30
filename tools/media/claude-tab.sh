#!/usr/bin/env bash
# claude-tab.sh <tab name> <seconds> <state>...
#
# Stands in for a Claude Code session in a recording: it walks through the
# states, holding each one, and stays on the last. The title is what Claude Code
# would set and the state goes through the real wezterm/claude-tab-state.sh, so wezterm
# does what it does for a session. A live one would show each state only when
# Claude got there, and would put a real session on a public page.
#
# It cannot notice Claude Code changing its title or its hooks.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLAUDE_TAB_TTY="$(tty)"
export CLAUDE_TAB_TTY

name=$1 hold=$2
shift 2

hook() { # <event> [background tasks, as JSON]
  jq -nc --arg s "media-$$" --argjson b "${2:-[]}" '{session_id: $s, background_tasks: $b}' \
    | "$ROOT/wezterm/claude-tab-state.sh" "$1"
}
title() { printf '\033]0;%s %s\007' "$1" "$name"; }
say() { printf '\033[2J\033[3;4H\033[1m%s\033[0m\033[5;4H%s' "$1" "$2"; }

state() {
  title ✳
  case $1 in
    working) say "Working" "Claude is running." && hook prompt ;;
    asking) say "Asking" "Claude asked you a multiple-choice question." && hook asking ;;
    waiting) say "Waiting" "Claude needs your permission." && hook waiting ;;
    background) say "Background" "The turn is over, but a background task is still running." && hook stop '[{}]' ;;
    complete) say "Complete" "Claude is done." && hook stop ;;
    *) echo "claude-tab.sh: no state '$1'" >&2 && exit 2 ;;
  esac
}

# hold_for <state> <seconds>, with the title's spinner turning while it works.
hold_for() {
  local end=$((SECONDS + $2)) c
  while ((SECONDS < end)); do
    if [[ $1 == working ]]; then
      for c in ◐ ◑ ◒ ◓; do title "$c"; sleep 0.25; done
    else
      sleep 0.25
    fi
  done
}

printf '\033[?25l'
for s in "$@"; do
  state "$s"
  hold_for "$s" "$hold"
done
while :; do hold_for "$s" 3600; done
