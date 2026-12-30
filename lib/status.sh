#!/usr/bin/env bash
# ─── Sync status: declared state vs. live machine ────────────────────────────
#
# `make check` answers one question — "does this command exist?" — and that turns
# out to be a weak question. It reports ok for a tool that's installed by a
# completely different provider than deps.conf declares, which means the manifest
# can drift into describing a machine you don't actually have. A fresh box built
# from a drifted manifest gets different software than the one you're sitting at.
#
# This is the stronger question, in two parts:
#
#   links     is ~/.bashrc a symlink into THIS repo, or something else?
#   tools     was this installed by the provider the manifest declares?
#
# Deliberately does NOT report "installed but not declared". Nothing here can
# tell a dotfiles dependency from a project-scoped tool, so that list is mostly
# noise — and suppressing the noise meant naming unrelated projects inside the
# file that defines every machine you own. This repo describes itself, nothing
# else. Ask `uv tool list` / `cargo install --list` directly on the rare
# occasions you want that inventory.
#
# Provenance is answered by asking each package manager rather than guessing from
# the path, because $HOME/.local/bin is genuinely ambiguous — a uv shim and a
# hand-dropped binary both live there.

HERE_STATUS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./manifest.sh
source "$HERE_STATUS/manifest.sh"
# For tool_applies_here: a tool that does not apply on this host is not drift.
# shellcheck source=./pkg.sh
source "$HERE_STATUS/pkg.sh"
# The rows, panels and command printing are `make install`'s, so the two commands
# read as one. It also sources sgr.sh and tty.sh, whose escapes are empty in a pipe.
# shellcheck source=./install_ui.sh
source "$HERE_STATUS/install_ui.sh"
# shellcheck source=./nvim_plugins.sh
source "$HERE_STATUS/nvim_plugins.sh"

MARK_OK="${TTY_OK}✓${TTY_OFF}"
MARK_BAD="${TTY_BAD}✗${TTY_OFF}"
MARK_WARN="${TTY_NA}⚠${TTY_OFF}"
MARK_NA="${TTY_NA}·${TTY_OFF}"

# ── Findings ─────────────────────────────────────────────────────────────────
#
# Every check reports through the functions below and prints nothing itself.
#
#   _st_line   one detail line, shown when a section is named or VERBOSE is set
#   _st_bad    ✗ drift: the machine is not what the manifest says. Counted in
#              STATUS_DRIFT, which is the exit code.
#   _st_warn   ⚠ worth acting on, but the machine matches its manifest. Not drift.
#   _st_note   · a fact with nothing to fix, or nothing this repo may suggest
#
# _st_bad and _st_warn take: label (what the row says, "1 off pin"), title, fix.
# A fix is prose and commands, one a line; a command is printed flush left so it
# copies cleanly. Findings that share a fix are printed together above it.
#
# Findings go to a file in DOTFILES_STATUS_DIR because each plugin is checked in
# its own process and they all end up in one set of panels.
STATUS_DRIFT=0
STATUS_LINES=()
STATUS_LABELS=()
declare -gA STATUS_LABEL_N=() STATUS_SEEN=() STATUS_TOOL=()
STATUS_SEC=""
STATUS_SEC_STATE=ok
STATUS_SHADOWED=()

_st_line() { STATUS_LINES+=("$1 $2"); }

# Put a problem on the current section's row.
_st_mark() {
  local state="$1" label="$2"
  [[ -n "${STATUS_LABEL_N[$label]:-}" ]] || STATUS_LABELS+=("$label")
  STATUS_LABEL_N[$label]=$(( ${STATUS_LABEL_N[$label]:-0} + 1 ))
  if [[ "$state" == fail ]]; then
    STATUS_SEC_STATE=fail
  elif [[ "$state" == warn && "$STATUS_SEC_STATE" != fail ]]; then
    STATUS_SEC_STATE=warn
  fi
}

# Record one finding for the panels. A tool declared in two sections (rg, bun)
# marks both rows and is recorded, and counted, once. Returns 1 for a repeat.
_st_record() {
  local kind="$1" title="$2" fix="${3:-}"
  [[ -z "${STATUS_SEEN[$kind|$title]:-}" ]] || return 1
  STATUS_SEEN[$kind|$title]=1
  [[ -n "${DOTFILES_STATUS_DIR:-}" ]] || return 0
  title="${title//[$'\t\n']/ }"
  fix="${fix//$'\t'/ }"
  printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "${DOTFILES_REPO_LABEL:-dotfiles}" \
    "${STATUS_SEC:--}" "$title" "${fix//$'\n'/$'\036'}" >>"$DOTFILES_STATUS_DIR/findings.tsv"
}

_st_bad() {
  _st_mark fail "$1"
  if _st_record fail "$2" "${3:-}"; then STATUS_DRIFT=$(( STATUS_DRIFT + 1 )); fi
}
_st_warn() { _st_mark warn "$1"; _st_record warn "$2" "${3:-}" || true; }
_st_note() { _st_record note "$1" || true; }

# The Makefile's section arguments are the core's sections only, so a plugin's
# section is reached by a bare `make install`.
_st_is_core() { [[ "$MANIFEST_ROOT" -ef "$HERE_STATUS/.." ]]; }
_st_install_cmd() {
  if _st_is_core; then echo "make install $STATUS_SEC"; else echo "make install"; fi
}

