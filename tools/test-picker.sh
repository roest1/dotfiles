#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for lib/picker.sh, on a PTY ───────────────────────────────────────
#
# Types keys at the real `make config`, `make install` and bootstrap.sh, and
# reads back the last frame and the files. The repo under test is a scratch copy
# of the engine with a three-section deps.conf, and $HOME is scratch, so no
# section of the real one runs. No network.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1" "got:  $2"$'\n'"want: $3"; fi; }
# has <name> <text> <string>, with runs of spaces in the text read as one
has() { local t; t="$(tr -s ' ' <<<"$2")"; if [[ "$t" == *"$3"* ]]; then ok "$1"; else fail "$1" "$2"; fi; }
hasnt() { if [[ "$2" != *"$3"* ]]; then ok "$1"; else fail "$1" "$2"; fi; }

unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME DOTFILES_SECTIONS_FILE DOTFILES_PLUGINS_FILE \
  DOTFILES_PLUGIN_HOME DOTFILES_FIRST_INSTALL DOTFILES_DIR DOTFILES_TARGET NO_COLOR VERBOSE MANIFEST_FILE \
  DOTFILES_RUN_DIR DOTFILES_BANNER_SHOWN MAKEFLAGS MFLAGS MAKELEVEL
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# ── A repo with the real engine and small sections ───────────────────────────
REPO="$TMP/repo"
mkdir -p "$REPO/conf"
cp -r "$ROOT/Makefile" "$ROOT/install.sh" "$ROOT/bootstrap.sh" "$ROOT/lib" "$REPO/"
echo x >"$REPO/conf/rc"
cat >"$REPO/deps.conf" <<'CONF'
#####################################################################
# [alpha] — the first thing, which runs
# over two lines. And a second sentence.
#####################################################################
[alpha]
link  conf/rc  ~/.alpha
tool  manual  bash

# [beta] — the second thing.
[beta]
link  conf/rc  ~/.beta
tool  manual  no-such-tool-b

[gamma]
link  conf/rc  ~/.gamma
CONF
git -C "$REPO" init -q -b main
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm one

# A plugin to clone, by path.
PLUG="$TMP/src/extras"
mkdir -p "$PLUG"
printf '# [one] — plugin thing one.\n[one]\n\n# [two] — plugin thing two.\n[two]\n' >"$PLUG/deps.conf"
git -C "$PLUG" init -q -b main
git -C "$PLUG" add -A
git -C "$PLUG" -c user.name=t -c user.email=t@example.com commit -qm one

# ── press [-c cols] [-r rows] [-e VAR=x]... <keys> <command>...
#
# Runs the command on a PTY and types the keys, space-separated names, each after
# the screen has been quiet for a moment. Leaves:
#   SCREEN  the last whole frame, as plain text, or "" when no screen opened
#   OUT     what is on the normal screen, as plain text
#   RC      the exit status        TTYOK  1 when the terminal was handed back
# A key is a name below, text:... to type, resize:COLSxROWS, after:TEXT to wait for
# that text, or kill.
cat >"$TMP/press.py" <<'PY'
import fcntl, os, pty, re, select, signal, struct, subprocess, sys, termios, time

out_dir, cols, rows, keys = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4].split()
cmd = sys.argv[5:]
NAMES = {"up": b"\x1b[A", "down": b"\x1b[B", "space": b" ", "enter": b"\r", "esc": b"\x1b",
         "ctrl-c": b"\x03", "bs": b"\x7f", "end": b"\x1b[F", "pgdn": b"\x1b[6~", "wait": b""}
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
before = termios.tcgetattr(slave)

def child():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

# Under a shell that outlives the command, as at a prompt. A terminal whose first
# process is gone is cut off, and then nothing can set its modes back.
cmd = ["bash", "-c", 'trap : INT TERM; "$@"; rc=$?; sleep 0.5; exit $rc', "_"] + cmd
p = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, preexec_fn=child)
buf = bytearray()

