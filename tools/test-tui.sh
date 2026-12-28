#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for tui/deps.sh and cargo_install_clone ───────────────────────────────────────────────────
#
# When it builds, when it skips, and when it deletes target/. A wrong skip is the
# expensive mistake: it leaves an old program in place and prints ✅. A stand-in
# cargo, scratch crates and a scratch $HOME, so nothing compiles and no network.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }
# is <name> <got> <want>
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1" "got:  $2"$'\n'"want: $3"; fi; }

unset CARGO_HOME CARGO_INSTALL_ROOT XDG_STATE_HOME
export HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
T="$TMP/repo/tui"
BIN="$HOME/.cargo/bin"
mkdir -p "$HOME" "$T" "$TMP/bin"
cp -r "$ROOT/lib" "$TMP/repo/lib"
cp "$ROOT/tui/deps.sh" "$T/deps.sh"

# The crates the real script names, so a new one is covered with no edit here.
# shellcheck disable=SC2207
crates=($(sed -nE 's/^crates=\((.*)\)$/\1/p' "$T/deps.sh"))
first="${crates[0]}"
for c in "${crates[@]}"; do
  mkdir "$T/$c"
  echo one >"$T/$c/Cargo.toml"
  echo target/ >"$T/$c/.gitignore"
  git -C "$T/$c" init -q
done
commit() { git -C "$T/$1" add -A; git -C "$T/$1" -c user.name=t -c user.email=t@t commit -qm "$2"; }
for c in "${crates[@]}"; do commit "$c" one; done

# Writes the crate's Cargo.toml as its "binary", leaves a target/, and notes the build.
cat >"$TMP/bin/cargo" <<'SH'
#!/usr/bin/env bash
[[ "$1" == install && "$2" != --list ]] || exit 0
src="${!#}"
mkdir -p "$src/target" "$HOME/.cargo/bin"
[[ ! -e "$HOME/broken" ]] || { echo "error: it does not compile"; exit 101; }
cp "$src/Cargo.toml" "$HOME/.cargo/bin/${src##*/}"
echo "${src##*/}" >>"$HOME/builds"
SH
printf '#!/bin/sh\n' >"$TMP/bin/cc"
chmod +x "$TMP/bin/cargo" "$TMP/bin/cc"

# Runs it, and leaves what was built in $built and how it ended in $rc.
run() {
  rm -f "$HOME/builds"; rc=0
  PATH="$TMP/bin:$PATH" bash "$T/deps.sh" >"$TMP/out" 2>&1 || rc=$?
  built="$(paste -sd' ' "$HOME/builds" 2>/dev/null || true)"
}
targets() { find "$T" -name target | wc -l; }

run
is "a first install builds every crate" "$built" "${crates[*]}"
is "and leaves no target/" "$(targets)" 0

run
is "the same commits build nothing" "$built" ""
is "and still say so, crate by crate" "$(grep -c '✅' "$TMP/out")" "${#crates[@]}"

echo two >"$T/$first/Cargo.toml"; commit "$first" two
run
is "a new commit builds that crate only" "$built" "$first"
is "and installs it" "$(cat "$BIN/$first")" two

git -C "$T/$first" checkout -q HEAD~1
run
is "going back a commit builds it again" "$built $(cat "$BIN/$first")" "$first one"

rm "$BIN/$first"
run
is "a removed binary is built again" "$built" "$first"

echo other >"$BIN/$first"
run
is "a binary replaced by another install is built again" "$built $(cat "$BIN/$first")" "$first one"

echo edited >"$T/$first/Cargo.toml"
run; run
is "a tree with edits is built every time" "$built $(cat "$BIN/$first")" "$first edited"
is "and keeps its target/" "$(targets)" 1
git -C "$T/$first" checkout -q .
run
is "with the edits gone, the commit is built and target/ goes" "$built $(cat "$BIN/$first") $(targets)" "$first one 0"

echo three >"$T/$first/Cargo.toml"; commit "$first" three
touch "$HOME/broken"; run
is "a build that fails is reported" "$rc $(grep -c '❌' "$TMP/out")" "1 1"
is "and keeps target/, so the next try is short" "$(targets)" 1
rm "$HOME/broken"; run
is "and is tried again" "$rc $built $(cat "$BIN/$first") $(targets)" "0 $first three 0"

# ─── A machine still on a build from before a TUI became a plugin ───
sed -i 's|^\[\[ "$1" == install .*|[[ "$*" != "install --list" ]] \|\| { cat "$HOME/list" 2>/dev/null; exit 0; }\n&|' "$TMP/bin/cargo"
echo 'tasks v0.1.0 (/x/tui/tasks):' >"$HOME/list"
unset DOTFILES_PLUGINS_FILE XDG_CONFIG_HOME
run
is "an old build of a plugin is named" "$(grep -c 'tasks-tui  https' "$TMP/out")" 1
mkdir -p "$HOME/.config/dotfiles"
echo 'tasks-tui  git@github.com:roest1/tasks-tui.git' >"$HOME/.config/dotfiles/plugins"
run
is "and not once the plugin is listed" "$(grep -c 'tasks-tui  https' "$TMP/out" || true)" 0

# ─── cargo_install_clone: a plugin's own crate ───
G=(git -c user.name=t -c user.email=t@t)
"${G[@]}" init -q -b main "$TMP/up"
echo one >"$TMP/up/Cargo.toml"; "${G[@]}" -C "$TMP/up" add -A; "${G[@]}" -C "$TMP/up" commit -qm one
git clone -q "$TMP/up" "$TMP/clone"
# Installs what the asked-for commit says, as cargo would.
cat >"$TMP/bin/cargo" <<'SH'
#!/usr/bin/env bash
[[ "$1" == install ]] || exit 0
[[ ! -e "$HOME/broken" ]] || { echo "error: it does not compile"; exit 101; }
git -C "${4#file://}" show "$6:Cargo.toml" >"$HOME/.cargo/bin/$7"
SH
plug() {
  rc=0
  PATH="$TMP/bin:$PATH" bash -c 'set -uo pipefail; source "$0/lib/pkg.sh"; cargo_install_clone "$1" plug' \
    "$ROOT" "$TMP/clone" >"$TMP/out" 2>&1 || rc=$?
}
plug
is "a plugin's crate is installed" "$rc $(cat "$BIN/plug") $(grep -c '➡️' "$TMP/out")" "0 one 1"
plug
is "the same commit says it changed nothing" "$rc $(grep -c '✅ plug' "$TMP/out")" "0 1"
git -C "$TMP/clone" switch -q -c wip; echo wip >"$TMP/clone/Cargo.toml"
"${G[@]}" -C "$TMP/clone" commit -qam wip; echo edited >"$TMP/clone/Cargo.toml"
echo two >"$TMP/up/Cargo.toml"; "${G[@]}" -C "$TMP/up" commit -qam two; git -C "$TMP/clone" fetch -q
plug
is "origin's default branch is built, not the checkout" "$rc $(cat "$BIN/plug")" "0 two"
is "and the checkout is left as it was" "$(cat "$TMP/clone/Cargo.toml")" edited
touch "$HOME/broken"; plug; rm "$HOME/broken"
is "a build that fails is reported, with why" "$rc $(grep -c '❌\|does not compile' "$TMP/out") $(cat "$BIN/plug")" "1 2 two"
git -C "$TMP/clone" remote set-head origin --delete; plug
is "no default branch is reported" "$rc $(grep -c 'set-head origin --auto' "$TMP/out")" "1 1"

echo
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
