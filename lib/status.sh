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
# Sets SG / SG_B / SG_OFF — all empty unless stdout is a WezTerm terminal, so
# the printf calls below interpolate them unconditionally and this file needs
# no branching. See lib/sgr.sh for why the guard has two halves.
# shellcheck source=./sgr.sh
source "$HERE_STATUS/sgr.sh"
# Sets TTY_* — color for the marks, and empty in a pipe. A DIFFERENT guard from
# sgr.sh's: green means green everywhere, so it needs a tty and nothing else,
# where SGR 6 means rapid blink off this setup and needs all three. See lib/tty.sh.
# shellcheck source=./tty.sh
source "$HERE_STATUS/tty.sh"

# The three marks, colored once here rather than at 25 call sites. Note the
# color resets with 39 (default foreground) rather than 0, so the Science
# Gothic carrier these sit INSIDE survives to the end of the line.
MARK_OK="${TTY_OK}✓${TTY_OFF}"
MARK_BAD="${TTY_BAD}✗${TTY_OFF}"
MARK_NA="${TTY_NA}·${TTY_OFF}"

# STATUS_DRIFT is the total, and is what callers outside this file read
# (ci.yml asserts on it after calling status_links alone). The two halves are
# tracked separately so the summary can name the half that actually drifted —
# it used to print both remediation lines for any drift at all, so a machine
# with one mismatched tool provider was told to re-run `make link` about links
# that were every one of them fine. A status command that misreports which
# thing is wrong is worse than no status command.
STATUS_DRIFT=0
STATUS_DRIFT_LINKS=0
STATUS_DRIFT_TOOLS=0
STATUS_DRIFT_STALE=0
STATUS_DRIFT_FONTS=0
STATUS_DRIFT_DNF=0

_drift_link()  { STATUS_DRIFT=$((STATUS_DRIFT + 1)); STATUS_DRIFT_LINKS=$((STATUS_DRIFT_LINKS + 1)); }
_drift_tool()  { STATUS_DRIFT=$((STATUS_DRIFT + 1)); STATUS_DRIFT_TOOLS=$((STATUS_DRIFT_TOOLS + 1)); }
_drift_stale() { STATUS_DRIFT=$((STATUS_DRIFT + 1)); STATUS_DRIFT_STALE=$((STATUS_DRIFT_STALE + 1)); }
_drift_font()  { STATUS_DRIFT=$((STATUS_DRIFT + 1)); STATUS_DRIFT_FONTS=$((STATUS_DRIFT_FONTS + 1)); }
_drift_dnf()   { STATUS_DRIFT=$((STATUS_DRIFT + 1)); STATUS_DRIFT_DNF=$((STATUS_DRIFT_DNF + 1)); }

# ── Provenance ───────────────────────────────────────────────────────────────
#
# Returns one of: pkg cargo uv mise mise-stale bun manual unknown
provider_of() {
  local cmd="$1"
  local path resolved

  path="$(command -v "$cmd" 2>/dev/null)" || { echo "absent"; return; }
  resolved="$(readlink -f "$path" 2>/dev/null || echo "$path")"

  # Ask the tool managers directly — authoritative, unlike path guessing.
  if command -v mise >/dev/null 2>&1; then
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
  if command -v uv >/dev/null 2>&1; then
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
    # Without this, [tui]'s `manual cargo` and `manual theme` sat in the drift
    # count permanently. Both are built by tui/deps.sh with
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
  local section src dest current="" target
  while IFS=$'\t' read -r section src dest; do
    [[ -z "$section" ]] && continue
    if [[ "$section" != "$current" ]]; then
      current="$section"; echo ""; printf "%s[%s] links%s\n" "$SG_B" "$section" "$SG_OFF"
    fi

    target="$MANIFEST_ROOT/$src"

    if [[ -L "$dest" ]]; then
      local actual; actual="$(readlink "$dest")"
      if [[ "$actual" == "$target" ]]; then
        printf "%s  $MARK_OK %-38s%s\n" "$SG" "${dest/#$HOME/\~}" "$SG_OFF"
      else
        printf "%s  $MARK_BAD %-38s points at %s%s\n" "$SG" "${dest/#$HOME/\~}" "${actual/#$HOME/\~}" "$SG_OFF"
        _drift_link
      fi
    elif [[ -e "$dest" ]]; then
      printf "%s  $MARK_BAD %-38s is a real file, not a link into this repo%s\n" "$SG" "${dest/#$HOME/\~}" "$SG_OFF"
      _drift_link
    else
      printf "%s  $MARK_NA %-38s not linked (run: make link)%s\n" "$SG" "${dest/#$HOME/\~}" "$SG_OFF"
      _drift_link
    fi
  done < <(manifest_lines link "$@")
}

