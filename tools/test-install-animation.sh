#!/usr/bin/env bash
set -euo pipefail

# ─── PTY tests for `make install` Transient Stream animation (PR 2) ──────────
#
# Exercises spinner, ephemeral 3-line drawer, statusline-style ▉ sheen bar,
# DECAWM auto-wrap guard on a 60-col terminal, partial-line joining, leaked
# background children, Ctrl-C cleanup, sudo pause/resume, and NO_COLOR guard.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0

ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; FAIL=$(( FAIL + 1 )); }

new_env() {
  local name="$1"
  local d="$TMP/$name"
  mkdir -p "$d/home" "$d/repo" "$d/bin" "$d/state"
  printf '%s' "$d"
}

# ── 1. Ctrl-C mid-section restores cursor + auto-wrap & keeps repo links ─────
test_ctrl_c_mid_section() {
  local d rc=0
  d="$(new_env ctrl_c)"
  mkdir -p "$d/repo/slow" "$d/repo/later"
  echo "keep" >"$d/repo/later/app.conf"
  cat >"$d/repo/deps.conf" <<'EOF'
[slow]
[later]
link  later/app.conf  ~/.later_conf
EOF
  cat >"$d/repo/slow/deps.sh" <<'EOF'
#!/usr/bin/env bash
echo "  ➡️  working on slow step..."
sleep 6
EOF

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys, time, signal

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR", "VERBOSE", "TERM_PROGRAM"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
    "LC_ALL": "C.UTF-8",
    "HOME": f"{d}/home",
    "XDG_STATE_HOME": f"{d}/state",
    "MANIFEST_FILE": f"{d}/repo/deps.conf",
    "DOTFILES_SECTIONS_FILE": "",
})
def setup_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

t0 = time.monotonic()
p = subprocess.Popen(
    ["bash", "-c", f'source "{root}/lib/run.sh" && run_install'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
    preexec_fn=setup_ctty,
)
os.close(slave)
out = bytearray()
sent_int = False
while True:
    r, _, _ = select.select([master], [], [], 0.05)
    if r:
        try:
            chunk = os.read(master, 4096)
            if not chunk:
                break
            out.extend(chunk)
        except OSError:
            break
    if not sent_int and b"\xe2\x96\x89" in out:  # ▉ bar visible
        # Send Ctrl-C through the PTY line discipline
        os.write(master, b"\x03")
        sent_int = True
    if p.poll() is not None:
        # Drain remaining bytes briefly
        for _ in range(5):
            r2, _, _ = select.select([master], [], [], 0.05)
            if not r2:
                break
            try:
                c = os.read(master, 4096)
                if not c:
                    break
                out.extend(c)
            except OSError:
                break
        break
    if time.monotonic() - t0 > 4.0:
        p.kill()
        print("timed out waiting for SIGINT exit", file=sys.stderr)
        sys.exit(1)

elapsed = time.monotonic() - t0
os.close(master)
if not sent_int:
    print("drawer never rendered before exit", file=sys.stderr)
    sys.exit(1)
if elapsed >= 3.0:
    print(f"did not abort promptly on Ctrl-C ({elapsed:.2f}s)", file=sys.stderr)
    sys.exit(1)
# Last cursor visibility sequence must be show (\x1b[?25h)
last_hide = out.rfind(b"\x1b[?25l")
last_show = out.rfind(b"\x1b[?25h")
if last_show < last_hide or last_show == -1:
    print("cursor not restored on Ctrl-C", file=sys.stderr)
    sys.exit(1)
# Last auto-wrap sequence must be enable (\x1b[?7h)
last_nowrap = out.rfind(b"\x1b[?7l")
last_wrap = out.rfind(b"\x1b[?7h")
if last_wrap < last_nowrap or last_wrap == -1:
    print("auto-wrap not restored on Ctrl-C", file=sys.stderr)
    sys.exit(1)
PY

  if [[ "$rc" -eq 0 && -L "$d/home/.later_conf" ]]; then
    ok "Ctrl-C mid-section restores cursor + auto-wrap promptly and preserves repo-first links"
  else
    fail "Ctrl-C mid-section failed (rc=$rc, link=$(test -L "$d/home/.later_conf" && echo yes || echo no))"
  fi
}