# ── Provenance ───────────────────────────────────────────────────────────────
#
# Returns one of: pkg cargo uv mise mise-stale bun manual unknown
provider_of() {
  local cmd="$1"
  local path resolved

  path="$(command -v "$cmd" 2>/dev/null)" || { echo "absent"; return; }
  resolved="$(readlink -f "$path" 2>/dev/null || echo "$path")"

  # Ask the tool managers directly — authoritative, unlike path guessing. Not
  # for /usr/bin: neither mise nor uv installs there, and two queries for each
  # of some thirty distro tools was a quarter of `make status`'s run time.
  if [[ "$resolved" != /usr/bin/* ]] && command -v mise >/dev/null 2>&1; then
    if mise which "$cmd" >/dev/null 2>&1; then echo "mise"; return; fi

    # A mise shim on PATH that `mise which` disowns is a *stale pin*, not a
    # foreign install. mise.toml names a version that was never installed
    # here, so the shim resolves to nothing mise will run — while `command -v`
    # still answers yes, which is why `make install` skips it (mise_install
    # short-circuits on exactly that). Distinguished because the remedy is
    # `mise install`; the old answer fell through to "manual" and sent you to
    # uninstall/reinstall a tool that was never manually installed.
    if [[ "$path" == */mise/shims/* ]]; then echo "mise-stale"; return; fi
  fi
  # Exact fields, not `grep "^${cmd}\b"`: \b matches between `git` and the `-`
  # of `git-filter-repo`, so any uv tool whose name merely starts with a
  # declared command claimed it — /usr/bin/git reported as uv. awk compares
  # literally, so a `+` or `.` in a command name is not a regex either.
  if [[ "$resolved" != /usr/bin/* ]] && command -v uv >/dev/null 2>&1; then
    if uv tool list 2>/dev/null \
         | awk -v c="$cmd" '$1 == c || $0 == "- " c { found = 1 } END { exit !found }'; then
      echo "uv"; return
    fi
    # A broken uv environment drops out of `uv tool list`, but its link still
    # points into uv's tool dir. It is uv's copy, broken, not a manual one:
    # answering "manual" here hid four broken tools on 2026-12-14.
    # uv_tool_drift says what is wrong with it.
    if [[ -n "$(_uv_tool_env "$cmd")" ]]; then echo "uv"; return; fi
  fi

  case "$resolved" in
    "$HOME"/.cargo/bin/*)  echo "cargo"; return ;;
    *"/mise/"*)            echo "mise";  return ;;
    # bun's own installer lands in ~/.bun — same category as zoxide's curl
    # installer or an extracted wezterm: outside any package manager.
    "$HOME"/.bun/*)        echo "manual"; return ;;
  esac

  # linuxbrew is never `pkg`: pkg is dnf. A Homebrew copy is its own provider,
  # `brew`, which no declaration accepts, because nothing in this repo installs
  # it. This used to answer `pkg` for any Cellar path, a macOS leftover, and on
  # a box with linuxbrew that made bat, eza, fd, fzf and zoxide -- present only
  # as Homebrew copies -- read `✓ pkg` over a toolchain deps.conf never named.
  # Matched on the path rather than on `command -v brew`, so a brew that has
  # left PATH still cannot launder its Cellar into `pkg`.
  case "$resolved" in
    /home/linuxbrew/*|*/Cellar/*) echo "brew"; return ;;
  esac

  # System package managers own it?
  if command -v rpm >/dev/null 2>&1 && rpm -qf "$resolved" >/dev/null 2>&1; then echo "pkg"; return; fi


  case "$resolved" in
    /usr/bin/*|/usr/local/bin/*) echo "pkg" ;;
    *) echo "manual" ;;
  esac
}

# Wanted and installed versions for a stale pin, tab-separated.
#
# `mise ls <tool>` marks the pinned-but-absent version "(missing)"; anything
# else it lists is on disk. Both halves are worth printing — "pinned 22.0.1,
# active 21.1.0" says what one `mise install` will do, where a bare ✗ doesn't.
_mise_pin_versions() {
  local cmd="$1" want="" have="" line ver
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    ver="$(printf '%s\n' "$line" | awk '{print $2}')"
    case "$line" in
      *"(missing)"*) want="${want:+$want,}$ver" ;;
      *)             have="${have:+$have,}$ver" ;;
    esac
  done < <(mise ls "$cmd" 2>/dev/null)
  printf '%s\t%s' "$want" "$have"
}

# Does the actual provider satisfy the declared spec? A `||` chain is satisfied
# by any member — `pkg||cargo` declares either as acceptable, so neither is drift.
provider_satisfies() {
  local spec="$1" actual="$2" p
  for p in ${spec//||/ }; do
    [[ "$p" == "$actual" ]] && return 0

    # `manual` is a WILDCARD, deliberately. It does not name a provider -- it
    # says "this repo cannot install this; an official installer or an extracted
    # build is an acceptable source." So any provenance satisfies it, which is
    # exactly what it was added for: declaring `manual` is what stops
    # `make status` flagging a correct state as drift.
    #
    # Without this, [theme]'s `manual cargo` and `manual theme` sat in the drift
    # count permanently. Both are built by theme/deps.sh with
    # `cargo install --path`, which lands them in ~/.cargo/bin, which
    # provider_of correctly reports as "cargo" -- a true answer the declaration
    # was never disagreeing with.
    #
    # This only applies to a tool that IS installed: an absent one is caught by
    # the `absent` branch in status_tools before provider_satisfies is reached.
    #
    # Except `brew`. A linuxbrew copy on a dnf machine is neither an
    # official installer nor an extracted build -- it is a second package
    # manager nothing here asked for -- and letting the wildcard absorb it is
    # how zoxide (`pkg||manual`) read ✓ while every sibling read ✗ brew.
    [[ "$p" == "manual" && "$actual" != "brew" ]] && return 0
  done
  return 1
}

# ── Shadowed copies ──────────────────────────────────────────────────────────
#
# The reporting half of docs/decisions/tool-duplication.md. A `||` chain is
# satisfied by any member, so a tool installed by two providers reads ✓ while
# PATH order alone decides which copy runs -- and the dormant one is typically
# older and unpinned, one PATH edit away from being live again.
#
# Prints the locations of every copy of <cmd> on PATH OTHER than the one that
# runs, comma-separated, or nothing. Copies are compared by resolved path, so
# usrmerge's /bin/gh -> /usr/bin/gh is one copy, not two.
#
# Labelled by location, not by provider_of: the point is "where is the other
# one", and provider_of on every path would cost an rpm query each.
_copy_label() {
  case "$1" in
    /home/linuxbrew/*|*/Cellar/*)  echo "linuxbrew" ;;
    */mise/shims/*|*/mise/installs/*) echo "mise" ;;
    *) local d="${1%/*}"; echo "${d/#$HOME/\~}" ;;
  esac
}

shadowed_copies() {
  local cmd="$1" active p r seen out=""
  active="$(command -v "$cmd" 2>/dev/null)" || return 0
  [[ "$active" == /* ]] || return 0          # a builtin or function, not a binary
  seen="$(readlink -f "$active" 2>/dev/null || echo "$active")"
  while IFS= read -r p; do
    r="$(readlink -f "$p" 2>/dev/null || echo "$p")"
    case $'\n'"$seen"$'\n' in *$'\n'"$r"$'\n'*) continue ;; esac
    seen+=$'\n'"$r"
    out+="${out:+, }$(_copy_label "$p")"
  done < <(type -ap "$cmd" 2>/dev/null)
  printf '%s' "$out"
}

# ── Links ────────────────────────────────────────────────────────────────────
status_links() {
  local section src dest target shown actual
  while IFS=$'\t' read -r section src dest; do
    [[ -z "$section" ]] && continue
    target="$MANIFEST_ROOT/$src"
    shown="${dest/#$HOME/\~}"

    if [[ -L "$dest" ]]; then
      actual="$(readlink "$dest")"
      if [[ "$actual" == "$target" ]]; then
        _st_line "$MARK_OK" "$shown"
        continue
      fi
      actual="points at ${actual/#$HOME/\~}"
    elif [[ -e "$dest" ]]; then
      actual="is a real file, not a link into this repo"
    else
      actual="is not linked"
    fi
    _st_line "$MARK_BAD" "$shown $actual"
    _st_bad "wrong link" "$shown $actual" "make link"
  done < <(manifest_lines link "$@")
}

# ── Tools ────────────────────────────────────────────────────────────────────

# mise_pin_bypassed <spec> <cmd> <pkg> <actual provider>
#
# "<running version><TAB><pin>" when a mise-FIRST chain is satisfied by a later
# member running another version, else nothing. mise first means a caller wants
# the pinned version, and mise_install stops at "the command exists", so nothing
# else ever says the pin is not in force: on 2026-12-14 one machine ran dnf's
# nvim 0.12.7 and the other mise's 0.12.4, both ✓.
#
# The same version from another provider is not worth a warning. `manual` is
# exempt: naming it in the chain accepts a self-updating official installer.
mise_pin_bypassed() {
  local spec="$1" cmd="$2" pkg="$3" actual="$4" pin have
  [[ "$spec" == mise || "$spec" == "mise||"* ]] || return 0
  case "$actual" in pkg|cargo|uv) ;; *) return 0 ;; esac
  pin="$(_mise_pin "$cmd" "$pkg")"
  [[ -n "$pin" ]] || return 0
  have="$(timeout 5 "$cmd" --version </dev/null 2>/dev/null || true)"
  [[ "$have" =~ [0-9]+\.[0-9]+(\.[0-9]+)* ]] || return 0
  have="${BASH_REMATCH[0]}"
  [[ "$have" == "${pin##*@}" ]] || printf '%s\t%s' "$have" "$pin"
}

# crate_source_drift <section> <cmd>
#
# For a binary this repo builds from its own tree (the crate called <cmd> in a
# folder of <section>/), the folder cargo built it from when that is some other folder, else nothing.
# A build from a separate clone runs whatever that clone had checked out, not
# the commit the submodule pins.
crate_source_drift() {
  local want from
  want="$(grep -lxF "name = \"$2\"" "$MANIFEST_ROOT/$1"/*/Cargo.toml 2>/dev/null | head -n 1)"
  [[ -n "$want" ]] && command -v cargo >/dev/null 2>&1 || return 0
  want="${want%/Cargo.toml}"
  from="$(cargo install --list 2>/dev/null \
    | awk -v c="$2" '/^[^ ]/ { src = $0 } $0 == "    " c { print src; exit }')"
  # "name v0.1.0 (/path):"; a crates.io install has no path.
  if [[ "$from" == *"("*"):" ]]; then
    from="${from#*\(}"; from="${from%\):}"
    [[ "$from" -ef "$want" ]] || echo "$from"
  elif [[ -n "$from" ]]; then
    echo "crates.io"
  fi
}

# Judge one tool line. Sets T_STATE (ok|warn|fail|na), T_LINE (detail text),
# T_LABEL, T_TITLE, T_FIX and T_SHADOWS.
_status_tool() {
  local section="$1" provider="$2" cmd="$3" pkg="$4" actual drift want have hook
  T_STATE=ok T_LINE="" T_LABEL="" T_TITLE="" T_FIX="" T_SHADOWS=""

  if ! tool_applies_here "$cmd"; then
    T_STATE=na
    printf -v T_LINE '%-14s n/a — %s' "$cmd" "$(tool_na_reason "$cmd")"
    return 0
  fi

  actual="$(provider_of "$cmd")"
  if [[ "$actual" == absent ]]; then
    T_STATE=fail T_LABEL=missing T_FIX="$(_st_install_cmd)"
    T_TITLE="$cmd: not installed (declared $provider)"
    hook="$MANIFEST_ROOT/$section/deps.sh"
    if [[ "$provider" == *manual* && -f "$hook" ]]; then
      T_FIX+=$'\n'"If it is still missing, see ${hook/#$HOME/\~}"
    fi
    printf -v T_LINE '%-14s not installed (declared %s)' "$cmd" "$provider"
    return 0
  fi

  T_SHADOWS="$(shadowed_copies "$cmd")"

  # Off a pin that `make install` converges. Four shapes, one remedy:
  # a mise shim whose version was never installed, a global mise entry that is
  # not the pin, a uv tool off its pin, or a uv environment that a distro Python
  # upgrade broke.
  drift=""
  case "$actual" in
    mise-stale)
      IFS=$'\t' read -r want have <<<"$(_mise_pin_versions "$cmd")"
      drift="pinned ${want:-?} not installed (active: ${have:-none})" ;;
    mise) drift="$(mise_global_drift "$cmd" "$pkg")" ;;
    uv)   drift="$(uv_tool_drift "$cmd" "$pkg")" ;;
  esac
  if [[ -n "$drift" ]]; then
    T_STATE=fail T_LABEL="off pin" T_TITLE="$cmd: $drift" T_FIX="$(_st_install_cmd)"
    [[ "$drift" == environment* ]] && T_LABEL=broken
    printf -v T_LINE '%-14s %s' "$cmd" "$drift"
    return 0
  fi

  if ! provider_satisfies "$provider" "$actual"; then
    have="$(command -v "$cmd")"
    T_STATE=fail T_LABEL="wrong provider"
    T_TITLE="$cmd: declared $provider, actual $actual (${have/#$HOME/\~})"
    if [[ "$actual" == brew ]]; then
      # Order matters: `make install` skips any tool already on PATH.
      T_FIX="Nothing here installs linuxbrew. Remove it first, then install the declared copy:"
    else
      T_FIX="Change deps.conf to match, or uninstall that copy and install the declared one:"
    fi
    T_FIX+=$'\n'"$(_st_install_cmd)"
    printf -v T_LINE '%-14s declared %s, actual %s %s' "$cmd" "$provider" "$actual" "${have/#$HOME/\~}"
    return 0
  fi

  drift="$(mise_pin_bypassed "$provider" "$cmd" "$pkg" "$actual")"
  if [[ -n "$drift" ]]; then
    IFS=$'\t' read -r have want <<<"$drift"
    T_STATE=warn T_LABEL="pin bypassed"
    T_TITLE="$cmd: $actual's $have runs, mise.toml pins ${want##*@}"
    T_FIX="To run the pinned version (or, to keep $have, bump the pin in mise.toml):"
    T_FIX+=$'\n'"mise use -g $want"
    printf -v T_LINE '%-14s %s %s, pinned %s' "$cmd" "$actual" "$have" "${want##*@}"
    return 0
  fi

  drift="$(crate_source_drift "$section" "$cmd")"
  if [[ -n "$drift" ]]; then
    T_STATE=warn T_LABEL="other source"
    T_TITLE="$cmd: built from ${drift/#$HOME/\~}, not this repo's $section/$cmd"
    T_FIX="$(_st_install_cmd)"
    printf -v T_LINE '%-14s %s, built from %s' "$cmd" "$actual" "${drift/#$HOME/\~}"
    return 0
  fi

  printf -v T_LINE '%-14s %s' "$cmd" "$actual"
}

