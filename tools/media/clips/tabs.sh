# The tab bar: one Claude tab going through its states, then a tab in each.
# shellcheck shell=bash disable=SC2034

ROWS=10

clip() {
  local t s tabs=()
  t=$(tab bash "$HERE/claude-tab.sh" 'fix login' 2 working asking working waiting working background complete)
  wait_for "$t" 'Claude is done.' 40
  sleep 2
  for s in working:'run tests' asking:'pick color' waiting:'push branch' background:'long build'; do
    tabs+=("$(tab bash "$HERE/claude-tab.sh" "${s#*:}" 1 "${s%%:*}")")
    sleep 1.2
  done
  for s in "${tabs[@]}" "$t" 0; do
    show "$s"
    sleep 1.2
  done
}