def drain(quiet, limit):
    """Read until nothing has come for `quiet` seconds. False once it is over."""
    end = time.monotonic() + limit
    while time.monotonic() < end:
        if not select.select([master], [], [], quiet)[0]:
            return p.poll() is None
        try:
            chunk = os.read(master, 65536)
        except OSError:
            return False
        if not chunk:
            return False
        buf.extend(chunk)
    return True

def wait_screen():
    end = time.monotonic() + 15
    while b"\x1b[?1049h" not in buf and time.monotonic() < end:
        if p.poll() is not None:
            return
        drain(0.1, 0.3)

if keys:
    wait_screen()
for k in keys:
    drain(0.25, 2)
    if k.startswith("after:"):  # until the program has said this
        end = time.monotonic() + 30
        while k[6:].encode() not in buf and time.monotonic() < end and drain(0.1, 0.3):
            pass
        continue
    if k.startswith("resize:"):
        c, r = k[7:].split("x")
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", int(r), int(c), 0, 0))
        drain(0.9, 1.5)
        continue
    if k == "kill":  # as a closed session or `kill` does, to the picker's shell
        fg = os.tcgetpgrp(master)
        os.killpg(fg, signal.SIGTERM)
        continue
    data = k[5:].encode() if k.startswith("text:") else NAMES[k]
    if data:
        os.write(master, data)
end = time.monotonic() + 30
while p.poll() is None and time.monotonic() < end:
    drain(0.1, 0.5)
timed_out = p.poll() is None
if timed_out:
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
drain(0.1, 0.3)
after = termios.tcgetattr(slave)

text = buf.decode("utf-8", "replace").replace("\r\n", "\n")
sgr = re.compile(r"\x1b\[[0-9;?<>]*[A-Za-z]|\x1b[>=]")
apps = re.findall(r"\x1b\[\?1049h(.*?)\x1b\[\?1049l", text, re.S)
frames = apps[-1].split("\x1b[H")[1:] if apps else []
last = [f for f in frames if "\x1b[K" in f]
raw = last[-1] if last else ""
normal = re.sub(r"\x1b\[\?1049h.*?\x1b\[\?1049l", "", text, flags=re.S)

def balanced(on, off):
    return text.rfind(on) <= text.rfind(off)

good = (before[:4] == after[:4] and before[6] == after[6] and balanced("\x1b[?1049h", "\x1b[?1049l")
        and balanced("\x1b[?25l", "\x1b[?25h") and balanced("\x1b[?7l", "\x1b[?7h"))
open(f"{out_dir}/raw", "w").write(raw)
open(f"{out_dir}/screen", "w").write(sgr.sub("", raw))
open(f"{out_dir}/out", "w").write(sgr.sub("", normal))
open(f"{out_dir}/ok", "w").write("1" if good else "0")
open(f"{out_dir}/opened", "w").write(str(len(apps)))
sys.exit(124 if timed_out else (128 - p.returncode if p.returncode < 0 else p.returncode))
PY
press() {
  local cols=90 rows=30 env=()
  while [[ "$1" == -? ]]; do
    case "$1" in -c) cols="$2" ;; -r) rows="$2" ;; -e) env+=("$2") ;; esac
    shift 2
  done
  local keys="$1"; shift
  RC=0
  env TERM=xterm-256color LC_ALL=C.UTF-8 HOME="$H" ${env[@]+"${env[@]}"} \
    python3 "$TMP/press.py" "$TMP" "$cols" "$rows" "$keys" "$@" || RC=$?
  SCREEN="$(<"$TMP/screen")" OUT="$(<"$TMP/out")" TTYOK="$(<"$TMP/ok")" OPENED="$(<"$TMP/opened")"
}
new_home() { H="$(mktemp -d "$TMP/home.XXXX")"; D="$H/.config/dotfiles"; }
mk() { printf '%s\n' make --no-print-directory -C "$REPO" "$@"; }
own() { grep -v '^##' "$1" | grep -v '^$' | paste -sd'|'; }
state() { (cd "$H" && find . -path ./.local -prune -o \( -type f -o -type l \) -print0 | sort -z | xargs -0r sha256sum 2>/dev/null); }
CONFIG=(make --no-print-directory -C "$REPO" config)
INSTALL=(make --no-print-directory -C "$REPO" install)
LINK=(make --no-print-directory -C "$REPO" link)