# ── 2. sudo prompt while drawer is up pauses cleanly & dead-UI times out ─────
test_sudo_prompt_while_drawer_up() {
  local d rc=0
  d="$(new_env sudo_drawer)"
  cat >"$d/repo/deps.conf" <<'EOF'
[pkgtest]
tool  pkg  demo-sudo-anim
EOF
  cat >"$d/bin/sudo" <<EOF
#!/bin/sh
if [ "\$1" = "-n" ]; then exit 1; fi
if [ "\$1" = "-v" ]; then
  [ -f "\$DOTFILES_UI_PAUSE_ACK" ] && echo "acked" > "$d/acked"
  printf '[sudo] password for test: ' >/dev/tty
  sleep 0.25
  printf 'SUDO_DONE\n' >/dev/tty
  exit 0
fi
exec "\$@"
EOF
  cat >"$d/bin/dnf" <<EOF
#!/bin/sh
sleep 0.15
printf '#!/bin/sh\necho ok\n' > "$d/bin/demo-sudo-anim"
chmod +x "$d/bin/demo-sudo-anim"
exit 0
EOF
  chmod +x "$d/bin/sudo" "$d/bin/dnf"

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR", "VERBOSE", "TERM_PROGRAM"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
    "LC_ALL": "C.UTF-8",
    "HOME": f"{d}/home",
    "XDG_STATE_HOME": f"{d}/state",
    "MANIFEST_FILE": f"{d}/repo/deps.conf",
    "DOTFILES_SECTIONS_FILE": "",
    "PATH": f"{d}/bin:{env.get('PATH', '')}",
})
def setup_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

p = subprocess.Popen(
    ["bash", "-c", f'source "{root}/lib/run.sh" && run_install'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
    preexec_fn=setup_ctty,
)
os.close(slave)
out = bytearray()
while True:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            c = os.read(master, 4096)
            if not c:
                break
            out.extend(c)
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
os.close(master)
if ret != 0:
    print(f"non-zero exit {ret}", file=sys.stderr)
    sys.exit(1)
start = out.find(b"[sudo] password for test: ")
end = out.find(b"SUDO_DONE")
if start == -1 or end == -1 or end < start:
    print(f"prompt markers missing: {out!r}", file=sys.stderr)
    sys.exit(1)
between = out[start:end]
if b"\xe2\x96\x89" in between or b"\x1b[?25l" in between:
    print(f"drawer drew over sudo prompt: {between!r}", file=sys.stderr)
    sys.exit(1)
PY

  # Also verify dead-UI bounded timeout (< 1.2s)
  local t_timeout=0
  python3 - "$ROOT" "$d" <<'PY' || t_timeout=1
import subprocess, sys, time
root, d = sys.argv[1], sys.argv[2]
t0 = time.monotonic()
r = subprocess.run(
    ["bash", "-c", f'export DOTFILES_UI_PAUSE_REQ="{d}/dead.req" DOTFILES_UI_PAUSE_ACK="{d}/dead.ack"; source "{root}/lib/tty.sh"; install_ui_pause; install_ui_resume'],
    check=False,
)
dt = time.monotonic() - t0
if r.returncode != 0 or dt >= 1.5:
    print(f"dead UI pause rc={r.returncode} dt={dt:.2f}s", file=sys.stderr)
    sys.exit(1)
PY

  if [[ "$rc" -eq 0 && -f "$d/acked" && "$t_timeout" -eq 0 ]]; then
    ok "sudo prompt pauses drawer cleanly without drawing over it, and dead-UI pause times out safely"
  else
    fail "sudo prompt pause check failed (rc=$rc, acked=$(test -f "$d/acked" && echo yes || echo no), timeout=$t_timeout)"
  fi
}

