#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for lib/update.sh ─────────────────────────────────────────────────
#
# `make install` pulls first, so it moves people's clones, so most of this is about what it must NOT
# do: lose an uncommitted change or a commit not pushed, rewrite a branch that is
# on the remote, or leave a clone mid-rebase. Scratch repos, no network. update_all
# is not run here: it would pull this very clone. Each case calls update_repo on
# one scratch clone instead.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }
# is <name> <got> <want>
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1" "got:  $2"$'\n'"want: $3"; fi; }
# has <name> <text> <string>
has() { if [[ "$2" == *"$3"* ]]; then ok "$1"; else fail "$1" "$2"; fi; }

unset XDG_CONFIG_HOME XDG_DATA_HOME DOTFILES_PLUGINS_FILE
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main
git config --global advice.detachedHead false

# A gh that answers whatever GH_STATE says.
mkdir -p "$TMP/bin"
printf '#!/usr/bin/env bash\necho "${GH_STATE:-}"\n' >"$TMP/bin/gh"
chmod +x "$TMP/bin/gh"
export UPDATE_GH="$TMP/bin/gh"

# run <function> [args]: its output and exit code, as update.sh has them.
run() { bash -c 'source "$1/lib/update.sh"; shift; "$@"' _ "$ROOT" "$@" 2>&1; }
# update: the same, never stopping this script, so a case that should have
# succeeded fails on its own assertion, with a name, instead of on set -e.
update() { run "$@" || true; }
head_of() { git -C "$1" rev-parse "${2:-HEAD}"; }

# new <name>: a remote with one commit, a clone `w` that pushes to it, and the
# clone under test `c`. Sets R to the case's directory.
new() {
  R="$TMP/$1"; mkdir -p "$R"
  git init -q --bare "$R/o.git"
  git clone -q "$R/o.git" "$R/w" 2>/dev/null
  echo one >"$R/w/f"; echo x >"$R/w/g"
  git -C "$R/w" add f g; git -C "$R/w" commit -qm one; git -C "$R/w" push -q origin main
  git clone -q "$R/o.git" "$R/c"
}
# push <file> <text>: the remote moves on.
push() { echo "$2" >"$R/w/$1"; git -C "$R/w" commit -qam "$2"; git -C "$R/w" push -q; }

# ── Behind, nothing local: forward ───────────────────────────────────────────
new behind; push f two
out=$(update update_repo "$R/c")
is "a clone behind moves to its upstream" "$(head_of "$R/c")" "$(head_of "$R/w")"
has "and says how far" "$out" "moved forward 1 commit(s)"

# ── Behind, with an uncommitted change the pull does not touch: kept ─────────
new dirty-apart; push f two
echo mine >"$R/c/g"
update update_repo "$R/c" >/dev/null
is "it moves forward" "$(head_of "$R/c")" "$(head_of "$R/w")"
is "and the change is still there" "$(cat "$R/c/g")" "mine"

# ── Behind, with an uncommitted change to a file the pull changes: refused ───
new dirty-same; push f two
before=$(head_of "$R/c")
echo mine >"$R/c/f"
out=$(run update_repo "$R/c") && rc=0 || rc=$?
is "the clone does not move" "$(head_of "$R/c")" "$before"
is "the change is still there" "$(cat "$R/c/f")" "mine"
is "and it counts as a failure" "$rc" "1"

# ── Commits not pushed, remote moved, tree clean: replayed on top ────────────
new diverged; push f two
echo local >"$R/c/g"; git -C "$R/c" commit -qam local
update update_repo "$R/c" >/dev/null
is "the upstream is under the local commit" "$(head_of "$R/c" HEAD~1)" "$(head_of "$R/w")"
is "the local commit is still the tip" "$(git -C "$R/c" log -1 --format=%s)" "local"

# ── The same with an uncommitted change: left alone ──────────────────────────
new diverged-dirty; push f two
echo local >"$R/c/g"; git -C "$R/c" commit -qam local
echo mine >"$R/c/g"
before=$(head_of "$R/c")
out=$(update update_repo "$R/c")
is "the clone does not move" "$(head_of "$R/c")" "$before"
has "and says why" "$out" "left as it was"

# ── Commits not pushed that conflict: aborted, as it was ─────────────────────
new conflict; push f two
echo local >"$R/c/f"; git -C "$R/c" commit -qam local
before=$(head_of "$R/c")
update update_repo "$R/c" >/dev/null
is "the clone does not move" "$(head_of "$R/c")" "$before"
if [[ -d "$R/c/.git/rebase-merge" || -d "$R/c/.git/rebase-apply" ]]; then
  fail "no rebase is left in progress"
