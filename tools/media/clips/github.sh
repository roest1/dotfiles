# github, on github-tui's invented account (record.sh, INVENTED): its stand-in gh
# answers every request, so this films nobody's account and no key here can
# change a repo. Every key still waits for the screen it is meant for.
# shellcheck shell=bash disable=SC2034

INVENTED=1

clip() {
  local p=$SHELL_PANE
  run "$p" github
  wait_for "$p" 'lighthouse'
  sleep 1
  type_in "$p" '/lighthouse'
  sleep 0.6
  keys "$p" $'\r'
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