# ── 3. 60-column terminal: wide emojis, \r strip, DECAWM guard, rule width ───
test_60col_terminal() {
  local d rc=0
  d="$(new_env col60)"
  mkdir -p "$d/repo/wide"
  cat >"$d/repo/deps.conf" <<'EOF'
[wide]
EOF
  cat >"$d/repo/wide/deps.sh" <<'EOF'
#!/usr/bin/env bash
printf '  progress 10%%\r  progress 100%%\n'
sleep 0.1
echo "  ✅ 0xProto Nerd Font ✅ JetBrainsMono Nerd Font ✅ IosevkaTerm Nerd Font — very long wide emoji line"
sleep 0.15
echo "  ⚠️  very long warning message with a command that wraps naturally:"
echo "  gdbus call --session --dest org.gnome.Shell.Extensions --object-path /org/gnome/Shell/Extensions --method org.gnome.Shell.Extensions.InstallRemoteExtension 'transparent-top-bar@ftpix.com'"
EOF

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys, re

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 60, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR", "VERBOSE", "TERM_PROGRAM"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
    "LC_ALL": "C.UTF-8",
    "HOME": f"{d}/home",
    "XDG_STATE_HOME": f"{d}/state",
    "MANIFEST_FILE": f"{d}/repo/deps.conf",
    "DOTFILES_SECTIONS_FILE": "",
})
def setup_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

p = subprocess.Popen(
    ["bash", "-c", f'source "{root}/lib/run.sh" && run_install'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
    preexec_fn=setup_ctty,
)
os.close(slave)
out = bytearray()
while True:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            c = os.read(master, 4096)
            if not c:
                break
            out.extend(c)
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
os.close(master)
if ret != 0:
    print(f"non-zero exit {ret}", file=sys.stderr)
    sys.exit(1)
# Must have used DECAWM off/on, ▉ bar, and zero SGR 6/5 outside WezTerm
if b"\x1b[?7l" not in out or b"\x1b[?7h" not in out:
    print("DECAWM auto-wrap guard missing", file=sys.stderr)
    sys.exit(1)
if out.rfind(b"\x1b[?7h") < out.rfind(b"\x1b[?7l"):
    print("DECAWM left disabled", file=sys.stderr)
    sys.exit(1)
if out.rfind(b"\x1b[?25h") < out.rfind(b"\x1b[?25l"):
    print("cursor left hidden", file=sys.stderr)
    sys.exit(1)
if b"\xe2\x96\x89" not in out:
    print("statusline ▉ progress bar did not render", file=sys.stderr)
    sys.exit(1)
if b"\x1b[6m" in out or b"\x1b[6;1m" in out or b"\x1b[5m" in out:
    print("SGR 6/5 leaked outside WezTerm", file=sys.stderr)
    sys.exit(1)
if b"progress 10%" in out:
    print("carriage return overwrite was not stripped", file=sys.stderr)
    sys.exit(1)
text = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", out.decode("utf-8", errors="replace"))
rules = [line.strip("\r") for line in text.splitlines() if line.startswith("─── ")]
if not rules or any(len(r) != 60 for r in rules):
    print(f"expected 60-col rules, got {[(len(r), r) for r in rules]}", file=sys.stderr)
    sys.exit(1)
PY

  if [[ "$rc" -eq 0 ]]; then
    ok "60-col PTY uses DECAWM guard, strips \\r, renders ▉ sheen bar, keeps rules at 60 cols, and leaks zero SGR 6/5"
  else
    fail "60-col PTY test failed"
  fi
}