# ── A first install asks, before anything is there ───────────────────────────
new_home
press "down space enter" "${INSTALL[@]}"
has "a first install asks" "$SCREEN" "what should this machine get?"
has "the description runs to the end of its sentence" "$SCREEN" "[ X ] alpha The first thing, which runs over two lines"
hasnt "and no further" "$SCREEN" "And a second"
has "the box is empty after space" "$SCREEN" "[ ] beta"
has "the panel says what would install it" "$SCREEN" "own installer no-such-tool-b"
is "the answer is saved" "$(own "$D/sections")" "*|alpha|# beta|gamma"
is "only what was chosen is installed" "$(cd "$H" && echo .alpha .beta* .gamma)" ".alpha .beta* .gamma"
is "the terminal is handed back" "$TTYOK" 1
has "it says what the machine gets, and nothing else" "$OUT" "This machine gets alpha, gamma. Change it"
is "stopping short of nothing, make succeeds" "$RC" 0

before="$(state)"
press "" "${INSTALL[@]}"
is "a second install asks nothing" "$OPENED" 0
is "and changes no file" "$(state)" "$before"

# ── Esc and Ctrl-C stop everything ───────────────────────────────────────────
for key in esc ctrl-c; do
  for target in INSTALL LINK; do
    declare -n run="$target"
    new_home
    press "down space $key" "${run[@]}"
    is "$key stops make ${target,,}: no file, no link" "$(state)" ""
    if (( RC != 0 && RC != 124 )); then ok "and make fails"; else fail "and make fails" "rc=$RC"; fi
    has "and it says so" "$OUT" "Nothing was changed"
    is "and the terminal is handed back" "$TTYOK" 1
  done
done
new_home; mkdir -p "$D"; printf '# *\nalpha\n' >"$D/sections"; before="$(state)"
press "space esc" "${CONFIG[@]}"
is "esc in make config leaves the files" "$(state)" "$before"
is "and is no error" "$RC" 0
press "space down space end space text:abc ctrl-c" "${CONFIG[@]}"
is "ctrl-c while typing a plugin leaves them too" "$(state)" "$before"
is "and hands the terminal back" "$TTYOK" 1

new_home
press "down space kill" "${INSTALL[@]}"
is "a killed one leaves no file" "$(state)" ""
is "and hands the terminal back" "$TTYOK" 1

# ── A section that is new here ───────────────────────────────────────────────
for star in '*' '# *'; do
  new_home; mkdir -p "$D"
  printf '%s\n# mine: keep beta off\nalpha   # needed\n# beta  # too slow\n' "$star" >"$D/sections"
  press "enter" "${INSTALL[@]}"
  has "[$star] a new section is asked about" "$SCREEN" "1 new section"
  if [[ "$star" == '*' ]]; then want="[ X ] gamma new" line=gamma; else want="[ ] gamma new" line="# gamma"; fi
  has "[$star] its box follows the * line" "$SCREEN" "$want"
  is "[$star] notes and prose stay as they were" "$(own "$D/sections")" "$star|# mine: keep beta off|alpha   # needed|# beta  # too slow|$line"
  press "" "${INSTALL[@]}"
  is "[$star] and it is asked once" "$OPENED" 0
done
new_home; mkdir -p "$D"; printf '*\nalpha\n# beta\n' >"$D/sections"
press "space enter" "${LINK[@]}"
is "the cursor starts on the new one, so space turns it off" "$(own "$D/sections")" "*|alpha|# beta|# gamma"
hasnt "a section that is off stays silent" "$SCREEN" "2 new"
is "and make link asks too, then links" "$(cd "$H" && echo .alpha* .gamma*)" ".alpha .gamma*"