# ── Tools ────────────────────────────────────────────────────────────────────
status_tools() {
  local section provider cmd pkg current="" actual want have shadows drift
  # rg and fd are declared in two sections; count each command once.
  local -A shadow_seen=() brew_seen=()
  while IFS=$'\t' read -r section provider cmd pkg; do
    [[ -z "$section" ]] && continue
    if [[ "$section" != "$current" ]]; then
      current="$section"; echo ""; printf "%s[%s] tools%s\n" "$SG_B" "$section" "$SG_OFF"
    fi

    actual="$(provider_of "$cmd")"

    if ! tool_applies_here "$cmd"; then
      printf "%s  $MARK_NA %-14s n/a — %s%s\n" "$SG" "$cmd" "$(tool_na_reason "$cmd")" "$SG_OFF"
    elif [[ "$actual" == "absent" ]]; then
      printf "%s  $MARK_NA %-14s not installed (declared %s)%s\n" "$SG" "$cmd" "$provider" "$SG_OFF"
      _drift_tool
    elif [[ "$actual" == "mise-stale" ]]; then
      IFS=$'\t' read -r want have <<<"$(_mise_pin_versions "$cmd")"
      printf "%s  $MARK_BAD %-14s pinned %s not installed (active: %s)%s\n" \
        "$SG" "$cmd" "${want:-?}" "${have:-none}" "$SG_OFF"
      _drift_stale
    # A mise tool that runs fine but is not the version mise.toml pins: the
    # global config still says "latest", or an older pin, or names the tool
    # under a backend the repo has moved off. Drift, because a pin that the
    # machines do not run is not tracking anything. Same bucket as a stale
    # pin, same remedy.
    elif [[ "$actual" == "mise" ]] && drift="$(mise_global_drift "$cmd" "$pkg")" \
         && [[ -n "$drift" ]]; then
      printf "%s  $MARK_BAD %-14s %s%s\n" "$SG" "$cmd" "$drift" "$SG_OFF"
      _drift_stale
    # The uv lane's equivalent: off the uv/tools.txt pin, or an environment
    # broken by a distro Python upgrade. Same bucket, same remedy (make install).
    elif [[ "$actual" == "uv" ]] && drift="$(uv_tool_drift "$cmd" "$pkg")" \
         && [[ -n "$drift" ]]; then
      printf "%s  $MARK_BAD %-14s %s%s\n" "$SG" "$cmd" "$drift" "$SG_OFF"
      _drift_stale
    elif provider_satisfies "$provider" "$actual"; then
      printf "%s  $MARK_OK %-14s %s%s\n" "$SG" "$cmd" "$actual" "$SG_OFF"
    else
      printf "%s  $MARK_BAD %-14s declared %-12s actual %-8s %s%s\n" \
        "$SG" "$cmd" "$provider" "$actual" "$(command -v "$cmd" | sed "s|^$HOME|~|")" "$SG_OFF"
      _drift_tool
      [[ "$actual" == "brew" ]] && brew_seen[$cmd]=1
    fi

    # Advice, not drift (tool-duplication.md, Q2): a shadowed copy is a hazard
    # on a machine that works, and counting it would make the common state red.
    if tool_applies_here "$cmd" && [[ "$actual" != "absent" ]]; then
      shadows="$(shadowed_copies "$cmd")"
      if [[ -n "$shadows" ]]; then
        printf "%s      also on PATH, shadowed: %s%s\n" "$SG" "$shadows" "$SG_OFF"
        shadow_seen[$cmd]=1
      fi
    fi
  done < <(manifest_lines tool "$@")
  STATUS_SHADOWED=${#shadow_seen[@]}
  STATUS_BREW=${#brew_seen[@]}
}

# ── Everything ───────────────────────────────────────────────────────────────
# ── dnf ──────────────────────────────────────────────────────────────────────
#
# Set by bash/deps.sh (ensure_dnf_parallel) and reported here as the EFFECTIVE
# value, as dnf itself resolves it, on any machine that has dnf.
status_dnf() {
  command -v dnf >/dev/null 2>&1 || return 0
  case " $* " in *" bash "*) ;; *) return 0 ;; esac
  local want="$DNF_MAX_PARALLEL_DOWNLOADS" have
  have="$(dnf_max_parallel_downloads)"
  echo ""
  printf "%s[dnf] config%s\n" "$SG_B" "$SG_OFF"
  if [[ "$have" == "$want" ]]; then
    printf "%s  $MARK_OK max_parallel_downloads=%s%s\n" "$SG" "$want" "$SG_OFF"
  else
    printf "%s  $MARK_BAD max_parallel_downloads=%s, want %s%s\n" "$SG" "${have:-?}" "$want" "$SG_OFF"
    _drift_dnf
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
#   provable    the font files exist where font_dirs points, and what wezterm
#               actually resolved the family to. These count as drift.
#   not         whether the binary APPLIES font_rules on the blink attribute at
#               draw time. Nothing can read that but an eye, so `theme show`
#               prints the carrier and this counts nothing for it.
#
# Belongs to [wezterm] rather than [tui] because the subject is wezterm's font
# lanes; `theme` is only the implementation that answers, the same way bash calls
# into the picker rather than carrying a second copy of "measure a font".
status_fonts() {
  # Scope exactly as status_links does, by asking the manifest rather than
  # inventing a second rule: no arguments means every section, so this runs on a
  # bare `make status` and is skipped by `make status bash`.
  local section _rest in_scope=0
  while IFS=$'\t' read -r section _rest; do
    [[ "$section" == wezterm ]] && { in_scope=1; break; }
  done < <(manifest_lines link "$@")
  [[ $in_scope -eq 1 ]] || return 0

  echo ""
  printf "%s[wezterm] fonts%s\n" "$SG_B" "$SG_OFF"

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
    printf "%s  $MARK_OK %-38s %s font file(s)%s\n" "$SG" "$shown" "$ttfs" "$SG_OFF"
  else
    printf "%s  $MARK_BAD %-38s no font files — run 'make install'%s\n" "$SG" "$shown" "$SG_OFF"
    _drift_font
  fi

  status_fonts_resolution "$dir"

  # `theme` belongs to [tui], which is a section a machine may legitimately not
  # have selected. Absent is reported, never counted: an opt-out is not drift.
  if command -v theme >/dev/null 2>&1; then
    theme show || _drift_font
  else
    printf "%s  $MARK_NA lanes not shown — the 'font' picker is not installed%s\n" "$SG" "$SG_OFF"
    echo "      It lives in [tui]. Add tui to ~/.config/dotfiles/sections, or"
    echo "      run 'make install tui'."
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
  local dir="$1"

  if ! command -v wezterm >/dev/null 2>&1; then
    printf "%s  $MARK_NA resolution not checked — wezterm is not installed here%s\n" "$SG" "$SG_OFF"
    return 0
  fi

  local out
  # Bare `ls-fonts`, which is what prints the rule list with each resolved file
  # path in a comment. There is no --rules flag -- the flags are --list-system,
  # --text, --codepoints and --rasterize-ascii -- and asking for one would make
  # this exit non-zero and report "said nothing" on every machine.
  out="$(wezterm ls-fonts 2>/dev/null)"
  if [[ -z "$out" ]]; then
    printf "%s  $MARK_NA resolution not checked — 'wezterm ls-fonts' said nothing%s\n" "$SG" "$SG_OFF"
    return 0
  fi

  if [[ "$out" != *"Science Gothic Mono"* ]]; then
    printf "%s  $MARK_BAD font_rules never mention Science Gothic Mono%s\n" "$SG" "$SG_OFF"
    echo "      wezterm is reading a config that is not this repo's. Check that"
    echo "      ~/.config/wezterm/wezterm.lua links here, then restart wezterm —"
    echo "      a running process does not pick up a pulled config."
    _drift_font
    return 0
  fi

  if [[ "$out" == *"$dir"* ]]; then
    printf "%s  $MARK_OK Science Gothic Mono resolves inside the linked font dir%s\n" "$SG" "$SG_OFF"
  else
    printf "%s  $MARK_BAD Science Gothic Mono resolves OUTSIDE the linked font dir%s\n" "$SG" "$SG_OFF"
    echo "      A system-installed copy is shadowing the one in this repo. Two"
    echo "      files claiming the same family resolve by first match and the"
    echo "      loser is silent. Remove the other copy — these fonts are meant"
    echo "      to be read via font_dirs, never installed into the font path."
    _drift_font
  fi
}

# Whether this clone or a plugin is behind what git-autofetch last fetched.
# Advice, never drift: a machine on yesterday's commit is still the machine
# its checkout describes. Only with [git-autofetch] in scope, because without
# the timer the remote-tracking refs are as old as your last manual fetch.
status_updates() {
  case " $* " in *" git-autofetch "*) ;; *) return 0 ;; esac
  local out
  out=$("$MANIFEST_ROOT/git-autofetch/git-autofetch" --report 2>/dev/null) || return 0
  echo ""
  printf "%s[updates]%s\n" "$SG_B" "$SG_OFF"
  if [[ -n "$out" ]]; then
    printf '  %s\n' "$out"
  else
    echo "  $MARK_OK up to date with what was last fetched"
  fi
}

