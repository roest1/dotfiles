#!/usr/bin/env bash
# ─── Install results state, output classifier & final summary panels ─────────
#
# Shared by `make install` (core + plugins) and standalone `plugins_run install`.
#
# Responsibilities:
#   1. Persistent log: writes every step's full, uncollapsed stdout+stderr to
#      `${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/install.log`.
#   2. Run state (`DOTFILES_RUN_DIR`): collects per-section results, changes,
#      unresolved warnings (⚠️), and failures (non-zero exit OR ❌ output)
#      across core and every plugin subshell.
#   3. Classifier: inspects step logs so failures never collapse silently into
#      a green check (even when a hook prints ❌ and exits 0), while dropping
#      transient ⚠️ warnings once their subject tool is present.
#   4. Final summary panels: renders Failures (with last ~20 lines of output),
#      Changes applied, and Action needed (with unboxed, single-line commands
#      highlighted via `bat` when installed and color is enabled) at the very
#      end so nothing important scrolls off-screen.
#
# Non-TTY / CI / pipes / VERBOSE=1:
#   Streams full step output as it runs (preserving full CI failure context)
#   and appends plain-text final panels with zero ANSI escapes.

HERE_INSTALL_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./sgr.sh
source "$HERE_INSTALL_UI/sgr.sh"
# shellcheck source=./tty.sh
source "$HERE_INSTALL_UI/tty.sh"

# ─── Timing & formatting helpers ─────────────────────────────────────────────

_install_ui_now_ms() {
  date +%s%3N 2>/dev/null || echo "$(( $(date +%s) * 1000 ))"
}

_install_ui_fmt_dur() {
  local ms="${1:-0}"
  if (( ms < 100 )); then
    printf '0.1s'
  else
    awk -v m="$ms" 'BEGIN { printf "%.1fs", m / 1000 }'
  fi
}

_install_ui_tilde() {
  local s="$1"
  printf '%s' "${s//"$HOME"/\~}"
}

# Terminal width from /dev/tty, never `[ -t 1 ]`: callers invoke this inside
# `$(...)`, where fd 1 is the capture pipe rather than the terminal.
_install_ui_cols() {
  local size cols=76
  if size="$({ stty size </dev/tty; } 2>/dev/null)"; then
    cols="${size##* }"
  fi
  case "$cols" in
    *[!0-9]*|'') cols=76 ;;
  esac
  (( cols < 40 )) && cols=40
  (( cols > 100 )) && cols=100
  printf '%s' "$cols"
}