else
  ok "no rebase is left in progress"
fi

# ── A branch behind the default branch: named, never rebased ─────────────────
new stacked
git -C "$R/c" switch -qc feature; echo feat >"$R/c/g"; git -C "$R/c" commit -qam feat
git -C "$R/c" push -qu origin feature 2>/dev/null
push f two
before=$(head_of "$R/c")
out=$(update update_repo "$R/c")
is "the branch is not rebased" "$(head_of "$R/c")" "$before"
has "it says how far behind main it is" "$out" "feature is 1 commit(s) behind origin/main"

# ── A branch whose upstream is gone ──────────────────────────────────────────
new gone
git -C "$R/c" switch -qc shipped; echo feat >"$R/c/g"; git -C "$R/c" commit -qam feat
git -C "$R/c" push -qu origin shipped 2>/dev/null
git -C "$R/w" pull -q origin shipped; git -C "$R/w" push -q origin main
git -C "$R/w" push -q origin :shipped
out=$(GH_STATE=OPEN update update_repo "$R/c")
is "not merged: it stays on the branch" "$(git -C "$R/c" branch --show-current)" "shipped"
has "and says so" "$out" "its pull request is open, not merged"
out=$(GH_STATE='' update update_repo "$R/c")
has "gh with no answer: it stays, and says gh could not tell" "$out" "gh could not say"
out=$(GH_STATE=MERGED update update_repo "$R/c")
is "merged: it switches to main" "$(git -C "$R/c" branch --show-current)" "main"
is "main is the remote's" "$(head_of "$R/c")" "$(head_of "$R/w")"
git -C "$R/c" rev-parse -q --verify refs/heads/shipped >/dev/null \
  && ok "the merged branch is kept" || fail "the merged branch is kept"

# ── Busy, or on no branch: skipped ───────────────────────────────────────────
new busy; push f two
before=$(head_of "$R/c")
touch "$R/c/.git/MERGE_HEAD"
out=$(update update_repo "$R/c")
is "a clone mid-merge does not move" "$(head_of "$R/c")" "$before"
has "and says why" "$out" "MERGE_HEAD in progress"
new detached; push f two
git -C "$R/c" switch -q --detach
before=$(head_of "$R/c")
out=$(update update_repo "$R/c")
is "a detached clone does not move" "$(head_of "$R/c")" "$before"
has "and says why" "$out" "on no branch"

# ── A submodule on commits nothing else holds: the clone is left alone ───────
# new_sub <name>: new, with a submodule `sub` checked out on its pin, as `make
# install` leaves one: on no branch, and following every pull.
git config --global protocol.file.allow always
new_sub() {
  new "$1"
  git init -q --bare "$R/s.git"
  git clone -q "$R/s.git" "$R/s" 2>/dev/null
  echo one >"$R/s/f"; git -C "$R/s" add f; git -C "$R/s" commit -qm one; git -C "$R/s" push -q origin main
  git -C "$R/w" submodule --quiet add "file://$R/s.git" sub
  git -C "$R/w" commit -qm "add sub"; git -C "$R/w" push -q
  git -C "$R/c" pull -q
  git -C "$R/c" submodule --quiet update --init
  git -C "$R/c" config submodule.recurse true
  SUB="$R/c/sub"
}
new_sub sub-loose; push f two
echo mine >"$SUB/f"; git -C "$SUB" commit -qam mine
mine=$(head_of "$SUB") before=$(head_of "$R/c")
out=$(update update_repo "$R/c")
is "a commit made in a submodule stays checked out" "$(head_of "$SUB")" "$mine"
is "the clone does not move" "$(head_of "$R/c")" "$before"
has "and says which submodule, and what to do" "$out" "commits on no branch: sub (1 commit(s)) — left as it was. Put them on one"
git -C "$SUB" switch -qc mine
update update_repo "$R/c" >/dev/null
is "once they are on a branch, it moves" "$(head_of "$R/c")" "$(head_of "$R/w")"
is "and the branch has them" "$(head_of "$SUB" mine)" "$mine"

new_sub sub-gone
git -C "$R/c" switch -qc shipped; git -C "$R/c" push -qu origin shipped 2>/dev/null
echo two >"$R/s/f"; git -C "$R/s" commit -qam two; git -C "$R/s" push -q
git -C "$R/w/sub" pull -q origin main; git -C "$R/w" commit -qam bump; git -C "$R/w" push -q
git -C "$R/w" push -q origin :shipped
echo mine >"$SUB/f"; git -C "$SUB" commit -qam mine
mine=$(head_of "$SUB")
out=$(GH_STATE=MERGED update update_repo "$R/c")
is "a merged branch: the submodule's commit stays checked out" "$(head_of "$SUB")" "$mine"
is "and the clone stays on the branch" "$(git -C "$R/c" branch --show-current)" "shipped"