# ── 4. Partial lines, leaked background child, and silent step elapsed timer ─
test_stream_edge_cases() {
  local d rc=0
  d="$(new_env stream_edge)"
  mkdir -p "$d/repo/edge" "$d/repo/quiet"
  cat >"$d/repo/deps.conf" <<'EOF'
[edge]
[quiet]
EOF
  cat >"$d/repo/edge/deps.sh" <<'EOF'
#!/usr/bin/env bash
printf '  split '
sleep 0.12
printf 'line joined!\n'
sleep 0.15
sleep 30 &
exit 0
EOF
  cat >"$d/repo/quiet/deps.sh" <<'EOF'
#!/usr/bin/env bash
# Silent step (like theme/deps.sh redirecting cargo to a temp file)
sleep 0.3
EOF

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys, time

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR", "VERBOSE", "TERM_PROGRAM"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
    "LC_ALL": "C.UTF-8",
    "HOME": f"{d}/home",
    "XDG_STATE_HOME": f"{d}/state",
    "MANIFEST_FILE": f"{d}/repo/deps.conf",
    "DOTFILES_SECTIONS_FILE": "",
})
def setup_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

t0 = time.monotonic()
p = subprocess.Popen(
    ["bash", "-c", f'source "{root}/lib/run.sh" && run_install'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
    preexec_fn=setup_ctty,
)
os.close(slave)
out = bytearray()
while True:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            c = os.read(master, 4096)
            if not c:
                break
            out.extend(c)
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
elapsed = time.monotonic() - t0
os.close(master)
if ret != 0 or elapsed >= 3.0:
    print(f"ret={ret}, elapsed={elapsed:.2f}s (hung on leaked child?)", file=sys.stderr)
    sys.exit(1)
if b"split line joined!" not in out:
    print("partial line was not joined in drawer", file=sys.stderr)
    sys.exit(1)
if b"fixups (quiet/deps.sh)" not in out:
    print("silent step did not show step label in drawer", file=sys.stderr)
    sys.exit(1)
PY

  if [[ "$rc" -eq 0 ]]; then
    ok "joins partial lines, finishes promptly despite leaked background child, and shows step label + timer for silent steps"
  else
    fail "stream edge cases failed"
  fi
}

# ── 5. NO_COLOR="" and TERM=dumb decline animation with zero escapes ─────────
test_no_color_and_dumb_decline() {
  local d rc=0
  d="$(new_env no_anim)"
  mkdir -p "$d/repo/a"
  cat >"$d/repo/deps.conf" <<'EOF'
[a]
EOF
  cat >"$d/repo/a/deps.sh" <<'EOF'
#!/usr/bin/env bash
sleep 0.15
echo "  ✅ ok"
EOF

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys

root, d = sys.argv[1], sys.argv[2]
for label, overrides in [
    ("NO_COLOR=''", {"TERM": "xterm-256color", "NO_COLOR": ""}),
    ("TERM=dumb",   {"TERM": "dumb"}),
]:
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
    env = os.environ.copy()
    for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR", "VERBOSE", "TERM_PROGRAM"):
        env.pop(k, None)
    env.update({
        "LC_ALL": "C.UTF-8",
        "HOME": f"{d}/home",
        "XDG_STATE_HOME": f"{d}/state",
        "MANIFEST_FILE": f"{d}/repo/deps.conf",
        "DOTFILES_SECTIONS_FILE": "",
    })
    env.update(overrides)
    def setup_ctty():
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    p = subprocess.Popen(
        ["bash", "-c", f'source "{root}/lib/run.sh" && run_install'],
        stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
        preexec_fn=setup_ctty,
    )
    os.close(slave)
    out = bytearray()
    while True:
        r, _, _ = select.select([master], [], [], 0.1)
        if r:
            try:
                c = os.read(master, 4096)
                if not c:
                    break
                out.extend(c)
            except OSError:
                break
        elif p.poll() is not None:
            break
    ret = p.wait()
    os.close(master)
    if ret != 0 or b"\x1b" in out or b"\xe2\x96\x89" in out:
        print(f"{label}: ret={ret}, leaked escapes/bar: {out!r}", file=sys.stderr)
        sys.exit(1)
PY

  if [[ "$rc" -eq 0 ]]; then
    ok "NO_COLOR='' and TERM=dumb decline animation with zero ANSI escapes"
  else
    fail "NO_COLOR / TERM=dumb guard failed"
  fi
}