status_tools() {
  local section provider cmd pkg key mark
  local T_STATE T_LINE T_LABEL T_TITLE T_FIX T_SHADOWS
  while IFS=$'\t' read -r section provider cmd pkg; do
    [[ -z "$section" ]] && continue

    # A tool in two sections is judged once; the answer is several queries.
    key="$provider|$cmd"
    if [[ -n "${STATUS_TOOL[$key]:-}" ]]; then
      IFS=$'\037' read -r T_STATE T_LINE T_LABEL T_TITLE T_SHADOWS <<<"${STATUS_TOOL[$key]}"
      T_FIX=""
    else
      _status_tool "$section" "$provider" "$cmd" "$pkg"
      STATUS_TOOL[$key]="$T_STATE"$'\037'"$T_LINE"$'\037'"$T_LABEL"$'\037'"$T_TITLE"$'\037'"$T_SHADOWS"
      [[ -n "$T_SHADOWS" ]] && STATUS_SHADOWED+=("$cmd ($T_SHADOWS)")
    fi

    case "$T_STATE" in
      fail) mark="$MARK_BAD";  _st_bad  "$T_LABEL" "$T_TITLE" "$T_FIX" ;;
      warn) mark="$MARK_WARN"; _st_warn "$T_LABEL" "$T_TITLE" "$T_FIX" ;;
      na)   mark="$MARK_NA" ;;
      *)    mark="$MARK_OK" ;;
    esac
    _st_line "$mark" "$T_LINE"

    # Advice, not drift (tool-duplication.md, Q2): a shadowed copy is a hazard
    # on a machine that works, and counting it would make the common state red.
    if [[ -n "$T_SHADOWS" ]]; then
      _st_mark note shadowed
      _st_line " " "  also on PATH, shadowed: $T_SHADOWS"
    fi
  done < <(manifest_lines tool "$@")
}

