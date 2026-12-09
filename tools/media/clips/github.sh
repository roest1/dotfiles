# github, on this public repo only. It can edit the repo it shows, so nothing
# here presses enter except on the repo's own row, and every key waits for the
# screen it is meant for. It stays off the secrets and account tabs.
# shellcheck shell=bash

clip() {
  local p=$SHELL_PANE
  run "$p" github
  wait_for "$p" 'enter open · o browser'
  sleep 1
  keys "$p" $'\r'
  wait_for "$p" 'all branches'
  sleep 2
  keys "$p" k
  wait_for "$p" 'h/l pick a tab'
  keys "$p" l
  wait_for "$p" '[ 🔀 Pull Requests ]'
  sleep 2
  keys "$p" h
  wait_for "$p" '[ 🌿 Branches ]'
  keys "$p" h
  wait_for "$p" 'contributors'
  sleep 1
  keys "$p" j
  wait_for "$p" 'reaches the tabs'
  keys "$p" G
  sleep 4
}
