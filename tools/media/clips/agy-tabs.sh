# The tab bar: one agy tab going through its states, then a tab in each.
# shellcheck shell=bash disable=SC2034

ROWS=10

setup() {
  mkdir -p "$WORK/bin"
  cp /usr/bin/bash "$WORK/bin/agy"
}

clip() {
  local t s tabs=()
  t=$(tab "$WORK/bin/agy" "$HERE/agy-tab.sh" 'fix tabs' 2 working asking working waiting working background complete)
  wait_for "$t" 'Antigravity is done.' 40
  sleep 2
  for s in working:'run tests' asking:'review plan' waiting:'approve push' background:'long build'; do
    tabs+=("$(tab "$WORK/bin/agy" "$HERE/agy-tab.sh" "${s#*:}" 1 "${s%%:*}")")
    sleep 1.2
  done
  for s in "${tabs[@]}" "$t" 0; do
    show "$s"
    sleep 1.2
  done
  show "$t"
  sleep 1
}
