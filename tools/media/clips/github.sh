# github, on github-tui's invented account (record.sh, INVENTED): its stand-in gh
# answers every request, so this films nobody's account and no key here can
# change a repo. Waits match fixture data rather than icons, footer hints or
# lane-collapse state, so routine UI polish in github-tui does not break it.
# shellcheck shell=bash disable=SC2034

INVENTED=1

setup() {
  keys "$SHELL_PANE" "cd '$WORK/github/public/lighthouse' && clear"$'\r'
  sleep 0.5
}

clip() {
  local p=$SHELL_PANE
  run "$p" github
  wait_for "$p" 'lighthouse'
  # Older pins open on the repo list with lighthouse selected; newer pins land
  # directly inside the repo's Branches tab.
  if [[ "$(mux get-text --pane-id "$p" 2>/dev/null || true)" != *Branches* ]]; then
    sleep 1
    keys "$p" $'\r'
  fi
  wait_for "$p" 'fix/beam-drift'
  sleep 2
  keys "$p" ggk
  sleep 0.4
  keys "$p" l
  wait_for "$p" 'Keep the beam level'
  sleep 2
  keys "$p" h
  wait_for "$p" 'fix/beam-drift'
  keys "$p" h
  wait_for "$p" 'Keeps the light on'
  sleep 1
  keys "$p" j
  sleep 0.5
  keys "$p" G
  sleep 4
}