_install_ui_rule() {
  local title="$1" color="${2:-}"
  local cols prefix pad_len pad="" i
  cols="$(_install_ui_cols)"
  prefix="─── ${title} "
  pad_len=$(( cols - ${#prefix} ))
  (( pad_len < 3 )) && pad_len=3
  for (( i = 0; i < pad_len; i++ )); do
    pad+="─"
  done
  printf '\n%s%s%s%s%s%s\n' "$TTY_BOLD" "$color" "$prefix" "$pad" "$TTY_OFF" "$TTY_NORM"
}

_install_ui_next_seq() {
  local seq_file="$DOTFILES_RUN_DIR/seq"
  local n=0
  [[ -f "$seq_file" ]] && read -r n <"$seq_file" || true
  n=$(( n + 1 ))
  printf '%d\n' "$n" >"$seq_file"
  printf '%04d' "$n"
}

# ─── Initialization & cleanup ────────────────────────────────────────────────

# Initialize run state and persistent log if not already inherited from a
# parent caller (such as `Makefile`'s `install` target).
# Sets INSTALL_UI_OWNED=1 (and tracks owning PID without exporting it) when
# this shell created DOTFILES_RUN_DIR, and sets INSTALL_UI_CREATED=1 on the
# call that created it so re-entering `install_ui_init` from `run_install` in
# the same shell never clears ownership or leaks the temp directory.
install_ui_init() {
  INSTALL_UI_CREATED=0
  if [[ "${INSTALL_UI_OWNER_PID:-}" != "$$" ]]; then
    INSTALL_UI_OWNED=0
  fi

  # Plain/streaming mode when not on a terminal, on a dumb terminal, or when
  # VERBOSE=1 is requested. Full step output streams live; final panels still
  # print at the bottom.
  if [ ! -t 1 ] || [ "${TERM:-dumb}" = "dumb" ] || [ -n "${VERBOSE:-}" ]; then
    INSTALL_UI_PLAIN=1
  else
    INSTALL_UI_PLAIN=0
  fi
  export INSTALL_UI_PLAIN

  if [[ -z "${DOTFILES_RUN_DIR:-}" || ! -d "${DOTFILES_RUN_DIR:-}" ]]; then
    DOTFILES_RUN_DIR="$(mktemp -d)"
    export DOTFILES_RUN_DIR
    INSTALL_UI_OWNED=1
    INSTALL_UI_OWNER_PID="$$"
    # shellcheck disable=SC2034  # read by callers in lib/run.sh and lib/plugins.sh
    INSTALL_UI_CREATED=1
    mkdir -p \
      "$DOTFILES_RUN_DIR/warnings" \
      "$DOTFILES_RUN_DIR/failures" \
      "$DOTFILES_RUN_DIR/link_state"
    : >"$DOTFILES_RUN_DIR/sections.tsv"
    : >"$DOTFILES_RUN_DIR/changes.tsv"
    printf '0\n' >"$DOTFILES_RUN_DIR/seq"
    _install_ui_now_ms >"$DOTFILES_RUN_DIR/start_ms"
  fi

  if [[ -z "${DOTFILES_INSTALL_LOG:-}" ]]; then
    local default_log="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/install.log"
    if mkdir -p "$(dirname "$default_log")" 2>/dev/null && : >"$default_log" 2>/dev/null; then
      DOTFILES_INSTALL_LOG="$default_log"
    else
      DOTFILES_INSTALL_LOG="$DOTFILES_RUN_DIR/install.log"
      : >"$DOTFILES_INSTALL_LOG"
    fi
    export DOTFILES_INSTALL_LOG
    printf '=== make install started %s ===\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" >>"$DOTFILES_INSTALL_LOG"
  fi
}

install_ui_cleanup() {
  if [[ "${INSTALL_UI_OWNED:-0}" == 1 && -n "${DOTFILES_RUN_DIR:-}" && -d "$DOTFILES_RUN_DIR" ]]; then
    rm -rf "$DOTFILES_RUN_DIR"
  fi
}

# ─── Headers & section rows ──────────────────────────────────────────────────

install_ui_banner() {
  [[ "${DOTFILES_BANNER_SHOWN:-0}" == 1 ]] && return 0
  export DOTFILES_BANNER_SHOWN=1
  if [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]]; then
    printf '\n=== dotfiles — install ===\n'
  else
    printf '\n%s%sdotfiles — install%s%s\n' "$SG_B" "$TTY_ACCENT" "$TTY_OFF" "$SG_OFF"
  fi
}

install_ui_repo_header() {
  local label="$1" path="${2:-}"
  local disp_path=""
  [[ -n "$path" ]] && disp_path=" ($(_install_ui_tilde "$path"))"

  printf '\n=== %s%s ===\n' "$label" "$disp_path" >>"$DOTFILES_INSTALL_LOG"

  if [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]]; then
    printf '\n═══ %s%s ═══\n' "$label" "$disp_path"
  else
    printf '\n%s%s%s%s%s%s%s\n' \
      "$TTY_BOLD" "$TTY_INFO" "$label" "$TTY_OFF" "$TTY_NORM" \
      "${TTY_DIM}${disp_path}${TTY_NORM}" ""
  fi
}

install_ui_print_section_row() {
  local section="$1" status="$2" summary="$3" dur_ms="$4"
  local sym color name_pre name_post dur
  dur="$(_install_ui_fmt_dur "$dur_ms")"

  case "$status" in
    fail)    sym="✗"; color="$TTY_BAD";  name_pre="$TTY_BOLD"; name_post="$TTY_NORM" ;;
    warn)    sym="⚠"; color="$TTY_NA";   name_pre="$TTY_BOLD"; name_post="$TTY_NORM" ;;
    changed) sym="✦"; color="$TTY_INFO"; name_pre="$TTY_BOLD"; name_post="$TTY_NORM" ;;
    *)       sym="✓"; color="$TTY_OK";   name_pre="";          name_post="" ;;
  esac

  if [[ "${INSTALL_UI_PLAIN:-0}" == 1 ]]; then
    printf '  [%s] %s %s (%s)\n' "$section" "$sym" "$summary" "$dur"
  else
    local detail_color=""
    case "$status" in
      fail)    detail_color="$TTY_BAD" ;;
      warn)    detail_color="$TTY_NA" ;;
      changed) detail_color="$TTY_INFO" ;;
      *)       detail_color="$TTY_DIM" ;;
    esac
    printf '  %s%s%s %s%-15s%s %s%s%s%s  %s%s%s\n' \
      "$color" "$sym" "$TTY_OFF" \
      "$name_pre" "$section" "$name_post" \
      "$detail_color" "$summary" "$TTY_OFF" "$TTY_NORM" \
      "$TTY_DIM" "$dur" "$TTY_NORM"
  fi
}

