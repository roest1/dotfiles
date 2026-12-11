#!/usr/bin/env bash
# ─── Section runner ──────────────────────────────────────────────────────────
#
# Installs the tools for one or more manifest sections, then runs their `post`
# commands. install.sh handles the `link` lines; this handles `tool` and `post`.
#
#   run_tools  [section...]     install tools (all sections if none given)
#   run_post   [section...]     run post commands
#   run_check  [section...]     verify tools are present; non-zero if any missing

HERE_RUN="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# A plugin's <section>/deps.sh sources lib/pkg.sh through this, since it lives
# in another repo and cannot find the core by relative path.
export DOTFILES_LIB="$HERE_RUN"
# shellcheck source=./manifest.sh
source "$HERE_RUN/manifest.sh"
# shellcheck source=./providers.sh
source "$HERE_RUN/providers.sh"

run_tools() {
  manifest_scope_into "$@" || return 0

  pkg_detect
  ensure_local_bin_on_path

  local current="" section provider cmd pkg
  local ran_any=0

  while IFS=$'\t' read -r section provider cmd pkg; do
    [[ -z "$section" ]] && continue
    if [[ "$section" != "$current" ]]; then
      current="$section"
      echo ""
      echo "[$section]"
      echo "-------------------------------------------"
    fi
    if ! tool_applies_here "$cmd"; then
      echo "  ↷  $cmd — $(tool_na_reason "$cmd")"
      ran_any=1
      continue
    fi
    provider_install "$provider" "$cmd" "$pkg" || true
    ran_any=1
  done < <(manifest_lines tool ${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"})

  [[ $ran_any -eq 0 ]] && echo "  (no tools enabled)"

  run_hooks "$@"
  return 0
}

# Per-section escape hatch: <section>/deps.sh, run after that section's tools.
#
# The manifest covers the declarative ~90%. The rest is genuinely conditional —
# dnf needing clang-devel for bindgen, a clipboard backend picked by display
# server — and forcing that into a table would mean
# inventing a DSL to express `if`. A script is the honest shape for it.
run_hooks() {
  manifest_scope_into "$@" || return 0
  local s
  for s in ${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"}; do
    local hook="$MANIFEST_ROOT/$s/deps.sh"
    if [[ -f "$hook" ]]; then
      echo ""
      echo "[$s] platform fixups"
      echo "-------------------------------------------"
      # shellcheck disable=SC1090
      bash "$hook" || note_failure "${hook/#"$HOME"/\~} failed"
    fi
  done
}

run_post() {
  manifest_scope_into "$@" || return 0

  local section cmdline
  while IFS=$'\t' read -r section cmdline; do
    [[ -z "$cmdline" ]] && continue
    echo ""
    echo "[$section] post: $cmdline"
    echo "-------------------------------------------"
    ( cd "$MANIFEST_ROOT" && eval "$cmdline" ) || note_failure "post step failed: $cmdline"
  done < <(manifest_lines post ${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"})
}

# A failed hook or post step does not stop the run: the other sections still
# install. But one ⚠️ line in four hundred is a failure nobody sees, and the
# old binary it left behind still passes `make check`. So `make install` sets
# DOTFILES_FAILURES to a file, every failure is also written there (plugins
# included, since they inherit the variable), and run_failures repeats them
# as the last thing on screen and makes the exit status non-zero.
note_failure() {
  echo "  ⚠️  $1"
  [[ -n "${DOTFILES_FAILURES:-}" ]] && printf '%s\n' "$1" >>"$DOTFILES_FAILURES"
  return 0
}

run_failures() {
  [[ -s "${DOTFILES_FAILURES:-}" ]] || return 0
  echo ""
  echo "❌ $(wc -l <"$DOTFILES_FAILURES") step(s) failed; the cause is printed under each above:"
  sed 's/^/   /' "$DOTFILES_FAILURES"
  return 1
}

# The line under a section in run_check: what to run when something is missing.
#
# The Makefile's targets are the core's sections only, so for a plugin's section
# `make install <section>` dies with "No rule to make target". Bare `make install`
# is what reaches plugins. It may not install a `manual` tool either: a plugin's
# deps.sh can just print the command to run by hand, so name that file too.
check_hint() {
  local section="$1" section_missing="$2" by_hand="$3"
  local hook="$MANIFEST_ROOT/$section/deps.sh"

  if [[ $section_missing -eq 0 ]]; then
    echo "  all present"
  elif [[ "$MANIFEST_ROOT" -ef "$HERE_RUN/.." ]]; then
    echo "  run 'make install $section'"
  elif [[ $by_hand -eq 1 && -f "$hook" ]]; then
    echo "  run 'make install'; if it is still missing, see ${hook/#"$HOME"/\~}"
  else
    echo "  run 'make install'"
  fi
}

# Verify every enabled tool resolves. Commented-out lines are absent from the
# manifest output, so a disabled tool is never reported MISSING — that's what
# makes the node toggle produce a clean check rather than a wall of failures.
run_check() {
  manifest_scope_into "$@" || return 0

  local current="" section provider cmd pkg missing=0 section_missing=0 by_hand=0

  while IFS=$'\t' read -r section provider cmd pkg; do
    [[ -z "$section" ]] && continue
    if [[ "$section" != "$current" ]]; then
      if [[ -n "$current" ]]; then
        check_hint "$current" "$section_missing" "$by_hand"
      fi
      current="$section"
      section_missing=0
      by_hand=0
      echo ""
      echo "[$section]"
      echo "-------------------------------------------"
    fi

    if ! tool_applies_here "$cmd"; then
      printf "  %-14s n/a (%s)\n" "$cmd" "$(tool_na_reason "$cmd")"
    elif command -v "$cmd" >/dev/null 2>&1; then
      printf "  %-14s ok\n" "$cmd"
    else
      printf "  %-14s MISSING\n" "$cmd"
      missing=$((missing + 1))
      section_missing=1
      [[ "$provider" == manual ]] && by_hand=1
    fi
  done < <(manifest_lines tool ${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"})

  if [[ -n "$current" ]]; then
    check_hint "$current" "$section_missing" "$by_hand"
  fi

  echo ""
  return $(( missing > 0 ? 1 : 0 ))
}
