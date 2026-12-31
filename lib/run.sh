#!/usr/bin/env bash
# ─── Section runner ──────────────────────────────────────────────────────────
#
# Installs the tools for one or more manifest sections, then runs their `post`
# commands. install.sh handles standalone `make link`; `run_install` drives
# `make install` (linking the whole repo first, then running tools, fixups,
# post and verification per section with shared result tracking).
#
#   run_install [section...]    full install with unified per-section summary
#   run_check   [section...]    verify tools are present; non-zero if any missing
#
# Those two are what the Makefile and lib/plugins.sh call. `run_tools`,
# `run_hooks`, `run_post`, `note_failure` and `run_failures` are the install path
# from before `run_install`, and nothing calls them.

HERE_RUN="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# A plugin's <section>/deps.sh sources lib/pkg.sh through this, since it lives
# in another repo and cannot find the core by relative path.
export DOTFILES_LIB="$HERE_RUN"
# shellcheck source=./manifest.sh
source "$HERE_RUN/manifest.sh"
# shellcheck source=./providers.sh
source "$HERE_RUN/providers.sh"
# shellcheck source=./link.sh
source "$HERE_RUN/link.sh"
# shellcheck source=./install_ui.sh
source "$HERE_RUN/install_ui.sh"

# Run a command capturing stdout+stderr to $1.
# In plain/non-TTY/VERBOSE mode, also stream live via `tee` so CI logs retain
# full real-time context. Returns the command's exact exit code.
_run_capture() {
  local log_file="$1"; shift
  local rc=0
  if [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]]; then
    "$@" 2>&1 | tee "$log_file"
    rc="${PIPESTATUS[0]}"
  else
    "$@" >"$log_file" 2>&1
    rc=$?
  fi
  return "$rc"
}

# Make sure user tool directories are on PATH even when invoked outside the
# Makefile (e.g. standalone `plugins_run install` or tests).
#
# Also load-bearing for the drawer: install_ui_run_step runs each step in a
# background worker, so an installer's own `export PATH=...` dies with its step.
# Every folder an installer puts tools in must be listed here, or the next step
# cannot see what the last one installed.
_run_ensure_tool_paths() {
  local d
  for d in \
    "$HOME/.local/bin" \
    "$HOME/.local/share/mise/shims" \
    "$HOME/.cargo/bin" \
    "$HOME/.bun/bin" \
    "$HOME/.dotnet/tools"; do
    case ":$PATH:" in
      *":$d:"*) ;;
      *) PATH="$d:$PATH" ;;
    esac
  done
  export PATH
}

# Link every scoped section in MANIFEST_ROOT FIRST — before any sudo or network
# step runs — so Ctrl-C mid-install never leaves later sections unlinked.
# Records per-section link counts into $DOTFILES_RUN_DIR/link_state/.
_run_install_repo_links() {
  local repo_label="$1" repo_key="$2"; shift 2
  local -a sections=("$@")
  local backup_dir tmp_log
  backup_dir="$HOME/.dotfiles_backup/$(date +%Y%m%d_%H%M%S)"
  tmp_log="$(mktemp)"

  # 1. Submodules (before linking, because link lines may point into them)
  printf '\n[submodules]\n' >>"$DOTFILES_INSTALL_LOG"
  local sub_rc=0
  _run_capture "$tmp_log" link_prepare_submodules "$MANIFEST_ROOT" || sub_rc=$?
  cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"
  if [[ -s "$tmp_log" ]]; then
    install_ui_classify_output "$repo_label" "submodules" "submodules" "$sub_rc" "$tmp_log"
  fi

  # 2. Initialize per-section counters
  local s st_file
  for s in "${sections[@]}"; do
    st_file="$DOTFILES_RUN_DIR/link_state/${repo_key}_${s}"
    printf '0 0 0 0\n' >"$st_file"
  done

  # 3. Walk all link lines for this repo
  local section src dest lrc total changed failed warned
  while IFS=$'\t' read -r section src dest; do
    [[ -z "$section" ]] && continue
    st_file="$DOTFILES_RUN_DIR/link_state/${repo_key}_${section}"
    read -r total changed failed warned <"$st_file"
    total=$(( total + 1 ))

    lrc=0
    _run_capture "$tmp_log" link_file "$MANIFEST_ROOT/$src" "$dest" "$MANIFEST_ROOT" "$backup_dir" || lrc=$?
    printf '[%s] link %s -> %s\n' "$section" "$src" "$dest" >>"$DOTFILES_INSTALL_LOG"
    cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"

    install_ui_classify_output "$repo_label" "$section" "link $dest" "$lrc" "$tmp_log"
    (( INSTALL_STEP_HAD_CHANGE )) && changed=$(( changed + 1 ))
    (( INSTALL_STEP_HAD_WARN )) && warned=$(( warned + 1 ))
    (( INSTALL_STEP_HAD_FAIL || lrc != 0 )) && failed=$(( failed + 1 ))

    printf '%d %d %d %d\n' "$total" "$changed" "$failed" "$warned" >"$st_file"
  done < <(manifest_lines link "${sections[@]}")

  # 4. Orphan pruning
  local prc=0
  _run_capture "$tmp_log" prune_orphans "$MANIFEST_ROOT" "${sections[@]}" || prc=$?
  if [[ -s "$tmp_log" ]]; then
    cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"
    install_ui_classify_output "$repo_label" "orphans" "prune_orphans" "$prc" "$tmp_log"
  fi

  # 5. Repo-local git hooks
  _run_capture "$tmp_log" link_setup_githooks "$MANIFEST_ROOT" || true
  [[ -s "$tmp_log" ]] && cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"

  rm -f "$tmp_log"
}