# ─── State recorders ─────────────────────────────────────────────────────────

install_ui_record_section() {
  local repo="$1" section="$2" status="$3" summary="$4" dur_ms="$5"
  # Sanitize tabs/newlines from summary
  summary="${summary//$'\t'/ }"
  summary="${summary//$'\n'/ }"
  printf '%s\t%s\t%s\t%s\t%s\n' "$repo" "$section" "$status" "$summary" "$dur_ms" \
    >>"$DOTFILES_RUN_DIR/sections.tsv"
}

install_ui_record_change() {
  local repo="$1" section="$2" msg="$3"
  msg="$(_install_ui_tilde "$msg")"
  msg="${msg//$'\t'/ }"
  msg="${msg//$'\n'/ }"
  printf '%s\t%s\t%s\n' "$repo" "$section" "$msg" >>"$DOTFILES_RUN_DIR/changes.tsv"
}

install_ui_record_warning() {
  local repo="$1" section="$2" title="$3" body="${4:-}"
  local seq
  seq="$(_install_ui_next_seq)"
  printf '%s\n' "$repo" >"$DOTFILES_RUN_DIR/warnings/${seq}.repo"
  printf '%s\n' "$section" >"$DOTFILES_RUN_DIR/warnings/${seq}.section"
  printf '%s\n' "$title" >"$DOTFILES_RUN_DIR/warnings/${seq}.title"
  printf '%s' "$body" >"$DOTFILES_RUN_DIR/warnings/${seq}.body"
}

install_ui_record_failure() {
  local repo="$1" section="$2" title="$3" tail_text="${4:-}" body="${5:-}"
  local seq
  seq="$(_install_ui_next_seq)"
  printf '%s\n' "$repo" >"$DOTFILES_RUN_DIR/failures/${seq}.repo"
  printf '%s\n' "$section" >"$DOTFILES_RUN_DIR/failures/${seq}.section"
  printf '%s\n' "$title" >"$DOTFILES_RUN_DIR/failures/${seq}.title"
  printf '%s' "$tail_text" >"$DOTFILES_RUN_DIR/failures/${seq}.tail"
  printf '%s' "$body" >"$DOTFILES_RUN_DIR/failures/${seq}.body"
}

