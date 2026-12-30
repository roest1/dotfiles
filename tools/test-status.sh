#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for `make status` (lib/status.sh) ─────────────────────────────────
#
# Synthetic manifests, a scratch $HOME and stub commands, so nothing here reads
# or touches the real machine. Every check is tested in both directions: it
# fires on the broken case and stays quiet on the healthy one.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }

# has <name> <text> <line>...   every fixed string is in the text
has() {
  local name="$1" text="$2" want; shift 2
  for want in "$@"; do
    grep -qF -- "$want" <<<"$text" || { fail "$name: no '$want'" "$text"; return 0; }
  done
  ok "$name"
}
hasnt() {
  local name="$1" text="$2" bad; shift 2
  for bad in "$@"; do
    ! grep -qF -- "$bad" <<<"$text" || { fail "$name: has '$bad'" "$text"; return 0; }
  done
  ok "$name"
}

# A scratch machine: $D/home, $D/repo (a plugin-like manifest root) and $D/bin,
# first on PATH. systemctl, dnf and cargo are stubs that report nothing.
new_env() {
  D="$TMP/$1"
  mkdir -p "$D/home/.config" "$D/repo" "$D/bin"
  stub systemctl 'exit 0'
  stub journalctl 'exit 0'
  stub cargo 'exit 0'
  stub dnf 'exit 0'
}
stub() { printf '#!/bin/sh\n%s\n' "$2" >"$D/bin/$1"; chmod +x "$D/bin/$1"; }

# Run one snippet after sourcing status.sh in that machine. Prints its output,
# then "rc=N".
run() {
  (
    unset DOTFILES_STATUS_DIR DOTFILES_REPO_LABEL DOTFILES_BANNER_SHOWN XDG_CONFIG_HOME VERBOSE
    export HOME="$D/home" PATH="$D/bin:$PATH"
    export MANIFEST_FILE="${M:-$D/repo/deps.conf}" DOTFILES_SECTIONS_FILE="${SECTIONS_FILE:-}"
    rc=0
    bash -c 'source "$1/lib/status.sh"; eval "$2"' _ "$ROOT" "$1" 2>&1 || rc=$?
    echo "rc=$rc"
  )
}

# ── Layout: one row a section, shared fixes grouped, no escapes in a pipe ────
new_env layout
echo x >"$D/repo/a"; echo x >"$D/repo/b"
cat >"$D/repo/deps.conf" <<'EOC'
[good]
link a ~/.a
[bad]
link a ~/.gone
link b ~/.real
tool pkg no-such-tool-xyz
[postonly]
post true
EOC
ln -s "$D/repo/a" "$D/home/.a"; echo mine >"$D/home/.real"
out="$(run status_all)"
has   "rows" "$out" "✓ good            1 link" "✗ bad             2 links · 1 tool · 2 wrong link · 1 missing" \
      "· postonly        nothing to check" "✗ Failures (3)" "✗ 2/3 sections in sync · 3 failures" "rc=1"
hasnt "a bare run prints no detail lines" "$out" "      ✓ ~/.a"
hasnt "no escapes in a pipe" "$out" $'\033'
[[ "$(grep -cx 'make link' <<<"$out")" == 1 ]] \
  && ok "two findings with one fix print it once, flush left" || fail "shared fix not grouped" "$out"
has   "naming a section shows its detail" "$(run 'status_all good')" "      ✓ ~/.a" "rc=0"
has   "so does VERBOSE" "$(run 'VERBOSE=1 status_all')" "      ✓ ~/.a" "      ✗ ~/.real is a real file"
[[ ! -e "$D/home/.local/state/dotfiles/install.log" ]] \
  && ok "status never opens the install log" || fail "status wrote install.log"

# ── A tool in two sections: both rows marked, one finding ────────────────────
new_env twice
printf '[one]\ntool pkg no-such-tool-xyz\n[two]\ntool pkg no-such-tool-xyz\n' >"$D/repo/deps.conf"
has "a tool in two sections is counted once" "$(run status_all)" \
  "✗ one             1 tool · 1 missing" "✗ two             1 tool · 1 missing" "✗ Failures (1)"

# ── Pin bypassed: only mise-first, only another version, never `manual` ──────
new_env pins
: >"$D/repo/deps.conf"
pin="$(sed -n 's/^stylua = "\(.*\)"/\1/p' "$ROOT/mise.toml")"
stub stylua 'echo "stylua 9.9.9"'
[[ "$(run 'mise_pin_bypassed "mise||cargo" stylua stylua cargo')" == $'9.9.9\tstylua@'"$pin"* ]] \
  && ok "another version through a later provider is a bypassed pin" || fail "bypassed pin missed"
