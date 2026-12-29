#!/usr/bin/env bash
#####################################################################
# make media — record the demo clips.
#
#   make media                      every clip in tools/media/clips
#   make media CLIPS="tabs gdiff"   only those
#
# Each clip becomes <name>.mp4, <name>.gif and <name>.png (its last frame) in
# ~/.cache/dotfiles/media, or $MEDIA_DIR. Nothing is published: look at them,
# then run tools/media/publish.sh.
#
# It records real WezTerm, on a virtual screen (Xvfb). A recorder that redraws
# the terminal itself (asciinema's agg, vhs) has no tab bar, no pictures and
# none of the font lanes.
#
# These are public, so a recording must not depend on, show or change this
# machine: config, runtime and state go to a scratch directory (the repo's
# default theme, no keymap counts, no shell history) and the shell is
# tools/media/bashrc, which never reads ~/.bash_local or a plugin. Home, and the
# data and cache directories under it, are still this machine's: nvim's plugins
# and mise's tools live there.
#
# No clip uses this machine's gh login. A clip that sets INVENTED=1 gets
# github-tui's invented account: the gh from its plugin clone's shots/bin first on PATH,
# which answers from a file and never reaches GitHub, and the clones its setup
# makes as $GITHUB_DIR. So what is filmed is nobody's account, and no key in a
# clip can change a real repo.
#
# Xvfb is not in deps.conf: only a machine that records needs it, and a section
# there would install it on all of them.
#
# A clip is a file that defines clip(), from the helpers below. $SHELL_PANE is
# the pane it starts in. An optional setup() runs before recording starts, ROWS
# sets the window's height, and INVENTED=1 is the paragraph above.
#####################################################################
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${MEDIA_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/media}"
CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}"

# ─── What a clip is written with ─────────────────────────────────────────────

mux() { wezterm cli --no-auto-start "$@"; }

# tab <command...>: open a tab running it, and print its pane id.
tab() { mux spawn --window-id 0 --cwd "$ROOT" -- "$@"; }

show() { mux activate-pane --pane-id "$1"; }

# keys <pane> <text>: send it in one go. A control key is $'\r' and the like.
keys() { mux send-text --pane-id "$1" --no-paste -- "$2"; }