# Check whether this section already recorded a warning or failure mentioning a tool.
install_ui_section_has_notice() {
  local repo="$1" section="$2" needle="$3"
  local dir f r s t b
  for dir in "$DOTFILES_RUN_DIR/warnings" "$DOTFILES_RUN_DIR/failures"; do
    for f in "$dir"/*.title; do
      [[ -f "$f" ]] || continue
      r="$(cat "${f%.title}.repo")"
      s="$(cat "${f%.title}.section")"
      [[ "$r" == "$repo" && "$s" == "$section" ]] || continue
      t="$(cat "$f")"
      b="$(cat "${f%.title}.body" 2>/dev/null || true)"
      if [[ "$t" == *"$needle"* || "$b" == *"$needle"* ]]; then
        return 0
      fi
    done
  done
  return 1
}

# ─── Output classifier ───────────────────────────────────────────────────────

# True if a trimmed line starts with a known status marker or header.
_install_ui_is_marker() {
  local t="$1"
  case "$t" in
    ✅*|⚠️*|⚠*|❌*|➡️*|➡*|⬆️*|⬆*|↷*|↩︎*|↩*|🔗*|\[*\]|---*|===*) return 0 ;;
  esac
  return 1
}

# True if a trimmed line is a runnable shell command rather than prose.
_install_ui_is_cmd() {
  local line="$1"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [[ -n "$line" ]] || return 1
  [[ "$line" == \#* ]] && return 1
  case "$line" in
    curl\ *|gdbus\ *|sudo\ *|agy\ *|agy|make\ *|git\ *|dnf\ *|uv\ *|mise\ *|\
    cargo\ *|rustup\ *|bun\ *|nvim\ *|rm\ *|ln\ *|mkdir\ *|rpm2cpio\ *|\
    claude|claude\ *|systemctl\ *|journalctl\ *|gh\ *|bash\ *|sh\ *|\
    export\ *|source\ *|./*|~/*)
      return 0 ;;
  esac
  return 1
}

# True when $1 is an English stop-word or shell builtin that shouldn't be
# treated as a tool name for `command -v` resolved-warning checks.
_install_ui_is_stopword() {
  case "$1" in
    ""|the|a|an|no|not|could|cannot|failed|missing|unable|skipped|set|test|\
    file|time|type|id|date|true|false|in|on|to|for|of|with|by|at|from|this|\
    that|it|there|here|some|all|any|none|only|both|each|every|new|old|one|\
    two|plugin|submodule|warning|error|note|dnf|post|link|install|check)
      return 0 ;;
  esac
  return 1
}

# Strip ANSI CSI escapes and carriage-return overwrites from one line.
_install_ui_clean_line() {
  local s="$1"
  # Keep the last segment after any carriage return
  if [[ "$s" == *$'\r'* ]]; then
    s="${s##*$'\r'}"
  fi
  # Strip CSI escapes (\033[...X)
  if [[ "$s" == *$'\033'* ]]; then
    s="$(printf '%s' "$s" | sed $'s/\033\\[[0-9;?]*[a-zA-Z]//g')"
  fi
  printf '%s' "$s"
}

# Classify a completed step's captured output file.
#
# Sets caller-visible flags:
#   INSTALL_STEP_HAD_FAIL   (0 or 1)
#   INSTALL_STEP_HAD_WARN   (0 or 1)
#   INSTALL_STEP_HAD_CHANGE (0 or 1)
#
# Usage: install_ui_classify_output <repo> <section> <step_label> <exit_code> <log_file>
# shellcheck disable=SC2034  # sets INSTALL_STEP_HAD_* for callers in lib/run.sh
install_ui_classify_output() {
  local repo="$1" section="$2" step_label="$3" exit_code="$4" log_file="$5"

  INSTALL_STEP_HAD_FAIL=0
  INSTALL_STEP_HAD_WARN=0
  INSTALL_STEP_HAD_CHANGE=0

  local -a raw_lines=()
  local -a trim_lines=()
  local -a ok_idx=()
  local -a ok_word=()
  local raw clean trimmed

  if [[ -f "$log_file" ]]; then
    while IFS= read -r raw || [[ -n "$raw" ]]; do
      clean="$(_install_ui_clean_line "$raw")"
      raw_lines+=("$clean")
      trimmed="${clean#"${clean%%[![:space:]]*}"}"
      trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
      trim_lines+=("$trimmed")
    done <"$log_file"
  fi

  local total="${#raw_lines[@]}"
  local tail_text=""
  if (( total > 0 )); then
    tail_text="$(tail -n 20 "$log_file" 2>/dev/null || true)"
  fi

  # First pass: index ✅ lines and detect changes.
  local i t rest fw
  for (( i = 0; i < total; i++ )); do
    t="${trim_lines[i]}"
    case "$t" in
      ✅*)
        rest="${t#✅}"
        rest="${rest#"${rest%%[![:space:]]*}"}"
        fw="${rest%%[[:space:]:,]*}"
        ok_idx+=("$i")
        ok_word+=("$fw")
        ;;
      linked\ *|relinked\ *|backed\ up\ *|pruned\ *)
        install_ui_record_change "$repo" "$section" "$t"
        INSTALL_STEP_HAD_CHANGE=1
        ;;
      🔗*)
        rest="${t#🔗}"
        rest="${rest#"${rest%%[![:space:]]*}"}"
        install_ui_record_change "$repo" "$section" "$rest"
        INSTALL_STEP_HAD_CHANGE=1
        ;;
      ⬆️*|⬆*)
        rest="${t#⬆️}"
        rest="${rest#⬆}"
        rest="${rest#"${rest%%[![:space:]]*}"}"
        install_ui_record_change "$repo" "$section" "upgraded $rest"
        INSTALL_STEP_HAD_CHANGE=1
        ;;
    esac
  done

  # Second pass: capture ❌ (failures, never dropped) and ⚠️ (warnings,
  # filtered for resolved problems below).
  local found_err=0
  local -a warn_idx=()
  local -a warn_title=()
  local -a warn_body=()

  i=0
  while (( i < total )); do
    t="${trim_lines[i]}"

    if [[ "$t" == ❌* ]]; then
      local title body="" j next_t
      title="${t#❌}"
      title="${title#"${title%%[![:space:]]*}"}"
      j=$(( i + 1 ))
      while (( j < total )); do
        next_t="${trim_lines[j]}"
        if [[ -z "$next_t" ]]; then
          # Allow a single blank line if followed by an indented (4+ space) continuation
          if (( j + 1 < total )) && [[ "${raw_lines[j+1]}" == "    "* ]] && ! _install_ui_is_marker "${trim_lines[j+1]}"; then
            body+=$'\n'
            j=$(( j + 1 ))
            continue
          fi
          break
        fi
        _install_ui_is_marker "$next_t" && break
        body+="$next_t"$'\n'
        j=$(( j + 1 ))
      done
      install_ui_record_failure "$repo" "$section" "$title" "$tail_text" "$body"
      INSTALL_STEP_HAD_FAIL=1
      found_err=1
      i=$j
      continue
    fi

    if [[ "$t" == ⚠️* || "$t" == ⚠* ]]; then
      local wtitle wbody="" j next_t
      wtitle="${t#⚠️}"
      wtitle="${wtitle#⚠}"
      wtitle="${wtitle#"${wtitle%%[![:space:]]*}"}"
      j=$(( i + 1 ))
      while (( j < total )); do
        next_t="${trim_lines[j]}"
        if [[ -z "$next_t" ]]; then
          if (( j + 1 < total )) && [[ "${raw_lines[j+1]}" == "    "* ]] && ! _install_ui_is_marker "${trim_lines[j+1]}"; then
            wbody+=$'\n'
            j=$(( j + 1 ))
            continue
          fi
          break
        fi
        _install_ui_is_marker "$next_t" && break
        wbody+="$next_t"$'\n'
        j=$(( j + 1 ))
      done
      warn_idx+=("$i")
      warn_title+=("$wtitle")
      warn_body+=("$wbody")
      i=$j
      continue
    fi

    i=$(( i + 1 ))
  done

  # Non-zero exit without an explicit ❌ still records a failure with tail output.
  if (( exit_code != 0 && found_err == 0 )); then
    install_ui_record_failure "$repo" "$section" "$step_label failed (exit $exit_code)" "$tail_text" ""
    INSTALL_STEP_HAD_FAIL=1
  fi

  # Evaluate pending warnings and drop any that were resolved by the end of the step.
  local wi w_line w_t w_b resolved k pkg_name subj
  for (( wi = 0; wi < ${#warn_idx[@]}; wi++ )); do
    w_line="${warn_idx[wi]}"
    w_t="${warn_title[wi]}"
    w_b="${warn_body[wi]}"
    resolved=0

    # 1. Transient `dnf install <pkg> failed` (lib/pkg.sh:180): drop if a later
    #    attempt in the same step succeeded (✅) or the package's command exists.
    if [[ "$w_t" =~ ^dnf\ install\ ([^[:space:]]+)\ failed ]]; then
      pkg_name="${BASH_REMATCH[1]}"
      if command -v "$pkg_name" >/dev/null 2>&1; then
        resolved=1
      else
        for (( k = 0; k < ${#ok_idx[@]}; k++ )); do
          if (( ok_idx[k] > w_line )); then
            resolved=1
            break
          fi
        done
      fi
    fi

    # 2. "Missing / not found" warning about a specific tool (e.g.
    #    `cargo not found — installing rustup...` in lib/pkg.sh:208): drop if
    #    that tool is present now. Deliberately scoped to absence warnings so a
    #    provenance warning about an ALREADY-present tool (like uv/deps.sh's
    #    `⚠️ uv 0.12.9 — not from Astral's installer`) is never dropped.
    if (( resolved == 0 )); then
      subj="${w_t%%[[:space:]:,]*}"
      if ! _install_ui_is_stopword "$subj"; then
        if [[ "$w_t" == *"not found"* || "$w_t" == *"not installed"* ]] \
           && command -v "$subj" >/dev/null 2>&1; then
          resolved=1
        else
          for (( k = 0; k < ${#ok_idx[@]}; k++ )); do
            if (( ok_idx[k] > w_line )) && [[ "${ok_word[k]}" == "$subj" ]]; then
              resolved=1
              break
            fi
          done
        fi
      fi
    fi

    if (( resolved == 0 )); then
      install_ui_record_warning "$repo" "$section" "$w_t" "$w_b"
      INSTALL_STEP_HAD_WARN=1
    fi
  done
}

# ─── Final summary panels ────────────────────────────────────────────────────

# Print one runnable command unboxed on a single unbroken line.
# Uses `bat --theme=ansi` when installed and color is enabled; otherwise plain
# text. `--theme=ansi` skips bat's OSC 11 terminal-color probe (which stalls
# ~1s and prints stray codes on terminals that do not answer) and follows the
# terminal's own ANSI palette.
_install_ui_print_cmd() {
  local cmd="$1"
  if [[ -n "$TTY_OK" ]] && command -v bat >/dev/null 2>&1; then
    printf '%s\n' "$cmd" | bat --language=bash --style=plain --theme=ansi --color=always --paging=never --wrap=never
  else
    printf '%s\n' "$cmd"
  fi
}

# True when $tail_text contains at least one non-empty line not already shown
# by $title or $body — avoids duplicating a short ❌ block under "last output".
_install_ui_tail_adds_info() {
  local title="$1" body="$2" tail_text="$3"
  local line clean trimmed norm
  while IFS= read -r line; do
    clean="$(_install_ui_clean_line "$line")"
    trimmed="${clean#"${clean%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    [[ -n "$trimmed" ]] || continue
    norm="$trimmed"
    if [[ "$norm" == ❌* ]]; then
      norm="${norm#❌}"
      norm="${norm#"${norm%%[![:space:]]*}"}"
    fi
    [[ "$norm" == "$title" ]] && continue
    if [[ -n "$body" ]] && grep -qxF "$norm" <<<"$body"; then
      continue
    fi
    return 0
  done <<<"$tail_text"
  return 1
}

# Render body lines: prose indented cleanly, runnable commands flush-left and unboxed.
_install_ui_print_body() {
  local body="$1"
  local line
  while IFS= read -r line; do
    if [[ -z "$line" ]]; then
      continue
    fi
    if _install_ui_is_cmd "$line"; then
      _install_ui_print_cmd "$line"
    else
      printf '  %s%s%s\n' "$TTY_DIM" "$line" "$TTY_NORM"
    fi
  done <<<"$body"
}

# Render the pinned final panels and return 1 if any failures occurred, 0 otherwise.
install_ui_render_summary() {
  local fail_count=0 warn_count=0 change_count=0
  local f

  for f in "$DOTFILES_RUN_DIR/failures"/*.title; do
    [[ -f "$f" ]] && fail_count=$(( fail_count + 1 ))
  done
  for f in "$DOTFILES_RUN_DIR/warnings"/*.title; do
    [[ -f "$f" ]] && warn_count=$(( warn_count + 1 ))
  done
  if [[ -s "$DOTFILES_RUN_DIR/changes.tsv" ]]; then
    change_count="$(wc -l <"$DOTFILES_RUN_DIR/changes.tsv" | tr -d ' ')"
  fi

  # 1. Failures panel (with last ~20 lines of output + unboxed remedy commands)
  if (( fail_count > 0 )); then
    _install_ui_rule "✗ Failures ($fail_count)" "$TTY_BAD"
    local repo sec title body tail_text line
    for f in "$DOTFILES_RUN_DIR/failures"/*.title; do
      [[ -f "$f" ]] || continue
      repo="$(cat "${f%.title}.repo")"
      sec="$(cat "${f%.title}.section")"
      title="$(cat "$f")"
      body="$(cat "${f%.title}.body" 2>/dev/null || true)"
      tail_text="$(cat "${f%.title}.tail" 2>/dev/null || true)"

      printf '\n%s[%s/%s]%s %s%s%s\n' \
        "$TTY_ACCENT" "$repo" "$sec" "$TTY_OFF" \
        "$TTY_BAD" "$title" "$TTY_OFF"

      if [[ -n "$body" ]]; then
        _install_ui_print_body "$body"
      fi

      if [[ -n "$tail_text" ]] && _install_ui_tail_adds_info "$title" "$body" "$tail_text"; then
        printf '  %s--- last output ---%s\n' "$TTY_DIM" "$TTY_NORM"
        while IFS= read -r line; do
          printf '  %s%s%s\n' "$TTY_DIM" "$line" "$TTY_NORM"
        done <<<"$tail_text"
      fi
    done
  fi

  # 2. Changes applied panel
  if (( change_count > 0 )); then
    _install_ui_rule "✦ Changes applied ($change_count)" "$TTY_INFO"
    local c_repo c_sec c_msg
    while IFS=$'\t' read -r c_repo c_sec c_msg; do
      [[ -n "$c_msg" ]] || continue
      printf '  %s[%s/%s]%s %s\n' "$TTY_ACCENT" "$c_repo" "$c_sec" "$TTY_OFF" "$c_msg"
    done <"$DOTFILES_RUN_DIR/changes.tsv"
  fi

  # 3. Action needed panel (unboxed single-line commands for clean copy-paste)
  if (( warn_count > 0 )); then
    _install_ui_rule "⚠ Action needed ($warn_count)" "$TTY_NA"
    local repo sec title body
    for f in "$DOTFILES_RUN_DIR/warnings"/*.title; do
      [[ -f "$f" ]] || continue
      repo="$(cat "${f%.title}.repo")"
      sec="$(cat "${f%.title}.section")"
      title="$(cat "$f")"
      body="$(cat "${f%.title}.body" 2>/dev/null || true)"

      printf '\n%s[%s/%s]%s %s\n' \
        "$TTY_ACCENT" "$repo" "$sec" "$TTY_OFF" "$title"
      if [[ -n "$body" ]]; then
        _install_ui_print_body "$body"
      fi
    done
  fi

  # 4. All clean panel
  local total_sec=0 ok_sec=0 s_sec s_st
  while IFS=$'\t' read -r _ s_sec s_st _ _; do
    [[ -n "$s_sec" ]] || continue
    total_sec=$(( total_sec + 1 ))
    [[ "$s_st" == ok || "$s_st" == changed ]] && ok_sec=$(( ok_sec + 1 ))
  done <"$DOTFILES_RUN_DIR/sections.tsv"

  if (( fail_count == 0 && warn_count == 0 && change_count == 0 )); then
    _install_ui_rule "✓ Everything is already in sync" "$TTY_OK"
    printf '  %sAll %d section(s) linked, verified, and up to date.%s\n' \
      "$TTY_DIM" "$total_sec" "$TTY_NORM"
  fi

  # 5. Unified footer
  local start_ms now_ms elapsed
  start_ms="$(cat "$DOTFILES_RUN_DIR/start_ms" 2>/dev/null || _install_ui_now_ms)"
  now_ms="$(_install_ui_now_ms)"
  elapsed="$(_install_ui_fmt_dur "$(( now_ms - start_ms ))")"

  printf '\n'
  if (( fail_count > 0 )); then
    printf '%s%s✗ Finished with %d failure(s)%s%s' \
      "$TTY_BOLD" "$TTY_BAD" "$fail_count" "$TTY_OFF" "$TTY_NORM"
  elif (( warn_count > 0 )); then
    printf '%s%s✓ Installed%s%s · %s%d item(s) need attention above%s' \
      "$TTY_BOLD" "$TTY_OK" "$TTY_OFF" "$TTY_NORM" \
      "$TTY_NA" "$warn_count" "$TTY_OFF"
  else
    printf '%s%s✓ All %d/%d sections ready%s%s' \
      "$TTY_BOLD" "$TTY_OK" "$ok_sec" "$total_sec" "$TTY_OFF" "$TTY_NORM"
  fi
  printf '  %s(%s)%s\n' "$TTY_DIM" "$elapsed" "$TTY_NORM"
  printf '%s  log: %s%s\n' "$TTY_DIM" "$(_install_ui_tilde "$DOTFILES_INSTALL_LOG")" "$TTY_NORM"
  printf '%s  Restart your shell or run: reload  ·  details: make status%s\n\n' "$TTY_DIM" "$TTY_NORM"

  (( fail_count > 0 )) && return 1
  return 0
}