# Full unified install for MANIFEST_ROOT:
#   1. Link the entire repo first (safety against Ctrl-C mid-install).
#   2. Per section: tools -> deps.sh fixups -> post -> presence verification.
#   3. Emit one compact summary row per section (full detail in install.log;
#      full live output in non-TTY / CI / VERBOSE=1).
run_install() {
  if (( $# )); then
    manifest_validate_sections "$@" || return 1
  fi
  manifest_scope_into "$@" || return 0
  local -a sections=("${MANIFEST_SCOPE[@]}")

  _run_ensure_tool_paths
  install_ui_init
  local owned="$INSTALL_UI_CREATED"

  install_ui_banner

  local repo_label="${DOTFILES_REPO_LABEL:-dotfiles}"
  local repo_key
  repo_key="$(printf '%s' "$repo_label" | tr -cs 'A-Za-z0-9_-' '_')"
  install_ui_repo_header "$repo_label" "$MANIFEST_ROOT"

  # Phase A: link the whole repo first before any sudo or network step.
  _run_install_repo_links "$repo_label" "$repo_key" "${sections[@]}"

  pkg_detect
  ensure_local_bin_on_path

  local tmp_log
  tmp_log="$(mktemp)"

  install_ui_repo_begin "$repo_label" "${#sections[@]}"

  # Phase B: tools -> hook -> post -> presence check per section.
  local s t0 t1 dur_ms
  for s in "${sections[@]}"; do
    t0="$(_install_ui_now_ms)"
    install_ui_section_begin "$s"
    printf '\n─── [%s] ───\n' "$s" >>"$DOTFILES_INSTALL_LOG"

    local st_file link_total=0 link_changed=0 link_failed=0 link_warned=0
    st_file="$DOTFILES_RUN_DIR/link_state/${repo_key}_${s}"
    [[ -f "$st_file" ]] && read -r link_total link_changed link_failed link_warned <"$st_file"

    local sec_fail=$(( link_failed > 0 ? 1 : 0 ))
    local sec_warn=$(( link_warned > 0 ? 1 : 0 ))
    local sec_change=$(( link_changed > 0 ? 1 : 0 ))
    local tool_total=0 tool_installed=0 post_total=0

    # 1. Tools
    local _sec provider cmd pkg trc
    while IFS=$'\t' read -r _sec provider cmd pkg; do
      [[ -z "$cmd" ]] && continue
      tool_total=$(( tool_total + 1 ))

      if ! tool_applies_here "$cmd"; then
        local na_line
        na_line="  ↷  $cmd — $(tool_na_reason "$cmd")"
        printf '%s\n' "$na_line" >>"$DOTFILES_INSTALL_LOG"
        [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]] && printf '%s\n' "$na_line"
        continue
      fi

      # Single `manual` provider with a section deps.sh: defer to deps.sh so we
      # don't emit 3 lines of redundant "no provider could install" noise.
      if [[ "$provider" == manual ]] && ! command -v "$cmd" >/dev/null 2>&1 && [[ -f "$MANIFEST_ROOT/$s/deps.sh" ]]; then
        printf '  ↷  %s is manual — deferring to %s/deps.sh\n' "$cmd" "$s" >>"$DOTFILES_INSTALL_LOG"
        continue
      fi

      trc=0
      install_ui_run_step "tool: $cmd" "$tmp_log" provider_install "$provider" "$cmd" "$pkg" || trc=$?
      cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"

      if (( trc == 0 )) && command -v "$cmd" >/dev/null 2>&1; then
        # Tool is present: drop any transient warnings emitted by earlier
        # providers in a `||` fallback chain, and only record real changes.
        if grep -qE '➡️|⬆️|🔗' "$tmp_log" 2>/dev/null; then
          tool_installed=$(( tool_installed + 1 ))
          sec_change=1
          install_ui_record_change "$repo_label" "$s" "installed/updated $cmd"
        fi
      else
        install_ui_classify_output "$repo_label" "$s" "tool $cmd" "$trc" "$tmp_log"
        (( INSTALL_STEP_HAD_FAIL )) && sec_fail=1
        (( INSTALL_STEP_HAD_WARN )) && sec_warn=1
        (( INSTALL_STEP_HAD_CHANGE )) && sec_change=1
      fi
    done < <(manifest_lines tool "$s")

    # 2. Platform fixups hook (<section>/deps.sh)
    local hook="$MANIFEST_ROOT/$s/deps.sh"
    if [[ -f "$hook" ]]; then
      printf '\n[%s] platform fixups (%s)\n' "$s" "${hook/#"$HOME"/\~}" >>"$DOTFILES_INSTALL_LOG"
      [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]] && printf '\n[%s] platform fixups\n' "$s"
      local hrc=0
      install_ui_run_step "fixups ($s/deps.sh)" "$tmp_log" bash "$hook" || hrc=$?
      cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"
      install_ui_classify_output "$repo_label" "$s" "${hook/#"$HOME"/\~}" "$hrc" "$tmp_log"
      (( INSTALL_STEP_HAD_FAIL )) && sec_fail=1
      (( INSTALL_STEP_HAD_WARN )) && sec_warn=1
      (( INSTALL_STEP_HAD_CHANGE )) && sec_change=1
    fi

    # 3. Post commands
    local cmdline prc
    while IFS=$'\t' read -r _sec cmdline; do
      [[ -z "$cmdline" ]] && continue
      post_total=$(( post_total + 1 ))
      printf '\n[%s] post: %s\n' "$s" "$cmdline" >>"$DOTFILES_INSTALL_LOG"
      [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]] && printf '\n[%s] post: %s\n' "$s" "$cmdline"
      prc=0
      install_ui_run_step "post: $cmdline" "$tmp_log" bash -c 'cd "$1" && eval "$2"' _ "$MANIFEST_ROOT" "$cmdline" || prc=$?
      cat "$tmp_log" >>"$DOTFILES_INSTALL_LOG"
      install_ui_classify_output "$repo_label" "$s" "post: $cmdline" "$prc" "$tmp_log"
      (( INSTALL_STEP_HAD_FAIL )) && sec_fail=1
      (( INSTALL_STEP_HAD_WARN )) && sec_warn=1
      (( INSTALL_STEP_HAD_CHANGE )) && sec_change=1
    done < <(manifest_lines post "$s")

    # 4. Presence verification for this section's declared tools (replaces the
    #    redundant 95-line `make check` sweep at the end of `make install`).
    local -a missing_cmds=()
    while IFS=$'\t' read -r _sec provider cmd pkg; do
      [[ -z "$cmd" ]] && continue
      tool_applies_here "$cmd" || continue
      if ! command -v "$cmd" >/dev/null 2>&1; then
        missing_cmds+=("$cmd")
        if ! install_ui_section_has_notice "$repo_label" "$s" "$cmd"; then
          local hint=""
          if [[ "$MANIFEST_ROOT" -ef "$HERE_RUN/.." ]]; then
            hint="make install $s"
          elif [[ "$provider" == manual && -f "$hook" ]]; then
            hint="see ${hook/#"$HOME"/\~}"
          else
            hint="make install"
          fi
          install_ui_record_warning "$repo_label" "$s" "$cmd is missing" "$hint"
          sec_warn=1
        fi
      fi
    done < <(manifest_lines tool "$s")

    # 5. Summarize this section into one compact line
    local status="ok"
    if (( sec_fail )); then
      status="fail"
    elif (( sec_warn )); then
      status="warn"
    elif (( sec_change )); then
      status="changed"
    fi

    local -a parts=()
    if (( link_changed > 0 )); then
      parts+=("+${link_changed} linked")
    elif (( link_total == 1 )); then
      parts+=("1 link")
    elif (( link_total > 1 )); then
      parts+=("${link_total} links")
    fi

    if (( tool_installed > 0 )); then
      parts+=("${tool_total} tools (+${tool_installed} installed)")
    elif (( tool_total == 1 )); then
      parts+=("1 tool")
    elif (( tool_total > 1 )); then
      parts+=("${tool_total} tools")
    fi

    if (( post_total > 0 )); then
      parts+=("${post_total} post")
    fi

    if (( ${#missing_cmds[@]} > 0 )); then
      parts+=("missing: ${missing_cmds[*]}")
    fi

    if (( sec_fail )); then
      parts+=("failed")
    elif (( ${#parts[@]} == 0 )); then
      if (( sec_warn )); then
        parts+=("needs attention")
      else
        parts+=("ok")
      fi
    fi

    local summary="" p
    for p in "${parts[@]}"; do
      summary="${summary:+${summary} · }${p}"
    done

    t1="$(_install_ui_now_ms)"
    dur_ms=$(( t1 - t0 ))
    install_ui_record_section "$repo_label" "$s" "$status" "$summary" "$dur_ms"
    install_ui_section_commit "$s" "$status" "$summary" "$dur_ms"
  done

  install_ui_repo_end
  rm -f "$tmp_log"

  if (( owned )); then
    local sum_rc=0
    install_ui_render_summary || sum_rc=$?
    install_ui_cleanup
    return "$sum_rc"
  fi
  return 0
}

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
# old binary it left behind still passes `make check`. So with DOTFILES_FAILURES
# set to a file, every failure is also written there, and run_failures repeats
# them and returns non-zero. `make install` sets no such file: `run_install`
# records failures through lib/install_ui.sh, to the same end.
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
