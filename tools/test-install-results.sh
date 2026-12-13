#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for `make install` results engine (PR 1) ──────────────────────────
#
# Exercises lib/link.sh, lib/install_ui.sh, lib/run.sh (`run_install`), and
# standalone `plugins_run install` against synthetic manifests in scratch dirs.
# Safe to run locally or in CI — never touches real $HOME or network.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'chmod -R u+rwx "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT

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

# ── 1. Hook printing ❌ and exiting 0 must fail loudly, never collapse to ✓ ──
test_err_marker_exit_zero() {
  local d out rc=0
  d="$(new_env err_exit_zero)"
  printf '#!/bin/sh\necho "v0.11.0"\n' >"$d/bin/oldtool"
  chmod +x "$d/bin/oldtool"

  cat >"$d/repo/deps.conf" <<'EOF'
[editor]
tool  manual  oldtool
EOF
  mkdir -p "$d/repo/editor"
  cat >"$d/repo/editor/deps.sh" <<'EOF'
#!/usr/bin/env bash
echo "  ❌ could not upgrade oldtool. Config will fail to start."
echo "     Install manually:"
echo "       mise use -g oldtool@latest"
exit 0
EOF

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    export PATH="$d/bin:$PATH"
    bash -c 'source "$1/lib/run.sh" && run_install' _ "$ROOT"
  )" || rc=$?

  local log="$d/state/dotfiles/install.log"
  # Short ❌ block adds nothing beyond its title/body, so "last output" is omitted.
  local failures_section
  failures_section="$(sed -n '/✗ Failures/,$p' <<<"$out")"
  local count
  count="$(grep -c 'could not upgrade oldtool' <<<"$failures_section" || true)"
  if [[ "$rc" -ne 0 ]] \
     && grep -q '✗ Failures (1)' <<<"$out" \
     && [[ "$count" -eq 1 ]] \
     && ! grep -q -- '--- last output ---' <<<"$out" \
     && grep -qxF 'mise use -g oldtool@latest' <<<"$out" \
     && grep -q '\[editor\] ✗' <<<"$out" \
     && [[ -f "$log" ]] && grep -q 'could not upgrade oldtool' "$log"; then
    ok "hook printing ❌ with exit 0 surfaces once in Failures panel (no duplicate tail), exits non-zero, and logs to install.log"
  else
    echo "$out" >&2
    fail "hook printing ❌ with exit 0 (rc=$rc, count=$count)"
  fi
}

# ── 2. Hook failing (non-zero exit) includes last ~20 lines in Failures ──────
test_hook_fails_tail() {
  local d out rc=0
  d="$(new_env hook_fail)"
  cat >"$d/repo/deps.conf" <<'EOF'
[broken]
EOF
  mkdir -p "$d/repo/broken"
  cat >"$d/repo/broken/deps.sh" <<'EOF'
#!/usr/bin/env bash
for i in $(seq 1 30); do
  echo "build log line $i"
done
exit 2
EOF

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    bash -c 'source "$1/lib/run.sh" && run_install' _ "$ROOT"
  )" || rc=$?

  local log="$d/state/dotfiles/install.log"
  if [[ "$rc" -ne 0 ]] \
     && grep -q '✗ Failures (1)' <<<"$out" \
     && grep -q 'build log line 30' <<<"$out" \
     && grep -q 'build log line 11' <<<"$out" \
     && [[ -f "$log" ]] && grep -q 'build log line 1' "$log" && grep -q 'build log line 30' "$log"; then
    ok "failed hook shows last ~20 lines in Failures panel and keeps full output in install.log"
  else
    echo "$out" >&2
    fail "failed hook tail output (rc=$rc)"
  fi
}

# ── 3. Fallback succeeding after a warning drops resolved warnings ───────────
test_resolved_warnings_dropped() {
  local d out rc=0
  d="$(new_env resolved_warn)"

  # Fake dnf that fails, and fake cargo that installs `demo-bin` into $d/bin.
  cat >"$d/bin/sudo" <<'EOF'
#!/bin/sh
case "$1" in
  -n|-v) exit 0 ;;
esac
exec "$@"
EOF
  cat >"$d/bin/dnf" <<'EOF'
#!/bin/sh
exit 1
EOF
  cat >"$d/bin/cargo" <<EOF