# ── systemd units ────────────────────────────────────────────────────────────
#
# A unit this repo links can fail on every run with nobody watching:
# git-autofetch did, for days, on a clone whose remote was gone. Asks only about
# units the manifest links, so someone else's failed service is not reported.
_status_failed_units() {
  [[ -n "${STATUS_UNITS_READ:-}" ]] && return 0
  STATUS_UNITS_READ=1
  STATUS_FAILED_UNITS=""
  command -v systemctl >/dev/null 2>&1 || return 0
  # No user manager (CI, a container, some ssh sessions) prints nothing here.
  STATUS_FAILED_UNITS="$(systemctl --user list-units --all --state=failed \
    --plain --no-legend --no-pager 2>/dev/null | awk '{ print $1 }')"
}

# The line that says why: the last one the unit's own processes logged that
# reads like an error, or else their last line. A closing count ("failed 1") is
# not a reason. _SYSTEMD_USER_UNIT leaves out systemd's own "Failed with result
# 'exit-code'", which is not one either.
_status_unit_reason() {
  journalctl --user "_SYSTEMD_USER_UNIT=$1" -n 50 -o cat --no-pager 2>/dev/null \
    | awk 'NF { last = $0 } tolower($0) ~ /fail|error|fatal|denied|not found/ && !/failed [0-9]+$/ { err = $0 }
           END { print substr(err != "" ? err : last, 1, 160) }'
}