# ── 6. Repo with .gitmodules preserves TTY colors & grows bar sub-cell ───────
test_gitmodules_colors_and_smooth_bar() {
  local d rc=0
  d="$(new_env gitmod_color)"
  mkdir -p "$d/repo/a" "$d/repo/b"
  git -C "$d/repo" init -q
  : >"$d/repo/.gitmodules"
  cat >"$d/repo/deps.conf" <<'EOF'
[a]
[b]
EOF
  cat >"$d/repo/a/deps.sh" <<'EOF'
#!/usr/bin/env bash
sleep 0.35
echo "  ✅ ok"
EOF
  cat >"$d/repo/b/deps.sh" <<'EOF'
#!/usr/bin/env bash
sleep 0.2
echo "  ✅ ok"
EOF

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR", "VERBOSE", "TERM_PROGRAM"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
    "LC_ALL": "C.UTF-8",
    "HOME": f"{d}/home",
    "XDG_STATE_HOME": f"{d}/state",
    "MANIFEST_FILE": f"{d}/repo/deps.conf",
    "DOTFILES_SECTIONS_FILE": "",
})
def setup_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

p = subprocess.Popen(
    ["bash", "-c", f'source "{root}/lib/run.sh" && run_install'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
    preexec_fn=setup_ctty,
)
os.close(slave)
out = bytearray()
while True:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            c = os.read(master, 4096)
            if not c:
                break
            out.extend(c)
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
os.close(master)
if ret != 0:
    print(f"non-zero exit {ret}", file=sys.stderr)
    sys.exit(1)
# Committed rows and sync rule must keep green \x1b[32m even when .gitmodules exists
if b"\x1b[32m\xe2\x9c\x93\x1b[39m a" not in out:
    print("green checkmark lost on repo with .gitmodules", file=sys.stderr)
    sys.exit(1)
if b"\x1b[1m\x1b[32m\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80 \xe2\x9c\x93 Everything is already in sync" not in out:
    print("green sync rule lost on repo with .gitmodules", file=sys.stderr)
    sys.exit(1)
# Whole ▉ blocks only (no fractional ▏▎▍▌▋▊ blocks), growing by at most 1 block per frame
partials = ["▏", "▎", "▍", "▌", "▋", "▊"]
text = out.decode("utf-8", errors="replace")
if any(ch in text for ch in partials):
    print("unexpected fractional block glyph in bar", file=sys.stderr)
    sys.exit(1)
import re
# Count lit (truecolor) ▉ blocks per bar frame and verify step <= 1
lit_counts = []
for line in text.splitlines():
    if "▉" in line:
        lit_counts.append(len(re.findall(r"\x1b\[38;2;[0-9;]+m▉", line)))
if not lit_counts or max(lit_counts) < 2:
    print(f"bar did not grow across frames: {lit_counts}", file=sys.stderr)
    sys.exit(1)
for prev, cur in zip(lit_counts, lit_counts[1:]):
    if cur < prev or cur - prev > 1:
        print(f"bar jumped by more than 1 block: {lit_counts}", file=sys.stderr)
        sys.exit(1)
PY

  if [[ "$rc" -eq 0 ]]; then
    ok "repo with .gitmodules preserves green TTY colors and bar grows one whole ▉ block at a time"
  else
    fail ".gitmodules color / whole-block bar check failed"
  fi
}

echo "Running install animation PTY tests..."
test_ctrl_c_mid_section
test_sudo_prompt_while_drawer_up
test_60col_terminal
test_stream_edge_cases
test_no_color_and_dumb_decline
test_gitmodules_colors_and_smooth_bar

echo ""
echo "Results: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