quiet() { [[ "$(run "$2")" == "rc=0" ]] && ok "$1" || fail "$1" "$(run "$2")"; }
quiet "mise's own copy is not"          'mise_pin_bypassed "mise||cargo" stylua stylua mise'
quiet "an accepted manual copy is not"  'mise_pin_bypassed "mise||manual" stylua stylua manual'
quiet "a pkg-first chain is not"        'mise_pin_bypassed "pkg||mise" stylua stylua pkg'
stub stylua "echo 'stylua $pin'"
quiet "the pinned version from elsewhere is not" 'mise_pin_bypassed "mise||cargo" stylua stylua cargo'

# ── A warning is not drift: ⚠, and exit 0 ────────────────────────────────────
out="$(run 'status_ui_init; STATUS_SEC=s; _st_warn "pin bypassed" "t: title" "prose"$'"'\\n'"'"make link"
            echo ok >"$DOTFILES_STATUS_DIR/sections"; echo "drift=$STATUS_DRIFT"; status_render; status_ui_cleanup')"
has "⚠ is not drift" "$out" "drift=0" "⚠ Action needed (1)" "✓ In sync · 1 need attention" "rc=0"

# ── A binary this repo builds, installed from another folder ─────────────────
new_env crates
mkdir -p "$D/repo/sec/tui" "$D/other"; echo 'name = "mine"' >"$D/repo/sec/tui/Cargo.toml"
: >"$D/repo/deps.conf"
stub cargo "printf 'x v1.0.0:\n    x\nmine v0.1.0 ($D/other):\n    mine\n'"
[[ "$(run 'crate_source_drift sec mine')" == "$D/other"* ]] \
  && ok "a build from another clone is named" || fail "other source missed"
stub cargo "printf 'mine v0.1.0 ($D/repo/sec/tui):\n    mine\n'"
quiet "a build from this tree is quiet" 'crate_source_drift sec mine'
quiet "a tool with no crate here is quiet" 'crate_source_drift sec cargo'

# ── Failed units: linked ones and template instances, nobody else's ──────────
new_env units
echo x >"$D/repo/u"
cat >"$D/repo/deps.conf" <<'EOC'
[svc]
link u ~/.config/systemd/user/mine.service
link u ~/.config/systemd/user/tmpl@.service
EOC
mkdir -p "$D/home/.config/systemd/user"
ln -s "$D/repo/u" "$D/home/.config/systemd/user/mine.service"
ln -s "$D/repo/u" "$D/home/.config/systemd/user/tmpl@.service"
has "healthy units are quiet" "$(run status_all)" "✓ svc             2 links" "rc=0"
stub systemctl 'printf "%s loaded failed failed x\n" mine.service tmpl@a.service theirs.service'
stub journalctl 'printf "%s\n" "start" "FAIL  ~/x: Repository not found" "fetched 3, skipped 0, failed 1" "skip ~/y"'
out="$(run status_all)"
has   "a failed linked unit says why" "$out" "mine.service failed: FAIL  ~/x: Repository not found" \
      "journalctl --user -u mine.service -n 50" "tmpl@a.service failed" "2 failed unit" "rc=1"
hasnt "a unit nobody linked is not ours" "$out" "theirs.service"

# ── Machine notes: never drift, never a dnf command ──────────────────────────
new_env machine
: >"$D/repo/deps.conf"
stub dnf 'printf "a.x86_64  1-2  updates\nb.noarch  3-4  updates\nObsoleting Packages\nc.x86_64  1  updates\n"; exit 100'
[[ "$(run _status_dnf_pending)" == $'2\n'* ]] && ok "pending updates counted, obsoletes not" || fail "dnf count" "$(run _status_dnf_pending)"
stub rpm 'case "$*" in *--qf*) echo 1.0-1.x; echo 2.0-1.x ;; esac; exit 0'
stub uname 'echo 1.0-1.x'
mkdir -p "$D/home/.local/bin"; ln -s /nowhere "$D/home/.local/bin/dangling"; ln -s /bin/sh "$D/home/.local/bin/fine"
out="$(run 'status_ui_init; status_machine 2; echo ok >"$DOTFILES_STATUS_DIR/sections"; status_render; status_ui_cleanup')"
has   "machine notes" "$out" "2 dnf update(s) pending" "kernel 2.0-1.x is installed, 1.0-1.x is running" \
      "broken link(s) in ~/.local/bin: dangling" "✓ All 1/1 sections in sync" "rc=0"
hasnt "they suggest no dnf command" "$out" "dnf upgrade" "sudo"
out="$(run 'status_ui_init; rm "$HOME/.local/bin/dangling"; uname() { echo 2.0-1.x; }; status_machine 0; cat "$DOTFILES_STATUS_DIR/findings.tsv"; status_ui_cleanup')"
[[ "$out" == "rc=0" ]] && ok "a current machine has no notes" || fail "notes on a current machine" "$out"