#!/bin/sh
printf '#!/bin/sh\necho ok\n' > "$d/bin/demo-bin"
chmod +x "$d/bin/demo-bin"
exit 0
EOF
  chmod +x "$d/bin/sudo" "$d/bin/dnf" "$d/bin/cargo"

  cat >"$d/repo/deps.conf" <<'EOF'
[fallback]
tool  pkg||cargo  demo-bin
EOF
  mkdir -p "$d/repo/fallback"
  # Also test hook warnings that resolve within the hook (cargo present; dnf
  # probe followed by ✅ python).
  cat >"$d/repo/fallback/deps.sh" <<'EOF'
#!/usr/bin/env bash
echo "  ⚠️  cargo not found — installing rustup..."
echo "  ⚠️  dnf install python3.13 failed"
echo "  ✅ python >=3.12,<3.15"
EOF

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    export PATH="$d/bin:$PATH"
    bash -c 'source "$1/lib/run.sh" && run_install' _ "$ROOT"
  )" || rc=$?

  if [[ "$rc" -eq 0 ]] \
     && ! grep -q 'Action needed' <<<"$out" \
     && ! grep -q 'Failures' <<<"$out" \
     && grep -q 'Changes applied' <<<"$out" \
     && grep -q 'installed/updated demo-bin' <<<"$out"; then
    ok "resolved fallback, cargo-present, and dnf-probe warnings are dropped from Action needed"
  else
    echo "$out" >&2
    fail "resolved warnings leaked into Action needed (rc=$rc)"
  fi
}

# ── 4. Failed backup in link_file (without set -e) must not create link ──────
test_failed_backup() {
  local d out rc=0
  d="$(new_env failed_backup)"
  mkdir -p "$d/repo/cfg" "$d/home/.config/mytool" "$d/backup/snap/.config"
  echo "repo-data" >"$d/repo/cfg/mytool.conf"
  echo "keep-me" >"$d/home/.config/mytool/existing.txt"
  # Make backup target's parent read-only so `mkdir -p` succeeds and `mv` fails!
  chmod 0500 "$d/backup/snap/.config"

  # Call link_file directly WITHOUT `set -e` (the exact bug reproduced in review).
  out="$(
    set +e
    export HOME="$d/home"
    # shellcheck source=../lib/link.sh
    source "$ROOT/lib/link.sh"
    link_file "$d/repo/cfg/mytool.conf" "$d/home/.config/mytool" "$d/repo" "$d/backup/snap" 2>&1
  )" || rc=$?

  chmod 0700 "$d/backup/snap/.config"

  if [[ "$rc" -ne 0 ]] \
     && [[ -d "$d/home/.config/mytool" && ! -L "$d/home/.config/mytool" ]] \
     && [[ ! -e "$d/home/.config/mytool/mytool.conf" && ! -L "$d/home/.config/mytool/mytool.conf" ]] \
     && ! grep -qE 'backed up |linked ' <<<"$out" \
     && grep -q '❌ failed to back up' <<<"$out"; then
    ok "failed backup mv returns non-zero, creates no symlink inside existing folder, and prints no fake success"
  else
    echo "$out" >&2
    fail "failed backup guard broken (rc=$rc)"
  fi
}

# ── 5. Whole repo links BEFORE first section hook runs ───────────────────────
test_repo_links_first() {
  local d out rc=0
  d="$(new_env repo_first)"
  mkdir -p "$d/repo/a" "$d/repo/b"
  echo "from-b" >"$d/repo/b/file.conf"

  cat >"$d/repo/deps.conf" <<'EOF'
[first]
[second]
link  b/file.conf  ~/.second_conf
EOF
  mkdir -p "$d/repo/first"
  cat >"$d/repo/first/deps.sh" <<'EOF'
#!/usr/bin/env bash
if [[ ! -L "$HOME/.second_conf" ]]; then
  echo "  ❌ second section was not linked before first hook ran"
  exit 1
fi
echo "  ✅ second section already linked"
EOF

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    bash -c 'source "$1/lib/run.sh" && run_install' _ "$ROOT"
  )" || rc=$?

  if [[ "$rc" -eq 0 ]] && [[ -L "$d/home/.second_conf" ]]; then
    ok "all repo links land before any section hook runs"
  else
    echo "$out" >&2
    fail "repo-first linking failed (rc=$rc)"
  fi
}