# The pin itself may be on no remote branch, once the branch it came from is
# deleted. The clone records it, so it holds nothing back.
new_sub sub-pin
git -C "$R/s.git" config uploadpack.allowAnySHA1InWant true
git -C "$R/w/sub" switch -qc side; echo side >"$R/w/sub/f"
git -C "$R/w/sub" commit -qam side; git -C "$R/w/sub" push -q origin side
git -C "$R/w" commit -qam "pin side"; git -C "$R/w" push -q
git -C "$R/w/sub" push -q origin :side
git -C "$R/c" pull -q
is "the pin is on no branch in the clone" "$(git -C "$SUB" for-each-ref --contains HEAD)" ""
push f two
update update_repo "$R/c" >/dev/null
is "a submodule on its pin does not stop the clone" "$(head_of "$R/c")" "$(head_of "$R/w")"

# A pull by hand that could not fetch the new pin: the next one brings it.
new_sub sub-unfetched
echo two >"$R/s/f"; git -C "$R/s" commit -qam two; git -C "$R/s" push -q
git -C "$R/w/sub" pull -q origin main; git -C "$R/w" commit -qam bump; git -C "$R/w" push -q
git -C "$R/c" -c submodule.recurse=false pull -q --no-recurse-submodules
push f two
update update_repo "$R/c" >/dev/null
is "nor does one whose pin was never fetched" "$(head_of "$SUB")" "$(head_of "$R/s")"

# ── Which repos: this clone and each plugin clone ────────────────────────────
new plugin
printf '.github  file://%s/o.git  %s/c\n# off  file://%s/o.git  %s/off\n' "$R" "$R" "$R" "$R" >"$TMP/plugins"
out=$(DOTFILES_PLUGINS_FILE="$TMP/plugins" update update_repos)
is "update_repos is this clone, then the plugin named .github" "$out" "$ROOT"$'\n'"$R/c"

# ── Offline: make install must still work ────────────────────────────────────
new offline
before=$(head_of "$R/c")
mv "$R/o.git" "$R/gone.git"
out=$(run update_repo "$R/c") && rc=0 || rc=$?
is "a fetch that fails is not a failure" "$rc" 0
has "it skips the clone, as an offline plugin clone is skipped" "$out" "↷  "
is "and the clone did not move" "$(head_of "$R/c")" "$before"

# ── The pull's lines, in make install's summary ──────────────────────────────
# Through install_ui_classify_output, as the Makefile passes them. A line after a
# ❌ must not be read as its body.
printf '%s\n' "  ⬇  repo-a: main moved forward 2 commit(s)" "  ➡️  repo-b: x merged — switched to main (x kept)" \
  "  ⚠️  repo-c: x's upstream is gone" "  ❌ repo-d: could not move main forward" "  ✓  repo-e: main is up to date" \
  "  ·  repo-f: x is 1 commit(s) behind origin/main" >"$TMP/pulled"
out=$(bash -c 'source "$1/lib/install_ui.sh"
  DOTFILES_INSTALL_LOG="$2/install.log" install_ui_init >/dev/null
  install_ui_classify_output dotfiles pull pull 0 "$2/pulled"
  cut -f3 "$DOTFILES_RUN_DIR/changes.tsv"; cat "$DOTFILES_RUN_DIR"/warnings/*.title
  cat "$DOTFILES_RUN_DIR"/failures/*.title; cat "$DOTFILES_RUN_DIR"/failures/*.body
  install_ui_cleanup' _ "$ROOT" "$TMP" 2>&1)
is "moves are changes, problems are warnings and failures, the rest is left out" "$out" \
  "repo-a: main moved forward 2 commit(s)"$'\n'"repo-b: x merged — switched to main (x kept)"$'\n'"repo-c: x's upstream is gone"$'\n'"repo-d: could not move main forward"

# ── Plugin names ─────────────────────────────────────────────────────────────
for name in .github a.b x_y-z; do
  run plugins_is_name "$name" >/dev/null && ok "'$name' is a name" || fail "'$name' is a name"
done
for name in . .. a/b ""; do
  run plugins_is_name "$name" >/dev/null && fail "'$name' is not a name" || ok "'$name' is not a name"
done

echo ""
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