status_all() {
  STATUS_DRIFT=0
  STATUS_DRIFT_LINKS=0
  STATUS_DRIFT_TOOLS=0
  STATUS_DRIFT_STALE=0
  STATUS_DRIFT_FONTS=0
  STATUS_DRIFT_DNF=0
  STATUS_SHADOWED=0
  STATUS_BREW=0
  echo ""
  printf "%ssync status — deps.conf vs. this machine%s\n" "$SG_B" "$SG_OFF"
  printf "%s===========================================%s\n" "$SG_B" "$SG_OFF"

  # The same scope `make install` and `make check` use (lib/run.sh): with no
  # arguments ~/.config/dotfiles/sections narrows it, and naming a section
  # still wins. Status was left out when that file arrived, so a section a
  # machine had opted out of kept counting as drift — a headless box reported
  # wezterm missing forever. An opt-out is not drift (see status_fonts).
  #
  # Skipped sections are NAMED rather than dropped silently. A section added to
  # deps.conf after the file was seeded is absent from it by accident, not by
  # choice, and this line is the only place that difference is visible.
  manifest_scope_into "$@" || return 0
  local -a scope=(${MANIFEST_SCOPE[@]+"${MANIFEST_SCOPE[@]}"})
  if (( $# == 0 )) && [[ -f "$DOTFILES_SECTIONS_FILE" ]]; then
    local s skipped=""
    while IFS= read -r s; do
      case " ${scope[*]} " in *" $s "*) ;; *) skipped="$skipped $s" ;; esac
    done < <(manifest_sections)
    if [[ -n "$skipped" ]]; then
      echo ""
      printf "%s  $MARK_NA not selected here:%s — %s%s\n" \
        "$SG" "$skipped" "${DOTFILES_SECTIONS_FILE/#$HOME/~}" "$SG_OFF"
      echo "      Opted out, so not counted. 'make status <name>' checks one anyway."
    fi
  fi

  status_links "${scope[@]}"
  status_tools "${scope[@]}"
  status_fonts "${scope[@]}"
  status_dnf "${scope[@]}"
  status_updates "${scope[@]}"
  STATUS_DRIFT=$(( STATUS_DRIFT_LINKS + STATUS_DRIFT_TOOLS + STATUS_DRIFT_STALE \
                   + STATUS_DRIFT_FONTS + STATUS_DRIFT_DNF ))

  echo ""
  printf "%s===========================================%s\n" "$SG_B" "$SG_OFF"
  if [[ $STATUS_DRIFT -eq 0 ]]; then
    printf "%sin sync%s\n" "$SG" "$SG_OFF"
  else
    printf "%s%s item(s) out of sync%s\n" "$SG" "$STATUS_DRIFT" "$SG_OFF"
    echo ""
    if [[ $STATUS_DRIFT_LINKS -gt 0 ]]; then
      echo "  $MARK_BAD links ($STATUS_DRIFT_LINKS) — run 'make link' to repoint them"
    fi
    if [[ $STATUS_DRIFT_STALE -gt 0 ]]; then
      echo "  $MARK_BAD pins ($STATUS_DRIFT_STALE) — this machine does not run the version mise.toml or uv/tools.txt pins."
      echo "             Run 'make install'. It moves each mise tool's global entry to the"
      echo "             pin and installs it, checked against mise.lock, and reinstalls each"
      echo "             uv tool at its pin, rebuilding an environment a Python upgrade broke."
    fi
    if [[ $STATUS_DRIFT_DNF -gt 0 ]]; then
      echo "  $MARK_BAD dnf ($STATUS_DRIFT_DNF) — max_parallel_downloads is not $DNF_MAX_PARALLEL_DOWNLOADS."
      echo "             Run 'make install bash'. It edits that one key and asks for sudo."
    fi
    if [[ $STATUS_DRIFT_FONTS -gt 0 ]]; then
      echo "  $MARK_BAD fonts ($STATUS_DRIFT_FONTS) — the font lanes cannot work as configured."
      echo "             Only the provable half is counted here: files present, and"
      echo "             what wezterm resolved. Whether the binary APPLIES the rule"
      echo "             is the carrier line above — that one is for your eyes."
    fi
    if [[ $STATUS_DRIFT_TOOLS -gt 0 ]]; then
      echo "  $MARK_BAD tools ($STATUS_DRIFT_TOOLS) — the manifest declares a provider that didn't install it."
      echo "             Either fix deps.conf to match reality, or uninstall and"
      echo "             re-run 'make install' to get the declared one."
      if [[ $STATUS_BREW -gt 0 ]]; then
        echo "             $STATUS_BREW of them come from linuxbrew, which is never 'pkg'."
        echo "             Remove linuxbrew FIRST, then run"
        echo "             'make install': it skips any tool already on PATH, so with"
        echo "             the brew copies present it would install nothing."
      fi
    fi
  fi
  # Printed whether or not anything drifted: it is advice, and an in-sync
  # machine is exactly where a shadowed copy goes unnoticed.
  if [[ $STATUS_SHADOWED -gt 0 ]]; then
    echo ""
    echo "  $MARK_NA shadowed ($STATUS_SHADOWED) — a second copy sits behind the active one on PATH."
    echo "             Not counted: the active copy is the one shown. The other is"
    echo "             usually older and unpinned. Removal per provider:"
    echo "             docs/decisions/tool-duplication.md"
  fi
  echo ""
  return $(( STATUS_DRIFT > 0 ? 1 : 0 ))
}