# ── 6. Unboxed single-line commands, zero ANSI in pipes / NO_COLOR ───────────
test_unboxed_commands_and_ci_stream() {
  local d out rc=0
  d="$(new_env unboxed_cmds)"
  cat >"$d/repo/deps.conf" <<'EOF'
[gnome]
post  bash gnome/setup.sh
EOF
  mkdir -p "$d/repo/gnome"
  cat >"$d/repo/gnome/setup.sh" <<'EOF'
#!/usr/bin/env bash
echo "  some detail line that CI needs to see"
echo "  ⚠️  the top bar extension is not installed. Run this at the machine:"
echo "  gdbus call --session --dest org.gnome.Shell.Extensions --object-path /org/gnome/Shell/Extensions --method org.gnome.Shell.Extensions.InstallRemoteExtension 'transparent-top-bar@ftpix.com'"
EOF

  local gdbus_cmd="gdbus call --session --dest org.gnome.Shell.Extensions --object-path /org/gnome/Shell/Extensions --method org.gnome.Shell.Extensions.InstallRemoteExtension 'transparent-top-bar@ftpix.com'"

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state" NO_COLOR=""
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    bash -c 'source "$1/lib/run.sh" && run_install' _ "$ROOT"
  )" || rc=$?

  local esc=$'\033'
  if [[ "$rc" -eq 0 ]] \
     && grep -q 'some detail line that CI needs to see' <<<"$out" \
     && grep -q '⚠ Action needed (1)' <<<"$out" \
     && grep -qxF "$gdbus_cmd" <<<"$out" \
     && [[ "$out" != *"$esc"* ]] \
     && ! grep -q '│' <<<"$out"; then
    ok "commands print unboxed on one line, full detail streams in pipes, zero ANSI with NO_COLOR/pipe"
  else
    echo "$out" >&2
    fail "unboxed command / pipe streaming check failed (rc=$rc)"
  fi
}

# ── 7. Standalone `plugins_run install` works without DOTFILES_RUN_DIR ───────
test_standalone_plugins_run() {
  local d out rc=0
  d="$(new_env standalone_plug)"
  mkdir -p "$d/home/.config/dotfiles" "$d/plug/cfg"
  echo "plug-cfg" >"$d/plug/cfg/app.conf"
  cat >"$d/plug/deps.conf" <<'EOF'
[demo]
link  cfg/app.conf  ~/.config/demo/app.conf
post  touch "$HOME/plug-post-ran"
EOF
  printf 'demo  https://example.invalid/demo.git  %s\n' "$d/plug" >"$d/home/.config/dotfiles/plugins"

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN XDG_CONFIG_HOME XDG_DATA_HOME
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    bash -c 'source "$1/lib/plugins.sh" && plugins_run install' _ "$ROOT"
  )" || rc=$?

  if [[ "$rc" -eq 0 ]] \
     && [[ "$(readlink "$d/home/.config/demo/app.conf")" == "$d/plug/cfg/app.conf" ]] \
     && [[ -e "$d/home/plug-post-ran" ]] \
     && grep -q 'Changes applied' <<<"$out"; then
    ok "standalone plugins_run install works without DOTFILES_RUN_DIR"
  else
    echo "$out" >&2
    fail "standalone plugins_run install failed (rc=$rc)"
  fi
}

# ── 8. Provenance warning on an already-installed tool is NOT dropped ────────
test_provenance_warning_kept() {
  local d out rc=0
  d="$(new_env provenance_warn)"
  printf '#!/bin/sh\necho "uv 0.12.9"\n' >"$d/bin/fakeuv"
  chmod +x "$d/bin/fakeuv"

  cat >"$d/repo/deps.conf" <<'EOF'
[uv]
tool  manual  fakeuv
EOF
  mkdir -p "$d/repo/uv"
  cat >"$d/repo/uv/deps.sh" <<'EOF'
#!/usr/bin/env bash
echo "  ⚠️  fakeuv 0.12.9 — ~/.local/bin/fakeuv"
echo "      not from Astral's installer, so self-update refuses it."
echo "      make install uv"
EOF

  out="$(
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    export PATH="$d/bin:$PATH"
    bash -c 'source "$1/lib/run.sh" && run_install' _ "$ROOT"
  )" || rc=$?

  if [[ "$rc" -eq 0 ]] \
     && grep -q '⚠ Action needed (1)' <<<"$out" \
     && grep -q 'fakeuv 0.12.9' <<<"$out" \
     && grep -qxF 'make install uv' <<<"$out"; then
    ok "provenance warning about an already-installed tool is kept in Action needed"
  else
    echo "$out" >&2
    fail "provenance warning was wrongly dropped (rc=$rc)"
  fi
}

