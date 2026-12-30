#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for the credential check in tools/check-content.sh and the hook ─────────────────────────────
#
# Is what gets committed what gets checked? The staged copy and the file on disk
# can differ, and reading the wrong one publishes a secret while printing "ok".
# Real commits through the real hook, in a scratch repo with a scratch $HOME.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }

# git exports these to the hooks it runs, and they would aim every git below at
# the real repo when this is run from one.
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX
export HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
R="$TMP/repo"
mkdir -p "$HOME" "$R/tools" "$R/lib" "$R/.githooks"
cp "$ROOT/tools/check-content.sh" "$ROOT/tools/lint.sh" "$R/tools/"
cp "$ROOT/lib/manifest.sh" "$R/lib/"
cp "$ROOT/.githooks/pre-commit" "$ROOT"/.githooks/*-patterns "$R/.githooks/"
echo '[x]' >"$R/deps.conf"
cd "$R"
git init -q
git config user.name t
git config user.email t@t
git add .
git commit -qm base
git config core.hooksPath .githooks

# Joined here, so that this file does not hold a line the check refuses.
SECRET="PASSWORD""=$(printf 'a1B2%.0s' {1..8})"

# Back to the base commit, with nothing staged.
reset() { git reset -q --hard; git clean -fdq; }
# refuses <name> <file>: the commit is stopped by the check, for that file.
refuses() {
  local out
  if out=$(git commit -m try 2>&1); then
    fail "$1" "it was committed: $out"
    git reset -q --hard HEAD~1
  elif ! grep -qF "credential-shaped content in $2, line(s): 1" <<<"$out"; then
    fail "$1" "refused, but not for $2: $out"
  elif grep -qF "$SECRET" <<<"$out"; then
    fail "$1" "it printed the secret"
  else
    ok "$1"
  fi
  reset
}
# commits <name>
commits() {
  local out
  if out=$(git commit -m try 2>&1); then ok "$1"; git reset -q --hard HEAD~1; else fail "$1" "$out"; fi
  reset
}

echo "$SECRET" >f; git add f
refuses "a staged secret" f

echo "$SECRET" >f; git add f; echo clean >f
refuses "a staged secret, edited out on disk" f

echo "$SECRET" >f; git add f; rm f
refuses "a staged secret, its file deleted on disk" f

echo clean >f; git add f; echo "$SECRET" >f
commits "a secret that is only on disk is not in the commit"

echo "$SECRET" >'[a] é'; git add .
refuses "a name with a glob, a space and an accent" '[a] é'

# What the machines have set: install.sh turns on submodule.recurse, and the
# others change what git grep prints.
git config submodule.recurse true
git config grep.column true
git config color.grep always
echo "$SECRET" >f; git add f
refuses "a staged secret, under git settings that change grep" f

echo "$SECRET" >f; git add f
if out=$(tools/check-content.sh 2>&1); then fail "the sweep finds a tracked secret" "$out"; else ok "the sweep finds a tracked secret"; fi
reset
if out=$(tools/check-content.sh 2>&1); then ok "the sweep passes a clean tree"; else fail "the sweep passes a clean tree" "$out"; fi

echo "$SECRET" >f
if out=$(tools/check-content.sh f 2>&1); then
  fail "a file git does not track is refused, not passed" "$out"
else
  ok "a file git does not track is refused, not passed"
fi

echo
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
