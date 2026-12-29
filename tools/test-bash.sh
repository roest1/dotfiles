#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for the [bash] commands ───────────────────────────────────────────
#
# Runs the commands and checks what they did, the ones that delete, kill or write
# first. Scratch $HOME, throwaway git repos, ports the kernel picks, no network.
# Needs fuser, ss and python3 besides what [bash] installs; a missing one is a
# failure, because a skipped test reads as a passing one.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
PIDS=()
cleanup() {
  (( ${#PIDS[@]} == 0 )) || kill "${PIDS[@]}" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }
# is <name> <got> <want>
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1" "got:  $2"$'\n'"want: $3"; fi; }
# has / hasnt <name> <text> <string>
has() { if [[ "$2" == *"$3"* ]]; then ok "$1"; else fail "$1" "$2"; fi; }
hasnt() { if [[ "$2" != *"$3"* ]]; then ok "$1"; else fail "$1" "$2"; fi; }
fails() { if (( RC != 0 )); then ok "$1"; else fail "$1" "exit 0: $OUT"; fi; }

for t in fuser ss python3 rg zstd git jq; do
  command -v "$t" >/dev/null || { echo "test-bash: $t is missing" >&2; exit 1; }
done

unset XDG_CONFIG_HOME XDG_DATA_HOME CDPATH
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --file "$GIT_CONFIG_GLOBAL" user.name test
git config --file "$GIT_CONFIG_GLOBAL" user.email test@example.invalid
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

# run <dir> <command line>: as typed at a prompt there, aliases included. Sets OUT and RC.
run() {
  RC=0
  OUT="$(cd "$1" && bash -c '
    shopt -s expand_aliases
    source "$1/bash/bash_productivity"; source "$1/bash/bash_git"; source "$1/bash/bash_github"
    eval "$2"' _ "$ROOT" "$2" 2>&1 </dev/null)" || RC=$?
}

# ── gprune: deletes branches whose remote is gone, and says what that loses ──
echo "gprune"
commit() { echo "$2" >>"$1/$3"; git -C "$1" add -A; git -C "$1" commit -qm "$2"; }
branches() { git -C "$TMP/work" for-each-ref --format='%(refname:short)' refs/heads | paste -sd' '; }

# `hub` does what GitHub does: merges, and deletes the branch. `work` only ever
# fetches, so its own main stays behind, as it is when gprune gets typed.
prune_repo() {
  rm -rf "$TMP/remote.git" "$TMP/work" "$TMP/hub"
  git init -q --bare "$TMP/remote.git"
  git clone -q "$TMP/remote.git" "$TMP/work" 2>/dev/null
  commit "$TMP/work" base base.txt
  git -C "$TMP/work" push -q -u origin main
  local b
  for b in merged squashed unmerged merged-then-more; do
    git -C "$TMP/work" switch -q -c "$b" main
    commit "$TMP/work" "$b one" "$b.txt"
    commit "$TMP/work" "$b two" "$b.txt"
    git -C "$TMP/work" push -q -u origin "$b"
  done
  commit "$TMP/work" "never pushed" merged-then-more.txt
  git -C "$TMP/work" switch -q -c no-upstream main
  commit "$TMP/work" "local work" local.txt
  git -C "$TMP/work" switch -q main

  git clone -q "$TMP/remote.git" "$TMP/hub"
  git -C "$TMP/hub" merge -q --no-ff -m "merge" origin/merged
  git -C "$TMP/hub" merge -q --no-ff -m "merge" origin/merged-then-more
  git -C "$TMP/hub" merge -q --squash origin/squashed >/dev/null 2>&1
  git -C "$TMP/hub" commit -qm "squashed (#1)"
  commit "$TMP/hub" "main moves on" base.txt
  git -C "$TMP/hub" push -q origin main
  git -C "$TMP/hub" push -q origin --delete merged squashed unmerged merged-then-more
}

line() { grep -E "^  $1( |\$)" <<<"$OUT" || true; }

prune_repo
run "$TMP/work" 'gprune <<<n'
is "n deletes nothing" "$(branches)" "main merged merged-then-more no-upstream squashed unmerged"
is "a merged branch is listed plain" "$(line merged)" "  merged"
is "and a squash-merged one" "$(line squashed)" "  squashed"
has "an unmerged one says what goes with it" "$(line unmerged)" "2 commits, latest: unmerged two"
has "and only what no remote has" "$(line merged-then-more)" "1 commit, latest: never pushed"
run "$TMP/work" 'gprune <<<y'
is "y deletes them all, never a branch that had no remote" "$(branches)" "main no-upstream"
run "$TMP/work" 'gprune -y'
has "a second run finds nothing" "$OUT" "No stale branches"

prune_repo
run "$TMP/work" 'gprune -y'
is "-y keeps the ones with commits on no remote" "$(branches)" "main merged-then-more no-upstream unmerged"
has "and names them" "$OUT" "Kept: merged-then-more unmerged."
run "$TMP/work" 'gprune -y'
is "a second -y, with only those left, is fine" "$RC $(branches)" "0 main merged-then-more no-upstream unmerged"
prune_repo
run "$TMP/work" 'gprune --force'
is "an unknown flag is a usage error" "$RC" 2
is "and deletes nothing" "$(branches)" "main merged merged-then-more no-upstream squashed unmerged"

# ── killport: the listener, never a client of the same port ──────────────────
echo "killport, ports"
cat >"$TMP/listen.py" <<'PY'
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", int(sys.argv[2]) if len(sys.argv) > 2 else 0)); s.listen()
open(sys.argv[1], "w").write(str(s.getsockname()[1]) + "\n")
held = []
while True: held.append(s.accept())
PY
cat >"$TMP/connect.py" <<'PY'
import socket, sys, time
c = socket.create_connection(("127.0.0.1", int(sys.argv[2])))
open(sys.argv[1], "w").write("up\n")
time.sleep(60)
PY
wait_for() { local i; for (( i = 0; i < 100; i++ )); do [[ -s "$1" ]] && return; sleep 0.05; done; echo "test-bash: $1 never came up" >&2; exit 1; }

(cd "$TMP" && exec python3 "$TMP/listen.py" "$TMP/port") & SERVER=$!; PIDS+=("$SERVER"); wait_for "$TMP/port"
PORT="$(cat "$TMP/port")"
python3 "$TMP/connect.py" "$TMP/client" "$PORT" & CLIENT=$!; PIDS+=("$CLIENT"); wait_for "$TMP/client"

run "$TMP" "ports $PORT"
has "ports shows the listener" "$OUT" "$PORT"
has "ports <num> shows PID" "$OUT" " $SERVER "
has "ports <num> shows command line" "$OUT" "listen.py"
has "ports <num> shows working directory" "$OUT" "$TMP"
has "ports <num> shows established connection count" "$OUT" "127.0.0.1:$PORT  1 "
hasnt "ports <num> does not print raw ss users:((" "$OUT" "users:(("
# A prefix of a listening port is another port. The kernel picks five digits here.
run "$TMP" "ports ${PORT%?}"
hasnt "ports does not match a longer port" "$OUT" "$PORT"
fails "and fails when nothing is there"

run "$TMP" "killport $PORT"
code=0; wait "$SERVER" || code=$?
is "killport stops the listener with TERM" "$code" 143
if kill -0 "$CLIENT" 2>/dev/null; then ok "and leaves a client of that port alone"; else fail "and leaves a client of that port alone"; fi
# The client still holds its end of the connection, and is not serving anything.
run "$TMP" "ports $PORT"
fails "ports does not count that client"

cat >"$TMP/udp.py" <<'PY'
import socket, sys, time
s = socket.socket(type=socket.SOCK_DGRAM); s.bind(("127.0.0.1", 0))
open(sys.argv[1], "w").write(str(s.getsockname()[1]) + "\n")
time.sleep(60)
PY
python3 "$TMP/udp.py" "$TMP/udp" & PIDS+=("$!"); wait_for "$TMP/udp"
run "$TMP" "ports $(cat "$TMP/udp")"
has "ports shows a UDP server" "$OUT" python3
has "and who runs it" "$OUT" " $(id -un) "
has "UDP has - for CONNS" "$OUT" "UNCONN  127.0.0.1:$(cat "$TMP/udp")  - "

# The list, from a made-up machine: the real one's ports are not known here.
cat >"$TMP/ss" <<'SS'
LISTEN 0 128 0.0.0.0:22 0.0.0.0:* ino:1 sk:1 cgroup:/system.slice/sshd.service <->
LISTEN 0 128 [::]:22 [::]:* ino:2 sk:2 cgroup:/system.slice/sshd.service v6only:1 <->
LISTEN 0 128 127.0.0.1:631 0.0.0.0:* ino:3 sk:3 cgroup:/system.slice/system-cups.slice/cups.service <->
LISTEN 0 128 10.9.8.7:443 0.0.0.0:* uid:962 ino:4 sk:4 cgroup:/system.slice/caddy.service <->
LISTEN 0 128 [fd00::1]%vpn0:8443 [::]:* ino:5 sk:5 cgroup:/system.slice/vpn.service <->
LISTEN 0 128 10.9.8.7:9443 0.0.0.0:* uid:963 ino:13 sk:13 cgroup:/system.slice/wiki.service <->
LISTEN 0 128 127.0.0.1:4100 0.0.0.0:* uid:1000 ino:6 sk:6 cgroup:/user.slice/user-1000.slice/user@1000.service/init.scope <->
LISTEN 0 128 127.0.0.1:9005 0.0.0.0:* users:(("node",pid=9,fd=5)) uid:1000 ino:7 sk:7 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
LISTEN 0 128 127.0.0.1:9001 0.0.0.0:* users:(("node",pid=9,fd=1)) uid:1000 ino:8 sk:8 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
LISTEN 0 128 127.0.0.1:9002 0.0.0.0:* users:(("node",pid=9,fd=2)) uid:1000 ino:9 sk:9 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
LISTEN 0 128 127.0.0.1:9003 0.0.0.0:* users:(("node",pid=9,fd=3)) uid:1000 ino:10 sk:10 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
LISTEN 0 128 127.0.0.1:9004 0.0.0.0:* users:(("node",pid=9,fd=4)) uid:1000 ino:11 sk:11 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
LISTEN 0 128 *:7000 *:* ino:12 sk:12 <->
SS
FAKE="ss() { cat '$TMP/ss'; }; ip() { echo '2: lan0 inet 10.9.8.7/24 scope global lan0'; }; systemctl() { echo '127.0.0.1:4100 page.socket page.service'; }"
run "$TMP" "$FAKE; ports"
is "ports lists each program once, widest reach first" "$OUT" "\
REACHABLE FROM  SERVICE  PROCESS  PORTS
any network     sshd     -        22
any network     (root)   -        7000
lan0            caddy    -        443
lan0            wiki     -        9443
vpn0            vpn      -        8443
this machine    cups     -        631
this machine    page     -        4100
this machine    my-app   node     9001, 9002, 9003, 9004, +1 more"
hasnt "ports emits no ANSI color when not a terminal" "$OUT" $'\033['
run "$TMP" "ss() { :; }; ports"
fails "and fails when nothing is listening"
run "$TMP" "ports --bogus"
is "ports rejects unknown flags with exit 2" "$RC" 2

# Multiple processes in one service, long/app/container service names, and ports -a (UDP + PIDs + all ports).
cat >"$TMP/ss-extra" <<'SS'
LISTEN 0 128 127.0.0.1:18081 0.0.0.0:* users:(("python3",pid=201,fd=3)) uid:1000 ino:21 sk:21 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/agent\x2dtui.service <->
LISTEN 0 128 127.0.0.1:18082 0.0.0.0:* users:(("python3",pid=202,fd=3)) uid:1000 ino:22 sk:22 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/agent\x2dtui.service <->
LISTEN 0 128 127.0.0.1:3001 0.0.0.0:* users:(("wezterm",pid=301,fd=4)) uid:1000 ino:23 sk:23 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/app-gnome-org.wezfurlong.wezterm-1579826.scope <->
LISTEN 0 128 127.0.0.1:47989 0.0.0.0:* users:(("sunshine",pid=302,fd=4)) uid:1000 ino:24 sk:24 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/app-dev.lizardbyte.app.Sunshine.service <->
LISTEN 0 128 127.0.0.1:5001 0.0.0.0:* users:(("bash",pid=303,fd=4)) uid:1000 ino:25 sk:25 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/vte-spawn-12345678-1234-5678-9abc-1234567890ab.scope <->
LISTEN 0 128 127.0.0.1:5002 0.0.0.0:* ino:26 sk:26 cgroup:/machine.slice/libpod-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef.scope <->
LISTEN 0 128 127.0.0.1:5003 0.0.0.0:* ino:27 sk:27 cgroup:/system.slice/very-long-custom-daemon-name-here.service <->
SS
run "$TMP" "ss() { cat '$TMP/ss-extra'; }; ip() { :; }; ports"
is "ports shortens app/vte/libpod/long service names and counts multi-PID processes" "$OUT" "\
REACHABLE FROM  SERVICE               PROCESS      PORTS
this machine    wezterm               wezterm      3001
this machine    vte-spawn-12345678    bash         5001
this machine    libpod-01234567       -            5002
this machine    very-long-custom-...  -            5003
this machine    agent-tui             python3 (2)  18081, 18082
this machine    Sunshine              sunshine     47989"

cat >"$TMP/ss-all" <<'SS'
udp UNCONN 0 0 0.0.0.0:5353 0.0.0.0:* uid:70 ino:30 sk:30 cgroup:/system.slice/avahi.service <->
udp UNCONN 0 0 [::]:5353 [::]:* uid:70 ino:31 sk:31 cgroup:/system.slice/avahi.service <->
tcp LISTEN 0 128 127.0.0.1:9001 0.0.0.0:* users:(("node",pid=9,fd=1)) uid:1000 ino:8 sk:8 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
tcp LISTEN 0 128 127.0.0.1:9002 0.0.0.0:* users:(("node",pid=9,fd=2)) uid:1000 ino:9 sk:9 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
tcp LISTEN 0 128 127.0.0.1:9003 0.0.0.0:* users:(("node",pid=9,fd=3)) uid:1000 ino:10 sk:10 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
tcp LISTEN 0 128 127.0.0.1:9004 0.0.0.0:* users:(("node",pid=9,fd=4)) uid:1000 ino:11 sk:11 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
tcp LISTEN 0 128 127.0.0.1:9005 0.0.0.0:* users:(("node",pid=9,fd=5)) uid:1000 ino:7 sk:7 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/my\x2dapp.service <->
tcp LISTEN 0 128 127.0.0.1:18081 0.0.0.0:* users:(("python3",pid=201,fd=3)) uid:1000 ino:21 sk:21 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/agent\x2dtui.service <->
tcp LISTEN 0 128 127.0.0.1:18082 0.0.0.0:* users:(("python3",pid=202,fd=3)) uid:1000 ino:22 sk:22 cgroup:/user.slice/user-1000.slice/user@1000.service/app.slice/agent\x2dtui.service <->
SS
run "$TMP" "ss() { cat '$TMP/ss-all'; }; ip() { :; }; ports -a"
is "ports -a shows UDP, PIDs, split processes and every port" "$OUT" "\
REACHABLE FROM  SERVICE    PROCESS  PID  PORTS
any network     avahi      -        -    5353/udp
this machine    my-app     node     9    9001, 9002, 9003, 9004, 9005
this machine    agent-tui  python3  201  18081
this machine    agent-tui  python3  202  18082"

# Names that shorten alike, and a socket shared by a server and its worker.
cat >"$TMP/ss-alike" <<'SS'
LISTEN 0 128 127.0.0.1:5001 0.0.0.0:* ino:1 sk:1 cgroup:/machine.slice/libpod-conmon-0123456789abcdef0123456789abcdef.scope <->
LISTEN 0 128 127.0.0.1:5002 0.0.0.0:* ino:2 sk:2 cgroup:/machine.slice/libpod-conmon-fedcba9876543210fedcba9876543210.scope <->
LISTEN 0 128 127.0.0.1:5003 0.0.0.0:* ino:3 sk:3 cgroup:/system.slice/acme-billing-worker-east.service <->
LISTEN 0 128 127.0.0.1:5004 0.0.0.0:* ino:4 sk:4 cgroup:/system.slice/acme-billing-worker-west.service <->
LISTEN 0 128 127.0.0.1:8000 0.0.0.0:* users:(("serve",pid=11,fd=3),("serve",pid=12,fd=3)) uid:1000 ino:5 sk:5 cgroup:/system.slice/web.service <->
LISTEN 0 128 127.0.0.1:8001 0.0.0.0:* users:(("a]b",pid=13,fd=3)) uid:1000 ino:6 sk:6 cgroup:/system.slice/web.service <->
SS
run "$TMP" "ss() { cat '$TMP/ss-alike'; }; ip() { :; }; ports"
is "ports keeps services apart whose short names match, and takes any process name" "$OUT" "\
REACHABLE FROM  SERVICE                 PROCESS    PORTS
this machine    libpod-conmon-01234567  -          5001
this machine    libpod-conmon-fedcba98  -          5002
this machine    acme-billing-work...    -          5003
this machine    acme-billing-work...    -          5004
this machine    web                     serve (2)  8000
this machine    web                     a]b        8001"

cat >"$TMP/ss-wide" <<'SS'
udp UNCONN 0 0 224.0.0.251:5353 0.0.0.0:* users:(("web",pid=21,fd=3)) uid:1000 ino:1 sk:1 cgroup:/system.slice/acme-billing-worker-east.service <->
udp UNCONN 0 0 [ff02::c]%lan0:3702 [::]:* users:(("web",pid=21,fd=4)) uid:1000 ino:2 sk:2 cgroup:/system.slice/acme-billing-worker-east.service <->
tcp LISTEN 0 128 127.0.0.1:8000 0.0.0.0:* users:(("serve",pid=11,fd=3),("serve",pid=12,fd=3)) uid:1000 ino:3 sk:3 cgroup:/system.slice/web.service <->
SS
run "$TMP" "ss() { cat '$TMP/ss-wide'; }; ip() { :; }; ports -a"
is "ports -a names multicast, whole services, and each process on a shared socket" "$OUT" "\
REACHABLE FROM  SERVICE                   PROCESS  PID  PORTS
multicast       acme-billing-worker-east  web      21   3702/udp, 5353/udp
this machine    web                       serve    11   8000
this machine    web                       serve    12   8000"
run "$TMP" "ports -a 3000"
is "ports -a with a port is a usage error, not the whole list" "$RC" 2

# Connections go to the listener on their own address, or to the wildcard of their family.
cat >"$TMP/ss-conns" <<'SS'
0 0 127.0.0.1:8000 127.0.0.1:50001
0 0 127.0.0.1:8000 127.0.0.1:50002
0 0 10.9.8.7%lan0:8000 10.9.8.9:50003
0 0 10.1.1.1:8000 10.1.1.2:50004
0 0 [fd00::1]:8000 [fd00::2]:50005
SS
cat >"$TMP/ss-8000" <<'SS'
tcp LISTEN 0 128 127.0.0.1:8000 0.0.0.0:* ino:1 sk:1 cgroup:/system.slice/acme-billing-worker-east.service <->
tcp LISTEN 0 128 10.9.8.7:8000 0.0.0.0:* ino:2 sk:2 cgroup:/system.slice/b.service <->
tcp LISTEN 0 128 0.0.0.0:8000 0.0.0.0:* ino:3 sk:3 cgroup:/system.slice/c.service <->
tcp LISTEN 0 128 [::]:8000 [::]:* ino:4 sk:4 cgroup:/system.slice/d.service <->
tcp LISTEN 0 128 127.0.0.2:8000 0.0.0.0:* ino:5 sk:5 cgroup:/system.slice/e.service <->
SS
run "$TMP" "ss() { case \"\$*\" in *established*) cat '$TMP/ss-conns' ;; *) cat '$TMP/ss-8000' ;; esac; }; ports 8000 | awk '{ print \$3, \$4, \$6 }'"
is "ports <num> counts connections per address, and names the whole service" "$OUT" "\
ADDRESS CONNS SERVICE
127.0.0.1:8000 2 acme-billing-worker-east
10.9.8.7:8000 1 b
0.0.0.0:8000 1 c
[::]:8000 1 d
127.0.0.2:8000 0 e"

# A real process: its command is a script of several lines, its folder only starts like $HOME.
mkdir -p "$HOME-too"
(cd "$HOME-too" && exec python3 -c 'import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
open(sys.argv[1], "w").write(str(s.getsockname()[1]) + "\n")
time.sleep(60)' "$TMP/multi") & PIDS+=("$!"); wait_for "$TMP/multi"
run "$TMP" "ports $(cat "$TMP/multi")"
is "ports <num> keeps a multi-line command on one line" "$(wc -l <<<"$OUT")" 2
has "and shows a folder beside \$HOME whole" "$OUT" " $HOME-too "

# Color on a TTY: yellow for any network, cyan for one interface, dim for this machine; never red or green.
# From $TMP, as `run` does: in the repo its mise.toml makes a mise shim download the tool.
# Only from the header down is ports' own.
tty_ports() {
  (cd "$TMP" && env -u NO_COLOR TERM=xterm-256color DOTFILES_ROOT="$ROOT" "$@" \
    CMD="source '$ROOT/bash/bash_productivity'; $FAKE; ports" python3 -c '
import os, pty
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", os.environ["CMD"]])
out = b""
while True:
    try: chunk = os.read(fd, 4096)
    except OSError: break
    if not chunk: break
    out += chunk
os.waitpid(pid, 0)
print(out.decode("utf-8", "replace"), end="")') | sed -n '/REACHABLE FROM/,$p'
}
TTY_OUT=$(tty_ports)
has "TTY output colors any network yellow" "$TTY_OUT" $'\033[33many network'
has "TTY output colors an interface cyan" "$TTY_OUT" $'\033[36mlan0'
has "TTY output colors this machine dim" "$TTY_OUT" $'\033[38;5;242mthis machine'
hasnt "TTY output never uses red" "$TTY_OUT" $'\033[31m'
hasnt "TTY output never uses green" "$TTY_OUT" $'\033[32m'
TTY_OUT=$(tty_ports NO_COLOR=1)
has "with NO_COLOR a terminal still gets the list" "$TTY_OUT" "any network"
hasnt "and no color" "$TTY_OUT" $'\033['

# ── extract ──────────────────────────────────────────────────────────────────
echo "extract"
X="$TMP/x"; mkdir -p "$X/src" "$X/stubs"
# Which tool each suffix reaches: every tool is a stub that writes down its name.
for t in tar xz zstd bunzip2 unrar gunzip unxz unzstd unzip uncompress 7z; do
  # shellcheck disable=SC2016  # $STUB_LOG is for the stub to expand
  printf '#!/bin/sh\necho "%s" >>"$STUB_LOG"\n' "$t" >"$X/stubs/$t"; chmod +x "$X/stubs/$t"
done
while read -r suffix tools; do
  : >"$X/a.$suffix"; rm -f "$X/log"
  run "$X" "PATH=$X/stubs:\$PATH STUB_LOG=$X/log; export STUB_LOG; extract a.$suffix"
  is ".$suffix" "$(sort "$X/log" | paste -sd' ')" "$tools"
done <<'EOF'
tar tar
tar.gz tar
tgz tar
tar.bz2 tar
tbz2 tar
tar.xz tar xz
txz tar xz
tar.zst tar zstd
tzst tar zstd
gz gunzip
bz2 bunzip2
xz unxz
zst unzstd
zip unzip
rar unrar
7z 7z
Z uncompress
EOF
# And for real, through tar and through a pipe.
echo hello >"$X/src/file"
tar -C "$X" -czf "$X/real.tar.gz" src
tar -C "$X" -cf - src | zstd -q -o "$X/real.tar.zst"
for a in real.tar.gz real.tar.zst; do
  rm -rf "$X/out"; mkdir "$X/out"
  run "$X/out" "extract ../$a"
  is "$a unpacks into the current directory" "$RC $(cat "$X/out/src/file" 2>&1)" "0 hello"
done
run "$X" "extract nothing.tar.gz";  fails "a missing file fails"
: >"$X/a.txt"
run "$X" "extract a.txt";           fails "an unknown suffix fails"
echo junk >"$X/bad.tar.zst"
run "$X" "extract bad.tar.zst";     fails "a broken archive fails"

# ── mkcd, back ───────────────────────────────────────────────────────────────
echo "mkcd, back"
D="$TMP/d"; mkdir -p "$D/a/b/c"; : >"$D/file"
# shellcheck disable=SC2016  # for the shell under test to expand
{
run "$D" 'mkcd new/deep && echo "$PWD"';        is "mkcd makes the path and goes there" "$OUT" "$D/new/deep"
run "$D" 'mkcd file/x';                         fails "mkcd fails when it cannot"
run "$D" 'mkcd file/x 2>/dev/null; echo "$PWD"'; is "and stays put" "$OUT" "$D"
run "$D/a/b/c" 'back && echo "$PWD"';           is "back goes up one" "$OUT" "$D/a/b"
run "$D/a/b/c" 'back 3 && echo "$PWD"';         is "back 3 goes up three" "$OUT" "$D"
run "$D/a/b/c" 'back abc';                      fails "back abc fails"
run "$D/a/b/c" 'back abc 2>/dev/null; echo "$PWD"'; is "and stays put" "$OUT" "$D/a/b/c"
}

# ── alert ────────────────────────────────────────────────────────────────────
echo "alert"
# bashrc does far more than define it, so take the one function.
sed -n '/^alert() {/,/^}/p' "$ROOT/bash/bashrc" >"$TMP/alert.bash"
alert_icon() {
  bash -c 'source "$1"; notify-send() { printf "%s\n" "$@"; }; eval "$2"; alert' _ "$TMP/alert.bash" "$1" \
    | grep -xE 'terminal|error' || true
}
is "after a success" "$(alert_icon true)" terminal
is "after a failure" "$(alert_icon false)" error

# ── pw, _copy_secret ─────────────────────────────────────────────────────────
echo "pw"
P="$TMP/pw"; mkdir -p "$P/bin"
# shellcheck disable=SC2016  # for the stub to expand
printf '#!/bin/bash\n[[ $3 == stored ]] && printf s3cret\n' >"$P/bin/secret-tool"
printf '#!/bin/bash\necho "args: $*" >"%s/args"; cat >"%s/clip"\n' "$P" "$P" >"$P/bin/wl-copy"
chmod +x "$P/bin/"*
cmds='a-vpn() { _copy_secret stored; }; b-root() { _copy_secret stored "Copied, paste it at the prompt."; }; gone() { _copy_secret nope; }; other() { :; }'
pw_run() { rm -f "$P/clip" "$P/args"; run "$P" "PATH='$P/bin':\$PATH; $1"; }
pw_run "$cmds; a-vpn";   is "copies the password" "$(cat "$P/clip")" s3cret
is "for one paste, without a newline" "$(cat "$P/args")" "args: -n -o"
is "says which command copied" "$OUT" "Copied a-vpn. It pastes once."
pw_run "$cmds; b-root";  is "or says its own message" "$OUT" "Copied, paste it at the prompt."
pw_run "$cmds; gone";    fails "a password that is not stored fails"
has "and is named" "$OUT" "gone: no password named 'nope'"
is "and leaves the clipboard alone" "$(ls "$P")" bin
pw_run "$cmds; pw vpn";  is "pw runs a single match at once" "$OUT" "Copied a-vpn. It pastes once."
pw_run "$cmds; pw other"; fails "pw offers only password commands"
pw_run "pw";             has "pw with no commands says how to add one" "$OUT" "bash_local.example"

# pw_keys <pw command line> <key>...: the list on a real terminal, a key at a time.
cat >"$TMP/keys.py" <<'PY'
import fcntl, os, pty, re, select, struct, sys, termios, time
# fzf asks the terminal these as it starts, and loses keys until each has its answer.
ASKS = re.compile(rb"\x1b\[6n|\x1b\[\?(\d+)\$p")
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", sys.argv[1]])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
def drain(quiet, limit):
    """Read until nothing came for `quiet` seconds. False once the program is gone."""
    end = last = time.monotonic()
    end += limit
    seen = False
    while time.monotonic() < end and not (seen and time.monotonic() - last > quiet):
        if select.select([fd], [], [], 0.05)[0]:
            try:
                data = os.read(fd, 65536)
            except OSError:
                return False
            if not data:
                return False
            for ask in ASKS.finditer(data):
                os.write(fd, b"\x1b[?%s;2$y" % ask[1] if ask[1] else b"\x1b[1;1R")
            seen, last = True, time.monotonic()
    return True
alive = drain(0.5, 15)
for key in sys.argv[2:]:
    if not alive:
        break
    os.write(fd, {"enter": b"\r", "esc": b"\x1b"}.get(key, key.encode()))
    alive = drain(0.3, 1)
if alive and drain(0.3, 3):
    os.kill(pid, 9)
    os.waitpid(pid, 0)
    sys.exit(124)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
pw_keys() {
  local line="$1"; shift
  rm -f "$P/picked"; RC=0
  TERM=xterm-256color FZF_DEFAULT_OPTS='' python3 "$TMP/keys.py" "source '$ROOT/bash/bash_productivity'
    _copy_secret() { echo \"\${FUNCNAME[1]}\" >'$P/picked'; }
    a-vpn() { _copy_secret x; }; b-root() { _copy_secret x; }; c-vpn() { _copy_secret x; }; jk-mail() { _copy_secret x; }
    $line" "$@" >/dev/null || RC=$?
  PICKED="$(cat "$P/picked" 2>/dev/null || true)"
}
pw_keys pw j j k enter;           is "j and k move in pw's list" "$PICKED" b-root
pw_keys pw v p n j enter;         is "another letter does nothing" "$PICKED" b-root
pw_keys pw / j k enter;           is "after / they are search text" "$PICKED" jk-mail
pw_keys pw / v p esc j enter;     is "Esc leaves the search, with the whole list back" "$PICKED" b-root
pw_keys "pw vpn" j enter;         is "pw vpn moves among the matches only" "$PICKED" c-vpn
pw_keys pw esc;                   is "Esc in the list copies nothing" "$RC:$PICKED" "130:"
pw_keys pw / v esc esc;           is "nor does Esc twice from a search" "$RC:$PICKED" "130:"

# ── findword ─────────────────────────────────────────────────────────────────
echo "findword"
W="$TMP/w"; mkdir -p "$W/src" "$W/dist" "$W/cov" "$W/node_modules"
echo "Token here"     >"$W/src/upper.txt"
echo "token here"     >"$W/src/lower.txt"
echo "tokens here"    >"$W/src/longer.txt"
for d in dist cov node_modules; do echo "token" >"$W/$d/skip.txt"; done
run "$W" "findword token -I 'dist|cov'"
has "finds the word" "$OUT" lower.txt
has "a lowercase search ignores case" "$OUT" upper.txt
hasnt "whole words only" "$OUT" longer.txt
hasnt "-I excludes every directory in the list, and node_modules always" "$OUT" skip.txt
run "$W" "findword token";       has "without -I those directories are searched" "$OUT" dist
run "$W" "findword Token";       hasnt "a capital makes it case-sensitive" "$OUT" lower.txt
run "$W" "findword token --nope"; fails "an unknown flag fails"
run "$W" "findword";             fails "no word fails"

# ── gha ──────────────────────────────────────────────────────────────────────
echo "gha"
G="$TMP/gha"; mkdir -p "$G/bin"
git init -q "$G/repo"; commit "$G/repo" one f
# As GitHub answers: 30 checks unless per_page says more, 100 at most, the next page
# only with --paginate, each page its own JSON document. $GH_FAIL is an error's body,
# printed to stdout with exit 1, as gh does.
cat >"$G/bin/gh" <<'SH'
#!/usr/bin/env bash
[[ $1 == repo ]] && { echo o/r; exit; }
[[ -z ${GH_FAIL+set} ]] || { printf '%s' "$GH_FAIL"; exit 1; }
per=30 all=0
for a in "$@"; do
  [[ $a == --paginate ]] && all=1
  [[ $a =~ per_page=([0-9]+) ]] && per=${BASH_REMATCH[1]}
done
(( per <= 100 )) || per=100
jq -c --argjson per "$per" --argjson all "$all" '
  .check_runs as $r | ($r | length) as $n
  | range(0; if $all == 1 then $n else 1 end; $per)
  | {total_count: $n, check_runs: $r[.:. + $per]}' "$GH_CHECKS"
SH
chmod +x "$G/bin/gh"
# checks <conclusion>...: what HEAD's checks are, named c1, c2, ...
checks() {
  printf '%s\n' "$@" | jq -Rn '{check_runs: [inputs | {name: "c\(input_line_number)", status: "completed",
    conclusion: ., started_at: null, completed_at: null, html_url: "u"}]}' >"$G/checks"
}
gha_run() { run "$G/repo" "export PATH='$G/bin':\$PATH GH_CHECKS='$G/checks'; $1"; }
mapfile -t green < <(printf 'success\n%.0s' {1..120})
checks "${green[@]:0:35}" failure
gha_run gha;                     has "a failure past the 30th check is listed" "$OUT" "❌"$'\t'"c36"
checks "${green[@]}" failure
gha_run gha;                     has "and past the 100th" "$OUT" "❌"$'\t'"c121"
is "with every check once" "$(wc -l <<<"$OUT")" 121
checks success timed_out cancelled skipped neutral
gha_run gha
is "a check that timed out or was cancelled is a failure" "$(cut -f1 <<<"$OUT" | paste -sd' ')" "✅ ❌ ❌ ⏭ ❓"
gha_run "GH_FAIL='{\"message\":\"Bad credentials\",\"status\":\"401\"}' gha"
fails "an error from GitHub fails"
is "and says what it was" "$OUT" "❌ Could not read the checks: Bad credentials"
gha_run "GH_FAIL='' gha";        has "as does no answer" "$RC $OUT" "1 ❌ Could not read the checks: no answer"
gha_run "GH_FAIL='{\"message\":\"No commit found\",\"status\":\"422\"}' gha"
has "a commit not pushed yet has no checks, and is no error" "$RC $OUT" "0 No checks reported for HEAD"

# ── The time helpers behind gha ──────────────────────────────────────────────
echo "gha's time helpers"
ago() { run "$TMP" "_gha_ago '$(date -d "$1" -Iseconds)'"; echo "$OUT"; }
is "now" "$(ago '5 seconds ago')" now
is "minutes" "$(ago '150 seconds ago')" 2m
is "hours" "$(ago '5 hours ago')" 5h
is "days" "$(ago '73 hours ago')" 3d
is "weeks" "$(ago '360 hours ago')" 2w
dur() { run "$TMP" "_gha_duration $1 $2"; echo "$OUT"; }
is "under a minute" "$(dur 2026-01-01T00:00:00Z 2026-01-01T00:00:08Z)" 8s
is "over a minute" "$(dur 2026-01-01T00:00:00Z 2026-01-01T00:02:15Z)" 2m15s
is "an end before its start is nothing" "$(dur 2026-01-01T00:00:08Z 2026-01-01T00:00:00Z)" ""

# ── tz: what it reads, prints and refuses. The conversion is zoneinfo's, not tested here ──
echo "tz"
# Your zone is Eastern here, and no file names others.
tz_run() { run "$TMP" "TZ=America/New_York '$ROOT/bash/tz' $1"; }
tz_run 2026-12-24T19:36Z;           is "a log's UTC, in your zone" "$OUT" "2:36 PM EST (19:36 UTC)"
tz_run "'2026-12-24 19:36 UTC'";    is "quoted as one argument" "$OUT" "2:36 PM EST (19:36 UTC)"
tz_run "2026-12-24 14:36:05 -0500 utc"
is "git's own format, without its seconds" "$OUT" "19:36 UTC (2:36 PM UTC-05:00)"
tz_run 2026-12-24T19:36:59.999Z;    is "a fraction is dropped, not rounded up" "$OUT" "2:36 PM EST (19:36 UTC)"
tz_run "2026-12-24T02:00Z"
is "both dates when they differ" "$OUT" "Wed Dec 23, 9:00 PM EST (Thu Dec 24, 02:00 UTC)"
tz_run "2026-07-01 3pm chicago tokyo new york"
is "several places, one of two words" "$OUT" $'Chicago   3:00 PM CDT\nTokyo     5:00 AM JST  Thu Jul 2\nNew York  4:00 PM EDT'
tz_run "2026-07-01 9:00 egypt utc"; is "a zone that ends like an abbreviation" "$OUT" "06:00 UTC (9:00 AM EEST)"
tz_run "2026-03-08 2:30am chicago"; fails "a time the clocks skipped fails"
has "and says so" "$OUT" "did not happen in Chicago"
tz_run "2026-11-01 1:30am chicago utc"
is "a time that happened twice gives both" "$(tail -n +2 <<<"$OUT")" $'06:30 UTC (1:30 AM CDT)\n07:30 UTC (1:30 AM CST)'
tz_run "2026-12-24 19:36";          fails "a time with no zone fails"
has "and asks for one" "$OUT" "which zone"
tz_run "3pm Chicgo";                fails "a misspelled city fails"
has "and suggests the right one" "$OUT" "did you mean Chicago?"
tz_run "3pm CST";                   fails "an ambiguous abbreviation fails"
tz_run "2026-02-29 15:00 utc";      fails "a day that does not exist fails"
tz_run "2011-12-30 12:00 apia utc"
has "a day the clocks skipped names the next one" "$OUT" "it would be Sat Dec 31, 12:00 PM"
tz_run "3pm +05:75 utc";            fails "an offset with 75 minutes fails"
tz_run "0001-01-01 00:00 tokyo";    fails "a date before year 1 elsewhere fails"
hasnt "with a message, not a traceback" "$OUT" "Traceback"
mkdir -p "$HOME/.config/dotfiles"
printf '%s\n' '# mine' 'boston America/New_York' 'Asia/Tokyo' >"$HOME/.config/dotfiles/tz"
run "$TMP" "TZ=UTC '$ROOT/bash/tz' 2026-12-24T19:36Z"
is "the file's first zone is yours, not the machine's" "$OUT" "2:36 PM EST (19:36 UTC)"
tz_run "2026-12-24 3pm boston utc"; is "and its names are places" "$OUT" "20:00 UTC (3:00 PM EST)"
tz_run now;                         is "now lists the file's zones" "$(awk '{print $1}' <<<"$OUT" | paste -sd' ')" "boston Tokyo"
rm "$HOME/.config/dotfiles/tz"

echo
if (( FAIL )); then echo "$FAIL failed, $PASS passed" >&2; exit 1; fi
echo "ALL PASS ($PASS)"