# ── 9. wezterm/deps.sh missing-wezterm guide has ⚠️ marker ───────────────────
test_wezterm_warning_marker() {
  if grep -q '⚠️  wezterm is not installed' "$ROOT/wezterm/deps.sh"; then
    ok "wezterm/deps.sh marks missing-wezterm guide with ⚠️"
  else
    fail "wezterm/deps.sh missing ⚠️ marker"
  fi
}

# ── 10. _sudo_prime_tty fires inside deps.conf tool loop (fd 0 is a pipe) ────
test_sudo_prime_inside_tool_loop() {
  local d rc=0
  d="$(new_env sudo_prime)"
  cat >"$d/repo/deps.conf" <<'EOF'
[pkgtest]
tool  pkg  demo-sudo-pkg
EOF
  cat >"$d/bin/sudo" <<EOF
#!/bin/sh
if [ "\$1" = "-n" ]; then exit 1; fi
if [ "\$1" = "-v" ]; then
  if [ -t 0 ] && [ -t 1 ] && [ -t 2 ]; then
    echo "primed" > "$d/primed"
  fi
  exit 0
fi
exec "\$@"
EOF
  cat >"$d/bin/dnf" <<EOF
#!/bin/sh
printf '#!/bin/sh\necho ok\n' > "$d/bin/demo-sudo-pkg"
chmod +x "$d/bin/demo-sudo-pkg"
exit 0
EOF
  chmod +x "$d/bin/sudo" "$d/bin/dnf"

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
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
while True:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            if not os.read(master, 4096):
                break
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
os.close(master)
sys.exit(ret)
PY

  if [[ "$rc" -eq 0 && -f "$d/primed" ]]; then
    ok "_sudo_prime_tty primes sudo on /dev/tty even inside deps.conf tool loop"
  else
    fail "_sudo_prime_tty skipped inside tool loop (rc=$rc, primed=$(test -f "$d/primed" && echo yes || echo no))"
  fi
}

# ── 10b. No terminal under POSIX sh: _sudo_prime_tty returns, never exits ────
# CI's container steps run `sh -e`, which is bash in POSIX mode there, with no
# controlling terminal. A failed redirection on a special builtin (`:`) exits
# the shell, which killed the neovim-floor job mid-install. `bash --posix`, not
# `sh`: on Ubuntu runners `sh` is dash, which cannot parse lib/pkg.sh at all.
test_sudo_prime_no_tty_posix() {
  local out
  out="$(setsid -w bash --posix -c '. "$1/lib/pkg.sh"; _sudo_prime_tty; echo "rc=$?"' _ "$ROOT" </dev/null 2>&1)" || true
  if [[ "$out" == *"rc=0"* ]]; then
    ok "_sudo_prime_tty returns 0 under POSIX sh with no terminal"
  else
    fail "_sudo_prime_tty killed or failed its POSIX sh caller with no terminal (got: ${out:-nothing})"
  fi
}