# ── Several new ones: Enter goes to each before it saves ─────────────────────
two_new() { new_home; mkdir -p "$D"; printf '*\nalpha\n' >"$D/sections"; }
two_new
press "esc" "${INSTALL[@]}"
has "with two new, Enter says it goes to the next" "$SCREEN" "enter next new (1 left)"
two_new; before="$(state)"
press "enter esc" "${INSTALL[@]}"
has "it goes there, with the screen still open" "$SCREEN" "❯ [ X ] gamma"
has "and says the next Enter saves" "$SCREEN" "enter save and install"
is "with nothing written yet" "$(state)" "$before"
two_new
press "enter space enter" "${INSTALL[@]}"
is "the last Enter saves them all" "$(own "$D/sections")" "*|alpha|beta|# gamma"
is "on one screen" "$OPENED" 1
two_new
press "down enter" "${INSTALL[@]}"
is "one reached with an arrow is not asked about again" "$(own "$D/sections")" "*|alpha|beta|gamma"
two_new
press "end enter esc" "${INSTALL[@]}"
has "one jumped over is gone back to" "$SCREEN" "❯ [ X ] gamma"
two_new
press -c 60 "esc" "${INSTALL[@]}"
has "a narrow screen says it too" "$SCREEN" "enter next new esc stop"

# ── make config: any time, the * line included ───────────────────────────────
new_home; mkdir -p "$D"
printf '*\n  alpha  # a\n#beta  # b\nbeta2\ngamma\n' >"$D/sections"
press "space down space down down space enter" "${CONFIG[@]}"
has "turning one off says nothing is uninstalled" "$OUT$SCREEN" "gamma"
is "lines flip in place, notes and spacing kept" "$(own "$D/sections")" "# *|#   alpha  # a|beta  # b|beta2|gamma"
press "down down down space enter" "${CONFIG[@]}"
is "and the * line flips back" "$(own "$D/sections")" "*|#   alpha  # a|beta  # b|beta2|gamma"
new_home; mkdir -p "$D"; printf '*\nalpha\nbeta\ngamma\n' >"$D/sections"
press "space esc" "${CONFIG[@]}"
has "switching off what is installed says it stays" "$SCREEN" "Nothing is uninstalled"
new_home
press "enter" "${CONFIG[@]}"
is "make config on a new machine writes every section, and *" "$(own "$D/sections")" "*|alpha|beta|gamma"
press "" "${INSTALL[@]}"
is "and the install after it asks nothing" "$OPENED" 0

# ── Plugins ──────────────────────────────────────────────────────────────────
new_home; mkdir -p "$D"
printf '*\nalpha\nbeta\ngamma\n' >"$D/sections"
printf '# name  git-url  [clone dir]  see lib\n# see https://x.example for more\nmine  %s  %s/mine  # a note\n# off  https://invalid.example/y.git\n' "$PLUG" "$H" >"$D/plugins"
git clone -q "$PLUG" "$H/mine"; printf '*\none\n' >"$D/sections.mine"
press "enter" "${INSTALL[@]}"
has "a plugin's new section is asked about" "$SCREEN" "[ X ] two new Plugin thing two"
has "a plugin that is commented out is listed, off" "$SCREEN" "[ ] off"
hasnt "a comment that is prose is not" "$SCREEN" "] name"
press "down down down down space enter" "${CONFIG[@]}"
hasnt "a plugin that is off hides its sections" "$SCREEN" "Plugin thing"
is "and is commented, nothing else touched" "$(own "$D/plugins")" "# name  git-url  [clone dir]  see lib|# see https://x.example for more|# mine  $PLUG  $H/mine  # a note|# off  https://invalid.example/y.git"
is "its own list is kept" "$(own "$D/sections.mine")" "*|one|two"

# A plugin switched off takes its new sections off the screen, and off the list.
new_home; mkdir -p "$D"
printf '*\nalpha\nbeta\n' >"$D/sections"; printf 'mine  %s  %s/mine\n' "$PLUG" "$H" >"$D/plugins"
git clone -q "$PLUG" "$H/mine"; printf '*\n' >"$D/sections.mine"
press "esc" "${CONFIG[@]}"
has "new sections of dotfiles and of a plugin count together" "$SCREEN" "next new (2 left)"
press "down down space enter" "${CONFIG[@]}"
is "a plugin switched off leaves none to go to" "$(own "$D/plugins")" "# mine  $PLUG  $H/mine"