status_units() {
  local section _src dest unit failed reason hit
  local dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  while IFS=$'\t' read -r section _src dest; do
    [[ "$dest" == "$dir"/*.service || "$dest" == "$dir"/*.timer ]] || continue
    _status_failed_units
    unit="${dest##*/}"
    while IFS= read -r failed; do
      [[ -n "$failed" ]] || continue
      hit=0
      if [[ "$failed" == "$unit" ]]; then
        hit=1
      elif [[ "$unit" == *@.* && "$failed" == "${unit%%@.*}@"*".${unit##*.}" ]]; then
        hit=1   # an instance of a linked template
      fi
      if (( hit )); then
        reason="$(_status_unit_reason "$failed")"
        _st_line "$MARK_BAD" "$failed failed"
        _st_bad "failed unit" "$failed failed${reason:+: $reason}" \
          "journalctl --user -u $failed -n 50"
      fi
    done <<<"$STATUS_FAILED_UNITS"
  done < <(manifest_lines link "$@")
}

# ── dnf ──────────────────────────────────────────────────────────────────────
#
# Set by bash/deps.sh (ensure_dnf_parallel) and reported here as the EFFECTIVE
# value, as dnf itself resolves it, on any machine that has dnf.
status_dnf() {
  command -v dnf >/dev/null 2>&1 || return 0
  local want="$DNF_MAX_PARALLEL_DOWNLOADS" have
  have="$(dnf_max_parallel_downloads)"
  if [[ "$have" == "$want" ]]; then
    _st_line "$MARK_OK" "max_parallel_downloads=$want"
  else
    _st_line "$MARK_BAD" "max_parallel_downloads=${have:-?}, want $want"
    _st_bad "dnf setting" "dnf: max_parallel_downloads is ${have:-?}, want $want" \
      "It edits that one key and asks for sudo:"$'\n'"$(_st_install_cmd)"
  fi
}

# ── Font lanes ───────────────────────────────────────────────────────────────
#
# The [wezterm] question the manifest cannot answer: the links can all be right
# and the lanes still render in the base font.
#
# This used to be a version floor -- wezterm/MIN_VERSION, a build stamp compared
# on every install. It inferred a render-time behavior from a number, which is
# not inferable, and it could not fail safe: every build at or above the floor
# passed untested, so the silent failure it existed to catch survived inside its
# own green tick.
#
# What is here instead splits the question at the line of what is knowable:
#
#   provable    the font files exist where font_dirs points, what wezterm
#               actually resolved the family to, and whether every lane names a
#               family this machine has. These count as drift.
#   not         whether the binary APPLIES font_rules on the blink attribute at
#               draw time. Nothing can read that but an eye, so `theme show`
#               prints the carrier (only in `make status wezterm` and VERBOSE=1,
#               where there is room for it) and this counts nothing for it.
#
# Belongs to [wezterm] rather than [theme] because the subject is wezterm's font
# lanes; `theme` is only the implementation that answers, the same way bash calls
# into the picker rather than carrying a second copy of "measure a font".
status_fonts() {
  local dir="${XDG_CONFIG_HOME:-$HOME/.config}/wezterm/fonts"
  local shown="${dir/#$HOME/\~}"

  # font_dirs reads this path, so an empty or absent directory is the whole
  # mechanism gone -- and a link can point at a directory that has nothing in
  # it, which status_links cannot see because the link itself is correct.
  local ttfs=0
  if [[ -d "$dir" ]]; then
    ttfs=$(find -L "$dir" -maxdepth 1 -name '*.ttf' 2>/dev/null | wc -l | tr -d ' ')
  fi
  if [[ "$ttfs" -gt 0 ]]; then
    _st_line "$MARK_OK" "$shown: $ttfs font file(s)"
  else
    _st_line "$MARK_BAD" "$shown: no font files"
    _st_bad "font problem" "$shown has no font files" "$(_st_install_cmd)"
  fi

  status_fonts_resolution "$dir"

  # `theme` belongs to [theme], which is a section a machine may legitimately not
  # have selected. Absent is reported, never counted: an opt-out is not drift.
  if ! command -v theme >/dev/null 2>&1; then
    _st_line "$MARK_NA" "font lanes not checked — \`theme\` is not installed (make install theme)"
  elif theme show >/dev/null 2>&1; then
    _st_line "$MARK_OK" "every font lane names a family this machine has"
  else
    _st_line "$MARK_BAD" "a font lane names a family this machine does not have"
    _st_bad "font problem" "a font lane names a family this machine does not have" \
      "See which with \`theme show\`. Repick it in \`theme\`, or fetch the default fonts:"$'\n'"$(_st_install_cmd)"
  fi
}

# What wezterm RESOLVED the carrier family to, which is the one failure a
# correct config still produces: two files claiming 'Science Gothic Mono'
# resolve by first match, and the loser is silently the wrong glyphs. That cost
# an afternoon once, and no amount of reading wezterm.lua would have shown it.
#
# Deliberately tolerant of ls-fonts' output FORMAT. It asks one question -- did
# the family resolve to a file under the linked directory -- by looking for that
# path anywhere in the output, rather than parsing columns that upstream is free
# to rearrange. A brittle parser here would fail closed on a machine that is
# fine, which is the failure mode this whole block exists to stop repeating.
status_fonts_resolution() {
  local dir="$1" out

  if ! command -v wezterm >/dev/null 2>&1; then
    _st_line "$MARK_NA" "font resolution not checked — wezterm is not installed here"
    return 0
  fi

  # Bare `ls-fonts`, which is what prints the rule list with each resolved file
  # path in a comment. There is no --rules flag -- the flags are --list-system,
  # --text, --codepoints and --rasterize-ascii -- and asking for one would make
  # this exit non-zero and report "said nothing" on every machine.
  #
  # Without WEZTERM_CONFIG_FILE, so wezterm looks its config up the way a fresh
  # start does. A wezterm started with --config-file exports that path to every
  # pane, and `ls-fonts` there would answer for that config: status run in a
  # pane of a mux server with a config of its own reported "never mention
  # Science Gothic Mono" on a machine that was fine. WEZTERM_CONFIG_DIR is
  # exported with it and goes with it; alone it changes nothing.
  #
  # The variable may instead be the owner's own choice of everyday config, and
  # nothing here can tell the two apart. So the config this skips is named in a
  # note: without it, a machine running other fonts would read as a plain pass.
  local other="${WEZTERM_CONFIG_FILE:-}"
  if [[ -n "$other" && ! "$other" -ef "${dir%/fonts}/wezterm.lua" ]]; then
    other="WEZTERM_CONFIG_FILE names another config here, and its fonts were not checked: ${other/#$HOME/\~}"
    _st_line "$MARK_NA" "$other"
    _st_note "$other"
  fi
  out="$(env -u WEZTERM_CONFIG_FILE -u WEZTERM_CONFIG_DIR wezterm ls-fonts 2>/dev/null)"
  if [[ -z "$out" ]]; then
    _st_line "$MARK_NA" "font resolution not checked — 'wezterm ls-fonts' said nothing"
  elif [[ "$out" != *"Science Gothic Mono"* ]]; then
    _st_line "$MARK_BAD" "font_rules never mention Science Gothic Mono"
    _st_bad "font problem" "wezterm: font_rules never mention Science Gothic Mono" \
      "wezterm is reading a config that is not this repo's. Link it, then restart wezterm:"$'\n'"make link"
  elif [[ "$out" == *"$dir"* ]]; then
    _st_line "$MARK_OK" "Science Gothic Mono resolves inside the linked font dir"
  else
    _st_line "$MARK_BAD" "Science Gothic Mono resolves OUTSIDE the linked font dir"
    _st_bad "font problem" "wezterm: Science Gothic Mono resolves outside the linked font dir" \
      "A system-installed copy shadows the one in this repo. Find it and remove it:"$'\n'"fc-list 'Science Gothic Mono' file"
  fi
}

# ── nvim plugins ─────────────────────────────────────────────────────────────
#
# Drift, unlike a clone that is behind: the lockfile in this checkout names a
# commit and the machine runs another. No plugins at all is not: `make link`
# installs none, and nvim fetches them at its first start.
status_nvim_plugins() {
  local pack out name off
  pack="$(nvim_plugins_dir)"
  if [[ ! -d "$pack" ]]; then
    _st_line "$MARK_NA" "plugins not installed yet — nvim fetches them when it first starts"
    return 0
  fi
  if ! out="$(nvim_plugins_off "$MANIFEST_ROOT/nvim/nvim-pack-lock.json" "$pack")"; then
    _st_line "$MARK_NA" "plugins not checked — needs jq and a readable nvim-pack-lock.json"
    return 0
  fi
  if [[ -z "$out" ]]; then
    _st_line "$MARK_OK" "every plugin is on the commit nvim-pack-lock.json pins"
    return 0
  fi
  while IFS=$'\t' read -r name off; do
    _st_line "$MARK_BAD" "$name $off"
    _st_bad "plugin off pin" "$name: $off" "make sync"
  done <<<"$out"
}

# ── Behind upstream ──────────────────────────────────────────────────────────
#
# Whether this clone or a plugin is behind what git-autofetch last fetched.
# Never drift: a machine on yesterday's commit is still the machine its checkout
# describes. Only with [git-autofetch] in scope, because without the timer the
# remote-tracking refs are as old as your last manual fetch.
status_updates() {
  local line n=0
  while IFS= read -r line; do
    # A clone's line; the nvim plugins line ends in a make command too.
    [[ "$line" == *" behind "*": make "* ]] || continue
    n=$(( n + 1 ))
    line="${line#⬇}"; line="${line#"${line%%[![:space:]]*}"}"
    _st_line "$MARK_WARN" "${line%%: make *}"
    _st_warn "clone behind" "${line%%: make *}" "make ${line#*: make }"
  done < <("$MANIFEST_ROOT/git-autofetch/git-autofetch" --report 2>/dev/null)
  (( n )) || _st_line "$MARK_OK" "clones are up to date with what was last fetched"
}

# ── The machine itself ───────────────────────────────────────────────────────
#
# Notes only, and only on a bare `make status`: nothing here is in the manifest.
# No command is suggested. One machine is change-controlled, and when to run dnf
# or reboot it is not this repo's call.

# Pending updates from dnf's cache: no network, so it is as fresh as the cache.
# Takes about a second, so status_all starts it first and reads it last.
_status_dnf_pending() {
  command -v dnf >/dev/null 2>&1 || return 0
  timeout 20 dnf -C -q check-update 2>/dev/null \
    | awk '/^Obsoleting/ { exit } NF == 3 { n++ } END { print n + 0 }'
}

status_machine() {
  local pending="$1" newest running broken=""

  [[ "$pending" =~ ^[1-9][0-9]*$ ]] && _st_note "$pending dnf update(s) pending"

  if command -v rpm >/dev/null 2>&1; then
    newest="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null \
      | grep '^[0-9]' | sort -V | tail -1)"
    running="$(uname -r)"
    # Only when the running kernel is one of rpm's: a container reports its
    # host's, and a custom kernel is older or newer than nothing here.
    if [[ -n "$newest" && "$newest" != "$running" ]] && rpm -q "kernel-core-$running" >/dev/null 2>&1; then
      _st_note "kernel $newest is installed, $running is running until a reboot"
    fi
  fi

  # Merged into ~/.bash_local on 2026-12-15. bashrc still reads it, so a machine
  # keeps its secrets until someone moves them; drop both once no machine has one.
  # The old file goes in a separate step, after a new shell has proved the move.
  if [[ -f "$HOME/.bash_password_commands" ]]; then
    # shellcheck disable=SC2088  # text for a person, not a path
    _st_warn "old secrets file" "~/.bash_password_commands is now part of ~/.bash_local" \
      "(umask 077; { echo; cat ~/.bash_password_commands; } >> ~/.bash_local) && chmod 600 ~/.bash_local"$'\036'"then, once a new shell works: rm ~/.bash_password_commands"
  fi

  broken="$(find "$HOME/.local/bin" -maxdepth 1 -xtype l -printf '%f\n' 2>/dev/null | sort | paste -sd' ')"
  [[ -n "$broken" ]] && _st_note "broken link(s) in ~/.local/bin: ${broken// /, }"
  return 0
}

# ── Running it ───────────────────────────────────────────────────────────────

# One findings directory per run. The Makefile creates it, so the core and every
# plugin land in one set of panels; a direct caller of status_all or
# `plugins_run status` gets its own (STATUS_UI_CREATED).
status_ui_init() {
  STATUS_UI_CREATED=0
  [[ -n "${DOTFILES_STATUS_DIR:-}" && -d "${DOTFILES_STATUS_DIR:-}" ]] && return 0
  DOTFILES_STATUS_DIR="$(mktemp -d)"
  export DOTFILES_STATUS_DIR
  STATUS_UI_CREATED=1
  : >"$DOTFILES_STATUS_DIR/findings.tsv"
  : >"$DOTFILES_STATUS_DIR/sections"
  _install_ui_now_ms >"$DOTFILES_STATUS_DIR/start_ms"
}

status_ui_cleanup() {
  [[ -n "${DOTFILES_STATUS_DIR:-}" && -f "$DOTFILES_STATUS_DIR/findings.tsv" ]] || return 0
  rm -rf "$DOTFILES_STATUS_DIR"
  unset DOTFILES_STATUS_DIR
}

_status_count() { printf '%d %s%s' "$1" "$2" "$( (( $1 == 1 )) || echo s)"; }

# Check one section and print its row, then its detail lines if asked for.
_status_section() {
  local s="$1" detail="$2" links tools summary="" label n
  STATUS_SEC="$s" STATUS_SEC_STATE=ok
  STATUS_LINES=() STATUS_LABELS=() STATUS_LABEL_N=()

  links=$(manifest_lines link "$s" | wc -l)
  tools=$(manifest_lines tool "$s" | wc -l)
  (( links )) && summary="$(_status_count "$links" link)"
  (( tools )) && summary+="${summary:+ · }$(_status_count "$tools" tool)"

  status_links "$s"
  status_tools "$s"
  status_units "$s"
  if _st_is_core; then
    case "$s" in
      bash)          status_dnf ;;
      nvim)          status_nvim_plugins ;;
      wezterm)       status_fonts ;;
      git-autofetch) status_updates ;;
    esac
  fi

  for label in ${STATUS_LABELS[@]+"${STATUS_LABELS[@]}"}; do
    n="${STATUS_LABEL_N[$label]}"
    summary+="${summary:+ · }$n $label"
  done
  if [[ -z "$summary" ]]; then
    summary="nothing to check"
    STATUS_SEC_STATE=none
  fi

  install_ui_print_section_row "$s" "$STATUS_SEC_STATE" "$summary" ""
  printf '%s\n' "$STATUS_SEC_STATE" >>"$DOTFILES_STATUS_DIR/sections"

  if (( detail )); then
    (( ${#STATUS_LINES[@]} )) && printf '      %s\n' "${STATUS_LINES[@]}"
    # Straight to this stdout, because the carrier prints only on a terminal.
    if [[ "$s" == wezterm ]] && _st_is_core && command -v theme >/dev/null 2>&1; then
      theme show || true
    fi
  fi
  STATUS_SEC=""
}

# Check this manifest's sections. Non-zero when anything drifted.
#
# Naming a section, or VERBOSE=1, also prints every link and tool under its row.
status_all() {
  STATUS_DRIFT=0 STATUS_SHADOWED=() STATUS_SEEN=() STATUS_TOOL=()

  # The same scope `make install` and `make check` use (lib/run.sh): with no
  # arguments ~/.config/dotfiles/sections narrows it, and naming a section
  # still wins. An opt-out is not drift.
  manifest_scope_into "$@" || return 0
  local -a scope=(${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"})

  # The install UI's layout in a pipe too: its escapes are already empty there.
  # shellcheck disable=SC2034  # read by install_ui_banner and the row printer
  local INSTALL_UI_PLAIN=0
  status_ui_init
  local owned="$STATUS_UI_CREATED" detail=0 whole_machine=0 dnf_pid="" s
  (( $# )) || [[ -n "${VERBOSE:-}" ]] && detail=1
  (( $# == 0 )) && _st_is_core && whole_machine=1

  if (( whole_machine )); then
    _status_dnf_pending >"$DOTFILES_STATUS_DIR/dnf_pending" &
    dnf_pid=$!
  fi

  install_ui_banner status
  install_ui_repo_header "${DOTFILES_REPO_LABEL:-dotfiles}" "$MANIFEST_ROOT"
  for s in "${scope[@]}"; do
    _status_section "$s" "$detail"
  done

  # Skipped sections are NAMED rather than dropped silently. A section added to
  # deps.conf after the file was seeded is absent from it by accident, not by
  # choice, and this line is the only place that difference is visible.
  if (( $# == 0 )) && [[ -f "$DOTFILES_SECTIONS_FILE" ]]; then
    local skipped=""
    while IFS= read -r s; do
      case " ${scope[*]} " in *" $s "*) ;; *) skipped+="${skipped:+, }$s" ;; esac
    done < <(manifest_sections)
    [[ -n "$skipped" ]] && _st_note "not selected here: $skipped (${DOTFILES_SECTIONS_FILE/#$HOME/\~})"
  fi

  # An in-sync machine is exactly where a shadowed copy goes unnoticed.
  if (( ${#STATUS_SHADOWED[@]} )); then
    local list
    list="$(printf '%s, ' "${STATUS_SHADOWED[@]}")"
    _st_note "second copies hidden behind the one that runs: ${list%, } — removal: docs/decisions/tool-duplication.md"
  fi

  if (( whole_machine )); then
    wait "$dnf_pid" 2>/dev/null || true
    status_machine "$(cat "$DOTFILES_STATUS_DIR/dnf_pending")"
  fi

  if (( owned )); then
    status_render || true
    status_ui_cleanup
  fi
  return $(( STATUS_DRIFT > 0 ? 1 : 0 ))
}

# One panel: findings of a kind, those that share a fix together above it.
_status_panel() {
  local want="$1" kind repo sec title fix key
  local -a order=()
  local -A heads=() fixes=()
  while IFS=$'\t' read -r kind repo sec title fix; do
    [[ "$kind" == "$want" ]] || continue
    key="$repo|$fix"
    [[ -n "${heads[$key]:-}" ]] || order+=("$key")
    heads[$key]+="$(printf '%s[%s/%s]%s %s' "$TTY_ACCENT" "$repo" "$sec" "$TTY_OFF" "$title")"$'\n'
    fixes[$key]="$fix"
  done <"$DOTFILES_STATUS_DIR/findings.tsv"
  for key in ${order[@]+"${order[@]}"}; do
    printf '\n%s' "${heads[$key]}"
    _install_ui_print_body "${fixes[$key]//$'\036'/$'\n'}"
  done
}

# The panels and the footer, for everything recorded since status_ui_init.
# Returns 1 when anything drifted.
status_render() {
  local f="$DOTFILES_STATUS_DIR/findings.tsv" total ok fails warns notes elapsed
  total=$(wc -l <"$DOTFILES_STATUS_DIR/sections")
  (( total )) || return 0
  ok=$(grep -cxE 'ok|none' "$DOTFILES_STATUS_DIR/sections" || true)
  fails=$(grep -c $'^fail\t' "$f" || true)
  warns=$(grep -c $'^warn\t' "$f" || true)
  notes=$(grep -c $'^note\t' "$f" || true)

  if (( fails )); then
    _install_ui_rule "✗ Failures ($fails)" "$TTY_BAD"
    _status_panel fail
  fi
  if (( warns )); then
    _install_ui_rule "⚠ Action needed ($warns)" "$TTY_NA"
    _status_panel warn
  fi
  if (( notes )); then
    _install_ui_rule "· Notes ($notes)" ""
    awk -F'\t' -v d="$TTY_DIM" -v n="$TTY_NORM" '$1 == "note" { print "  " d $4 n }' "$f"
  fi

  elapsed="$(_install_ui_fmt_dur "$(( $(_install_ui_now_ms) - $(cat "$DOTFILES_STATUS_DIR/start_ms") ))")"
  printf '\n%s' "$TTY_BOLD"
  if (( fails )); then
    printf '%s✗ %d/%d sections in sync%s' "$TTY_BAD" "$ok" "$total" "$TTY_OFF"
  elif (( warns )); then
    printf '%s✓ In sync%s' "$TTY_OK" "$TTY_OFF"
  else
    printf '%s✓ All %d/%d sections in sync%s' "$TTY_OK" "$ok" "$total" "$TTY_OFF"
  fi
  printf '%s' "$TTY_NORM"
  (( fails )) && printf ' · %s%s%s' "$TTY_BAD" "$(_status_count "$fails" failure)" "$TTY_OFF"
  (( warns )) && printf ' · %s%d need attention%s' "$TTY_NA" "$warns" "$TTY_OFF"
  printf '  %s(%s)%s\n' "$TTY_DIM" "$elapsed" "$TTY_NORM"
  printf '%s  every link and tool: make status <section>, or VERBOSE=1 make status%s\n\n' "$TTY_DIM" "$TTY_NORM"
  (( fails == 0 ))
}