# The merge it prints is run here: it must lose nothing and stay private.
printf 'export A=1' >"$D/home/.bash_local"; chmod 644 "$D/home/.bash_local"
echo 'export B=2' >"$D/home/.bash_password_commands"
out="$(run 'status_ui_init; status_machine 0; cut -f1,4,5 "$DOTFILES_STATUS_DIR/findings.tsv"; status_ui_cleanup')"
has "an old secrets file needs merging" "$out" "warn" "is now part of ~/.bash_local" "rm ~/.bash_password_commands"
cmd="$(grep -o '(umask 077.*chmod 600 ~/.bash_local' <<<"$out")"
HOME="$D/home" bash -c "$cmd"
[[ "$(HOME="$D/home" bash -c '. ~/.bash_local; echo $A$B; stat -c %a ~/.bash_local' | paste -sd' ')" == "12 600" ]] \
  && ok "the merge command keeps both files' lines" || fail "the merge command lost something" "$(cat "$D/home/.bash_local")"
rm "$D/home/.bash_password_commands"
hasnt "a merged machine is quiet" "$(run 'status_ui_init; status_machine 0; cat "$DOTFILES_STATUS_DIR/findings.tsv"; status_ui_cleanup')" "password"

# ── Fonts: an empty font directory is drift ──────────────────────────────────
new_env fonts
: >"$D/repo/deps.conf"
stub wezterm 'exit 0'; stub theme 'exit 0'
mkdir -p "$D/home/.config/wezterm/fonts"
has "an empty font dir is drift" "$(run 'status_fonts; echo "drift=$STATUS_DRIFT"')" "drift=1"
touch "$D/home/.config/wezterm/fonts/x.ttf"
has "a filled one is not" "$(run 'status_fonts; echo "drift=$STATUS_DRIFT"')" "drift=0"
stub theme 'exit 1'
has "a lane naming a missing family is" "$(run 'status_fonts; echo "drift=$STATUS_DRIFT"')" "drift=1"

# A wezterm started with another config hands that config's path to every pane.
# This stub answers the way wezterm does: by the variable when it is set.
stub theme 'exit 0'
stub wezterm 'if [ -n "${WEZTERM_CONFIG_FILE:-}" ]; then echo "JetBrains Mono"; exit 0; fi
echo "Science Gothic Mono -- $HOME/.config/wezterm/fonts/x.ttf"'
has "a pane's inherited wezterm config is not the one checked" \
  "$(run 'export WEZTERM_CONFIG_FILE=/elsewhere/other.lua WEZTERM_CONFIG_DIR=/elsewhere; status_fonts; echo "drift=$STATUS_DRIFT"')" "drift=0"
fonts_note() { run "status_ui_init; STATUS_SEC=wezterm; $1; status_fonts; echo \"drift=\$STATUS_DRIFT\"; cut -f1,4 \"\$DOTFILES_STATUS_DIR/findings.tsv\"; status_ui_cleanup"; }
has "and a note names the config that was skipped" \
  "$(fonts_note 'export WEZTERM_CONFIG_FILE=/elsewhere/other.lua')" "drift=0" $'note\tWEZTERM_CONFIG_FILE names another config' "/elsewhere/other.lua"
touch "$D/home/.config/wezterm/wezterm.lua"
hasnt "no note when the variable names the linked config" \
  "$(fonts_note 'export WEZTERM_CONFIG_FILE="$HOME/.config/wezterm/wezterm.lua"')" "names another config"
hasnt "nor when it is not set" "$(fonts_note 'unset WEZTERM_CONFIG_FILE')" "names another config"
stub wezterm 'echo "JetBrains Mono"'
has "this machine's config without the family is drift" \
  "$(run 'unset WEZTERM_CONFIG_FILE WEZTERM_CONFIG_DIR; status_fonts; echo "drift=$STATUS_DRIFT"')" "drift=1"

# ── nvim plugins: the commit and the source, against the lockfile ────────────
new_env plugins
: >"$D/repo/deps.conf"
pack="$D/home/.local/share/nvim/site/pack/core/opt"
lock="$ROOT/nvim/nvim-pack-lock.json"
# One fake clone per locked plugin: the two files the check reads.
while IFS=$'\t' read -r name rev src; do
  mkdir -p "$pack/$name/.git"
  echo "$rev" >"$pack/$name/.git/HEAD"
  printf '[core]\n\tbare = false\n[remote "origin"]\n\turl = %s\n[remote "other"]\n\turl = x\n' "$src" >"$pack/$name/.git/config"