new_home
press "end space text:nope enter esc enter" "${CONFIG[@]}"
is "a plugin not finished is not added" "$(own "$D/plugins" || true)" ""
new_home
press "end space text:$PLUG enter enter enter enter wait wait down space enter" "${INSTALL[@]}"
is "a plugin can be added by its url, and the rest is filled in" "$(own "$D/plugins")" "extras  $PLUG"
is "it is cloned before the install" "$(cd "$H/.local/share/dotfiles/plugins/extras" && ls)" "deps.conf"
is "and its sections are asked about then" "$OPENED" 2
is "and that answer is kept" "$(own "$D/sections.extras")" "*|one|# two"

new_home
git clone -q "$PLUG" "$H/.local/share/dotfiles/plugins/extras"
press "end space text:$PLUG enter enter enter wait down down space enter" "${INSTALL[@]}"
has "adding one that is already cloned asks about its sections at once" "$SCREEN" "[ ] two"
is "on the one screen" "$OPENED" 1
is "and that answer is kept too" "$(own "$D/plugins")|$(own "$D/sections.extras")" "extras  $PLUG|*|one|# two"
has "and the install goes on" "$OUT" "linked ~/.alpha"
new_home
git clone -q "$PLUG" "$H/mine"
press -e DOTFILES_PLUGIN_HOME="$H/p" "end space text:$PLUG enter enter $(printf 'bs %.0s' {1..10}) text:~/mine enter wait enter" "${CONFIG[@]}"
is "so does one in a folder of its own" "$(own "$D/plugins")|$(own "$D/sections.extras")" "extras  $PLUG  ~/mine|*|one|two"

new_home; mkdir -p "$D"; printf '*\nalpha\nbeta\ngamma\n' >"$D/sections"
printf 'mine  work:org/repo.git\n' >"$D/plugins"
press "down down down down space enter" "${CONFIG[@]}"
is "a url with a host from ~/.ssh/config can be switched off" "$(own "$D/plugins")" "# mine  work:org/repo.git"
press "down down down down space enter" "${CONFIG[@]}"
is "and on again" "$(own "$D/plugins")" "mine  work:org/repo.git"

# With no sections file, every section of dotfiles runs and none is offered.
new_home; mkdir -p "$D"
printf 'extras  %s\n' "$PLUG" >"$D/plugins"; printf '*\none\n' >"$D/sections.extras"
git clone -q "$PLUG" "$H/.local/share/dotfiles/plugins/extras"
press -e DOTFILES_SECTIONS_FILE= "space enter" "${INSTALL[@]}"
has "DOTFILES_SECTIONS_FILE= still asks about a plugin's new section" "$SCREEN" "1 new section"
hasnt "but offers no section it cannot switch off" "$SCREEN" "] beta"
has "and says they all run" "$OUT" "This machine gets every section of dotfiles, plugin extras. Change it"
is "and saves the plugin's answer" "$(own "$D/sections.extras")" "*|one|# two"

# ── No terminal, no question ─────────────────────────────────────────────────
# Against the files and output of the engine without the picker.
for target in config link install; do
  new_home
  out="$(HOME="$H" setsid -w make --no-print-directory -C "$REPO" "$target" </dev/null 2>&1)" || true
  got="$(own "$D/sections")"
  is "make $target with no terminal turns on every section" "$got" "*|alpha|beta|gamma"
  has "and says so as before" "$out" "wrote ~/.config/dotfiles/sections: every section is on"
done
new_home
press "" bash -c "make --no-print-directory -C '$REPO' install </dev/null"
is "nor with a terminal on one end only" "$OPENED" 0
press "" make --no-print-directory -C "$REPO" install alpha
is "nor when a section is named" "$OPENED" 0

# ── Small, plain and resized terminals ───────────────────────────────────────
new_home
for size in "60 24" "60 16" "40 12" "200 50"; do
  read -r c r <<<"$size"
  press -c "$c" -r "$r" "end up up up esc" "${CONFIG[@]}"
  wide="$(LC_ALL=C.UTF-8 awk -v c="$c" 'length($0) > c' <<<"$SCREEN")"
  is "at $c columns no line is too long" "$wide" ""
  lines="$(wc -l <<<"$SCREEN")"
  if (( lines <= r )); then ok "at $r rows it fits"; else fail "at $r rows it fits" "$lines lines"; fi
  has "and the cursor is on show" "$SCREEN" "❯"