# type_in <pane> <text>: send it as a person would.
type_in() {
  local i
  for ((i = 0; i < ${#2}; i++)); do
    keys "$1" "${2:i:1}"
    sleep 0.03
  done
}

# run <pane> <command>: type it and press enter.
run() {
  type_in "$1" "$2"
  sleep 0.4
  keys "$1" $'\r'
}

# wait_for <pane> <text> [seconds]: until the pane shows it, or fail the clip.
# Use it before any key that acts, so a slow screen never gets a key that was
# meant for the next one.
wait_for() {
  local text end=$((SECONDS + ${3:-20}))
  while ((SECONDS < end)); do
    text="$(mux get-text --pane-id "$1" 2>/dev/null || true)"
    [[ "$text" == *"$2"* ]] && return 0
    sleep 0.2
  done
  echo "  timed out waiting for '$2'; the pane showed:" >&2
  printf '%s\n' "$text" | sed 's/^/    /' >&2
  return 1
}

# ─── One clip ────────────────────────────────────────────────────────────────

# Called in a subshell, so its processes, traps and environment end with it.
record() {
  local name="$1" display sock='' size i
  # Not local: the EXIT trap runs after this function's locals are gone.
  xv='' wz='' ff=''
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/media.XXXXXX")"

  # shellcheck disable=SC2329  # the trap calls it
  cleanup() {
    local p
    for p in $ff $wz $xv; do kill "$p" 2>/dev/null || true; done
    wait 2>/dev/null || true
    # nvim outlives its terminal, to write its state in here: wait for anything
    # still running with this recording's environment.
    for p in {1..50}; do
      grep -qsF "XDG_RUNTIME_DIR=$WORK/run" /proc/[0-9]*/environ || break
      sleep 0.2
    done
    rm -rf "$WORK"
  }
  trap cleanup EXIT
  trap 'exit 130' INT TERM

  ROWS=34 INVENTED=''
  # shellcheck source=/dev/null
  source "$HERE/clips/$name.sh"

  mkdir -p "$WORK"/{config/dotfiles,state,zoxide,github}
  mkdir -m 700 "$WORK/run"
  ln -s "$ROOT/nvim" "$WORK/config/nvim"
  ln -s "$ROOT/wezterm" "$WORK/config/wezterm"
  ln -s "$ROOT" "$WORK/github/dotfiles"
  [[ ! -d "$CONFIG/mise" ]] || ln -s "$CONFIG/mise" "$WORK/config/mise"
  # Here from the start, so wezterm watches it and `theme` repaints the window.
  : >"$WORK/config/dotfiles/theme.conf"

  # An empty gh config: nothing filmed is signed in as this machine's account.
  export GH_CONFIG_DIR="$WORK/gh" GITHUB_DIR="$WORK/github"
  unset GH_TOKEN GITHUB_TOKEN GH_HOST MEDIA_FIRST
  if [[ -n "$INVENTED" ]]; then
    local shots
    # The plugins file says where the clone is, and only this machine's has it.
    shots="$(source "$ROOT/lib/plugins.sh" && plugins_list | awk -F'\t' '$1 == "github-tui" { print $3 }')/shots"
    [[ -x "$shots/bin/gh" && -x "$shots/setup" ]] || {
      echo "  no github-tui clone with shots/: add the plugin (README.md, Plugins) and make install" >&2
      return 1
    }
    # Its clones in place of this repo's, and its gh ahead of the real one:
    # tools/media/bashrc puts MEDIA_FIRST first on the recorded shell's PATH.
    rm "$WORK/github/dotfiles"
    "$shots/setup"
    export MEDIA_FIRST="$shots/bin"
  fi
  # mise records which config files it trusts here; without it nvim's shim stops to ask.
  export MISE_STATE_DIR="${MISE_STATE_DIR:-$STATE/mise}"
  export XDG_CONFIG_HOME="$WORK/config" XDG_STATE_HOME="$WORK/state" XDG_RUNTIME_DIR="$WORK/run"
  export XDG_SESSION_TYPE=x11 _ZO_DATA_DIR="$WORK/zoxide"
  unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS XAUTHORITY \
    WEZTERM_PANE WEZTERM_UNIX_SOCKET TMUX NVIM CLAUDECODE CLAUDE_TAB_TTY AGY_TAB_TTY \
    PAGER GIT_PAGER LESS NO_COLOR

  # -displayfd takes the first free display and writes its number once it is up.
  Xvfb -displayfd 3 -screen 0 1920x1200x24 -nolisten tcp 3>"$WORK/display" >"$WORK/xvfb.log" 2>&1 &
  xv=$!
  for ((i = 0; i < 50; i++)); do [[ -s "$WORK/display" ]] && break; sleep 0.1; done
  display="$(cat "$WORK/display")"
  [[ -n "$display" ]] || { cat "$WORK/xvfb.log" >&2; return 1; }
  export DISPLAY=":$display"

  wezterm --config-file "$ROOT/wezterm/wezterm.lua" --config initial_cols=140 --config initial_rows="$ROWS" \
    start --always-new-process --class dotfiles-media --position 0,0 --cwd "$ROOT" \
    -- bash --rcfile "$HERE/bashrc" -i >"$WORK/wezterm.log" 2>&1 &
  wz=$!
  for ((i = 0; i < 100; i++)); do
    sock="$(compgen -G "$WORK/run/wezterm/gui-sock-*" || true)"
    [[ -n "$sock" ]] && break
    sleep 0.1
  done
  [[ -n "$sock" ]] || { cat "$WORK/wezterm.log" >&2; return 1; }
  export WEZTERM_UNIX_SOCKET="$sock"
  # Read by the clip files.
  # shellcheck disable=SC2034
  SHELL_PANE=0
  wait_for 0 '$'

  # No window manager here, so nothing focuses the window, and an unfocused one
  # has a hollow cursor and a different tab bar. Prints its size, too.
  size="$(python3 "$HERE/focus.py")"
  sleep 1

  if declare -F setup >/dev/null; then setup; fi

  ffmpeg -hide_banner -loglevel error -nostdin -f x11grab -draw_mouse 0 -framerate 30 \
    -video_size "$size" -i "$DISPLAY" -c:v libx264 -preset veryfast -crf 18 \
    -pix_fmt yuv420p -movflags +faststart -y "$WORK/clip.mp4" &
  ff=$!
  sleep 1
  clip
  sleep 1
  kill -INT "$ff"
  wait "$ff" 2>/dev/null || true
  ff=''

  # The palette comes from whole frames. stats_mode=diff counts only the pixels
  # that change, so text that holds still loses its color: orange came out white.
  ffmpeg -hide_banner -loglevel error -nostdin -i "$WORK/clip.mp4" -filter_complex \
    'fps=12,scale=1000:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle' \
    -y "$WORK/clip.gif"
  ffmpeg -hide_banner -loglevel error -nostdin -sseof -0.5 -i "$WORK/clip.mp4" -update 1 -y "$WORK/clip.png"

  for i in mp4 gif png; do mv "$WORK/clip.$i" "$OUT/$name.$i"; done
}

# ─── Every clip ──────────────────────────────────────────────────────────────

missing=()
for c in Xvfb ffmpeg wezterm python3 jq; do
  command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
if ((${#missing[@]})); then
  echo "make media needs: ${missing[*]}" >&2
  echo "  on Fedora: sudo dnf install xorg-x11-server-Xvfb, then make install wezterm bash" >&2
  exit 1
fi

clips=("$@")
if ((!$#)); then
  for f in "$HERE"/clips/*.sh; do clips+=("$(basename "$f" .sh)"); done
fi
for name in "${clips[@]}"; do
  [[ -f "$HERE/clips/$name.sh" ]] && continue
  echo "no clip '$name'. There is: $(cd "$HERE/clips" && printf '%s ' *.sh | sed 's/\.sh//g')" >&2
  exit 2
done

mkdir -p "$OUT"
failed=()
for name in "${clips[@]}"; do
  echo "● $name"
  # Not `record || ...`: that would turn off set -e inside it.
  set +e
  (set -e; record "$name")
  rc=$?
  set -e
  ((rc == 130)) && exit 130
  if ((rc)); then
    failed+=("$name")
  else
    (cd "$OUT" && du -h "$name".mp4 "$name".gif "$name".png | sed 's/^/  /')
  fi
done

echo
echo "in $OUT"
if ((${#failed[@]})); then
  echo "failed: ${failed[*]}" >&2
  exit 1
fi