# ── 11. bat uses --theme=ansi (no OSC 11 terminal probe / 1s stall) ──────────
test_bat_no_osc_query() {
  if ! command -v bat >/dev/null 2>&1; then
    ok "bat not installed — skipping OSC probe check"
    return 0
  fi
  local rc=0
  python3 - "$ROOT" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys, time

root = sys.argv[1]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
env = os.environ.copy()
env.pop("NO_COLOR", None)
env["TERM"] = "xterm-256color"
def setup_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

t0 = time.monotonic()
p = subprocess.Popen(
    ["bash", "-c", f'source "{root}/lib/install_ui.sh" && _install_ui_print_cmd "curl -fsSL https://example.invalid | bash"'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
    preexec_fn=setup_ctty,
)
os.close(slave)
out = bytearray()
while True:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            chunk = os.read(master, 4096)
            if not chunk:
                break
            out.extend(chunk)
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
elapsed = time.monotonic() - t0
os.close(master)
if ret != 0:
    print(f"non-zero exit: {ret}", file=sys.stderr)
    sys.exit(1)
if b"\x1b]" in out:
    print(f"OSC query leaked: {out!r}", file=sys.stderr)
    sys.exit(1)
if elapsed >= 0.5:
    print(f"bat stalled for {elapsed:.2f}s (OSC 11 timeout?)", file=sys.stderr)
    sys.exit(1)
PY

  if [[ "$rc" -eq 0 ]]; then
    ok "bat highlights commands with --theme=ansi (no OSC query, no stall)"
  else
    fail "bat OSC query / latency check failed"
  fi
}

# ── 12. Makefile flow cleans up DOTFILES_RUN_DIR on exit ─────────────────────
test_makefile_flow_cleans_run_dir() {
  local d run_dir rc=0
  d="$(new_env cleanup)"
  cat >"$d/repo/deps.conf" <<'EOF'
[empty]
EOF

  (
    unset DOTFILES_RUN_DIR DOTFILES_INSTALL_LOG DOTFILES_BANNER_SHOWN
    export HOME="$d/home" XDG_STATE_HOME="$d/state"
    export MANIFEST_FILE="$d/repo/deps.conf" DOTFILES_SECTIONS_FILE=""
    # Exact sequence Makefile's `install:` target runs in one shell:
    # shellcheck source=../lib/run.sh
    source "$ROOT/lib/run.sh"
    install_ui_init
    trap 'install_ui_cleanup' EXIT
    printf '%s\n' "$DOTFILES_RUN_DIR" >"$d/run_dir_path"
    run_install >/dev/null
    install_ui_render_summary >/dev/null
  ) || rc=$?

  run_dir="$(cat "$d/run_dir_path" 2>/dev/null || true)"
  if [[ "$rc" -eq 0 && -n "$run_dir" && ! -d "$run_dir" ]]; then
    ok "Makefile install flow removes DOTFILES_RUN_DIR on exit (no leaked temp dir)"
  else
    fail "DOTFILES_RUN_DIR leaked or flow failed (rc=$rc, dir=$run_dir)"
  fi
}

# ── 13. Panel rule width follows /dev/tty on narrow (55-col) terminals ───────
test_narrow_pty_panel_width() {
  local d rc=0
  d="$(new_env narrow_pty)"
  mkdir -p "$d/repo/cfg"
  echo hi >"$d/repo/cfg/app.conf"
  cat >"$d/repo/deps.conf" <<'EOF'
[app]
link  cfg/app.conf  ~/.app.conf
EOF

  python3 - "$ROOT" "$d" <<'PY' || rc=$?
import os, pty, fcntl, termios, struct, select, subprocess, sys, re

root, d = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 55, 0, 0))
env = os.environ.copy()
for k in ("DOTFILES_RUN_DIR", "DOTFILES_INSTALL_LOG", "DOTFILES_BANNER_SHOWN", "NO_COLOR"):
    env.pop(k, None)
env.update({
    "TERM": "xterm-256color",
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
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            chunk = os.read(master, 4096)
            if not chunk:
                break
            out.extend(chunk)
        except OSError:
            break
    elif p.poll() is not None:
        break
ret = p.wait()
os.close(master)
text = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", out.decode("utf-8", errors="replace"))
rules = [line.strip("\r") for line in text.splitlines() if line.startswith("─── ")]
if ret != 0 or not rules:
    print(f"ret={ret}, rules={rules!r}", file=sys.stderr)
    sys.exit(1)
for rline in rules:
    if len(rline) != 55:
        print(f"expected rule width 55, got {len(rline)}: {rline!r}", file=sys.stderr)
        sys.exit(1)
PY

  if [[ "$rc" -eq 0 ]]; then
    ok "panel rules adapt to 55-column PTY width instead of hardcoding 76"
  else
    fail "narrow PTY panel width check failed"
  fi
}

echo "Running install results tests..."
test_err_marker_exit_zero
test_hook_fails_tail
test_resolved_warnings_dropped
test_failed_backup
test_repo_links_first
test_unboxed_commands_and_ci_stream
test_standalone_plugins_run
test_provenance_warning_kept
test_wezterm_warning_marker
test_sudo_prime_inside_tool_loop
test_sudo_prime_no_tty_posix
test_bat_no_osc_query
test_makefile_flow_cleans_run_dir
test_narrow_pty_panel_width

echo ""
echo "Results: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