done
press "resize:50x20 esc" "${CONFIG[@]}"
is "a resize is followed" "$(LC_ALL=C.UTF-8 awk 'length($0) > 50' <<<"$SCREEN")" ""
press -e NO_COLOR= "down space enter" "${CONFIG[@]}"
if grep -qP '\x1b\[[0-9;]*m' "$TMP/raw"; then fail "NO_COLOR means no color"; else ok "NO_COLOR means no color"; fi
is "and it still works" "$(own "$D/sections")" "*|alpha|# beta|gamma"
press -e LC_ALL=C "esc" "${CONFIG[@]}"
has "without UTF-8 it is ASCII" "$SCREEN" "> [ X ] alpha"

# ── A file that cannot be written stops the install ──────────────────────────
if (( EUID != 0 )); then
  new_home; mkdir -p "$D"; printf '*\nalpha\n' >"$D/sections"; chmod 400 "$D/sections"
  press "enter enter" "${INSTALL[@]}"
  has "an answer that cannot be saved is said" "$OUT" "could not be saved"
  is "and nothing is installed" "$(ls -A "$H")" ".config"
  press "enter enter" "${CONFIG[@]}"
  if (( RC != 0 && RC != 124 )); then ok "and make config fails too"; else fail "and make config fails too" "rc=$RC"; fi
fi

# ── The one-liner: the script is stdin, the keys come from the terminal ──────
ONE=(bash -c "cat '$REPO/bootstrap.sh' | DOTFILES_REPO='$REPO' DOTFILES_DIR=\"\$HOME/dots\" bash")
new_home
press "down space enter" "${ONE[@]}"
has "curl | bash asks" "$SCREEN" "what should this machine get?"
is "once" "$OPENED" 1
is "and installs the answer" "$(cd "$H" && echo .alpha .beta* .gamma)" ".alpha .beta* .gamma"
has "and runs to its last line" "$OUT" "Bootstrap complete"
for key in esc ctrl-c; do
  new_home
  press "$key" "${ONE[@]}"
  is "$key in it installs nothing" "$(ls -A "$H")" "dots"
  hasnt "and does not call itself complete" "$OUT" "Bootstrap complete"
  is "and hands the terminal back" "$TTYOK" 1
done

# ── A first install ends by offering theme ───────────────────────────────────
cp -r "$REPO" "$TMP/themed"; printf '\n# [theme] — fonts.\n[theme]\n' >>"$TMP/themed/deps.conf"
themed() { # keys
  new_home; mkdir -p "$H/.local/bin"
  printf '#!/bin/sh\n: >"$HOME/themed"\n' >"$H/.local/bin/theme"; chmod +x "$H/.local/bin/theme"
  press "$1" make --no-print-directory -C "$TMP/themed" install
}
themed "enter after:[Y/n] enter"
is "a first install offers theme, and Enter opens it" "$(cd "$H" && ls -d themed)" "themed"
themed "enter after:[Y/n] text:n enter"
is "n does not" "$(ls "$H")" ""
themed "down down down space enter"
hasnt "with theme off it is not offered" "$OUT" "Pick fonts"
printf '*\nalpha\nbeta\ngamma\ntheme\n' >"$D/sections"
press "" make --no-print-directory -C "$TMP/themed" install
hasnt "nor on a later install" "$OUT" "Pick fonts"

# ── The real deps.conf describes every section, briefly ──────────────────────
about="$(source "$ROOT/lib/manifest.sh"; manifest_about || true)"
names="$(source "$ROOT/lib/manifest.sh"; manifest_sections || true)"
is "every section has a description" "$(cut -f1 <<<"$about" | sort)" "$(sort <<<"$names")"
is "that fits 80 columns" "$(LC_ALL=C.UTF-8 awk -F'\t' 'length($2) > 53' <<<"$about")" ""

echo ""
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