done < <(jq -r '.plugins | to_entries[] | [.key, .value.rev, .value.src] | @tsv' "$lock")
plugins() { MANIFEST_ROOT_OVERRIDE="$ROOT" run 'MANIFEST_ROOT="$MANIFEST_ROOT_OVERRIDE"; status_ui_init; STATUS_SEC=nvim; status_nvim_plugins
                 echo "drift=$STATUS_DRIFT"; printf "%s\n" "${STATUS_LINES[@]}"; cat "$DOTFILES_STATUS_DIR/findings.tsv"; status_ui_cleanup'; }
report() { env -u XDG_CONFIG_HOME -u XDG_DATA_HOME HOME="$D/home" DOTFILES_PLUGINS_FILE=/dev/null "$ROOT/git-autofetch/git-autofetch" --report | grep 'nvim plugins' || true; }
ln -s "$ROOT/nvim" "$D/home/.config/nvim"
has "plugins on their pins are not drift" "$(plugins)" "drift=0" "every plugin is on the commit"
[[ -z "$(report)" ]] && ok "and a new shell says nothing" || fail "a new shell reported a healthy machine" "$(report)"

echo 1111111111111111111111111111111111111111 >"$pack/oil.nvim/.git/HEAD"
sed -i 's#url = https.*#url = https://invalid.example/gone.git#' "$pack/conform.nvim/.git/config"
mv "$pack/plenary.nvim" "$D/plenary"
out="$(plugins)"
has "another commit, another source and a missing plugin are" "$out" "drift=3" "oil.nvim: at 1111111, the lockfile pins" \
  "conform.nvim: fetches from https://invalid.example/gone.git" "plenary.nvim: not installed" "make sync"
has "and a new shell names them" "$(report)" "(conform.nvim, oil.nvim, plenary.nvim): make -C" " sync"
rm "$D/home/.config/nvim"
[[ -z "$(report)" ]] && ok "unless nvim runs some other config" || fail "reported another config's plugins" "$(report)"
rm -r "$pack"
has "a machine with no plugins yet is not drift" "$(plugins)" "drift=0" "not installed yet"

# ── A clone behind: one warning, whose fix is make install ───────────────────
new_env behind
: >"$D/repo/deps.conf"
g() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
g init -q --bare "$D/o.git"
g clone -q "$D/o.git" "$D/w" 2>/dev/null
g -C "$D/w" commit -q --allow-empty -m one; g -C "$D/w" push -q origin main
g clone -q "$D/o.git" "$D/c"
g -C "$D/w" commit -q --allow-empty -m two; g -C "$D/w" push -q
g -C "$D/c" fetch -q
printf 'c file://%s/o.git %s/c\n' "$D" "$D" >"$D/plugins"
updates() { DOTFILES_PLUGINS_FILE="$D/plugins" MANIFEST_ROOT_OVERRIDE="$ROOT" run 'MANIFEST_ROOT="$MANIFEST_ROOT_OVERRIDE"; status_ui_init; STATUS_SEC=git-autofetch; status_updates
                 printf "%s\n" "${STATUS_LINES[@]}"; cat "$DOTFILES_STATUS_DIR/findings.tsv"; status_ui_cleanup'; }
has "a plugin behind is a warning whose fix is make install" "$(updates)" \
  "$D/c is 1 commit(s) behind origin/main" "make -C" " install"
g -C "$D/c" pull -q --ff-only
has "and once it is pulled, it is up to date" "$(updates)" "clones are up to date"

# ── The real manifest, through make: plugins share one set of panels ─────────
new_env whole
mkdir -p "$D/home/.config/dotfiles" "$D/plug"
git init -q "$D/plug"
echo x >"$D/plug/f"; printf '[demo]\nlink f ~/.demo\n' >"$D/plug/deps.conf"
printf 'demo https://invalid.example/x.git %s\n' "$D/plug" >"$D/home/.config/dotfiles/plugins"
out="$(cd "$ROOT" && env -u XDG_CONFIG_HOME HOME="$D/home" PATH="$D/bin:$PATH" make --no-print-directory status 2>&1)"
has "core and plugin in one report" "$out" "plugin: demo" "[plugin: demo/demo] ~/.demo is not linked"
[[ "$(grep -c '✗ Failures' <<<"$out")" == 1 ]] && ok "one Failures panel" || fail "more than one Failures panel" "$out"
out="$(cd "$ROOT" && env -u XDG_CONFIG_HOME HOME="$D/home" PATH="$D/bin:$PATH" make --no-print-directory status bash 2>&1)"
hasnt "a named section leaves plugins out" "$out" "plugin: demo"

echo ""
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
