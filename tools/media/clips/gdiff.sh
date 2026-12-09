# gdiff, beside the plain diff it replaces.
# shellcheck shell=bash

clip() {
  local what='eac7166^! -- tui/dots/src/repo.rs'
  run "$SHELL_PANE" "git --no-pager diff $what"
  sleep 4
  keys "$SHELL_PANE" $'clear\r'
  sleep 0.5
  run "$SHELL_PANE" "gdiff $what"
  sleep 4
  keys "$SHELL_PANE" ' '
  sleep 3
}
