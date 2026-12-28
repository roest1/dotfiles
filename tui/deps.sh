#!/usr/bin/env bash
# ─── [tui] — build the Rust terminal UIs ─────────────────────────────────────
#
# `cargo install --path`, which the manifest's `cargo` provider cannot express:
# it installs by crate NAME from crates.io, and `theme` is a name someone else
# owns there. Hence `manual` in deps.conf and the real install here.
#
# ─── cargo is REQUIRED, and this section does not apologise for it ──────────
#
# There is no prebuilt route yet: these binaries are built from the tree, so a
# machine without a Rust toolchain cannot have them. The earlier version warned
# and returned 0, which meant `make install` finished green and left the picker
# missing — the silently-dead install [nvim] already learned from, where an
# absent bun produced six language servers that were never going to start.
#
# Not wanting Rust is a legitimate answer, and it now has a real place to live:
# comment `tui` out of ~/.config/dotfiles/sections and the section is never swept
# at all. That escape hatch is why this can be a hard requirement instead of a
# soft one — an opt-out that survives a pull is worth more than a skip that
# pretends the install worked.
#
# Failing here is loud but not fatal: lib/run.sh reports a failed hook and
# carries on with the other sections, the same as every other deps.sh, then
# repeats it at the end of `make install` and exits non-zero.
#
# --locked so a fresh machine builds the tree Cargo.lock describes rather than
# whatever resolves today, the same argument bun.lock gets in [nvim].
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/pkg.sh
source "$HERE/../lib/pkg.sh"

if ! ensure_cargo; then
  echo "  ❌ [tui] needs cargo — these binaries are built from source."
  echo "     To opt this machine out for good, comment out 'tui' in"
  echo "       ~/.config/dotfiles/sections"
  echo "     Other sections are unaffected."
  exit 1
fi
# Before the first crate, not after its build script has failed to link.
cargo_can_link || exit 1

# Every crate here depends on roest1/tui-core by https URL, which git/gitconfig
# rewrites to SSH. Cargo's built-in git client follows the rewrite but can only
# use a key that ssh-agent holds, so on a machine with no agent it fails where
# `git pull` works. The git command reads the key file, as ssh does.
export CARGO_NET_GIT_FETCH_WITH_CLI=true

crates=(theme)
failed=0
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

# ─── Build once per commit, and keep nothing but the binary ─────────────────
#
# cargo never cleans target/, so each bump added to it: two crates held 1.2 GB
# by 2026-12-17, for 7 MB of programs. It is deleted after an install that
# worked. With it gone, cargo would compile everything on every `make install`,
# so a crate is skipped when the binary on disk is the one built here from the
# commit that is checked out.
#
# The record is "<commit> <sha256 of the binary>". The sum is what makes it safe
# to believe: a binary that was removed, or replaced by another `cargo install`,
# does not match and is built again. To force a build, delete the record.
#
# A tree with edits in it has no commit to record. It is always built and keeps
# its target/, because someone is working there.
built_dir="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/tui"
bin_dir="${CARGO_INSTALL_ROOT:-${CARGO_HOME:-$HOME/.cargo}}/bin"

# The commit a crate is at, or nothing if it has edits or git cannot say.
crate_commit() {
  local edits
  edits="$(git -C "$HERE/$1" status --porcelain 2>/dev/null)" || return 0
  [[ -z "$edits" ]] || return 0
  git -C "$HERE/$1" rev-parse HEAD 2>/dev/null || true
}

# What the record says once <crate> is built from <commit>. Fails with no binary.
build_record() {
  local sum
  sum="$(sha256sum "$bin_dir/$1" 2>/dev/null)" || return 1
  printf '%s %s\n' "$2" "${sum%% *}"
}

# `theme` was `font` until 2026-11. Left behind, the old binary still opens and
# still writes picks, under a name nothing here mentions any more. cargo
# knows what it installed and from where, so only a `font` that came from this
# tree is removed: the crate of that name on crates.io is someone else's.
if cargo install --list 2>/dev/null | grep -qE '^font v[^ ]+ \(.*/tui/font\):$'; then
  cargo uninstall font >/dev/null 2>&1 && echo "  ✅ removed \`font\`, which is \`theme\` now"
fi
# `dots`, the console, was deleted on 2026-12-15. Same rule, and its build
# output goes with it: nothing builds in tui/ itself any more.
if cargo install --list 2>/dev/null | grep -qE '^dots v[^ ]+ \(.*/tui/dots\):$'; then
  cargo uninstall dots >/dev/null 2>&1 && echo "  ✅ removed \`dots\`, which is gone from this repo"
  rm -rf "$HERE/target"
fi
# These became plugins on 2026-12-28. A copy built from here still runs and is never
# updated again, so a machine that does not list the plugin is told how to. Not
# removed: an old `tasks` beats none.
# shellcheck source=../lib/plugins.sh
source "$HERE/../lib/plugins.sh"
for moved in github services tasks; do
  cargo install --list 2>/dev/null | grep -qE "^$moved v[^ ]+ \(.*/tui/$moved\):\$" || continue
  plugins_list 2>/dev/null | cut -f2 | grep -qE "/$moved-tui(\.git)?\$" && continue
  echo "  ⚠️  \`$moved\` is a plugin now, and this build of it is never updated. Add this"
  echo "     line to ~/.config/dotfiles/plugins and run \`make install\`:"
  echo "       $moved-tui  https://github.com/roest1/$moved-tui.git"
done
for crate in "${crates[@]}"; do
  # Each of these is a submodule: empty until checked out.
  if [[ ! -f "$HERE/$crate/Cargo.toml" ]]; then
    echo "  ⚠️  tui/$crate is not checked out — run \`make install\` (needs network)"
    failed=1
    continue
  fi

  commit="$(crate_commit "$crate")"
  if [[ -n "$commit" ]] && record="$(build_record "$crate" "$commit")" \
    && [[ "$(cat "$built_dir/$crate" 2>/dev/null)" == "$record" ]]; then
    echo "  ✅ $crate"
    continue
  fi

  # Two steps, so only the network can prompt. `cargo fetch` is the one that
  # reaches GitHub over SSH (tui-core), where a host key or passphrase may be
  # asked for on /dev/tty, so an active `make install` drawer pauses for it
  # alone. The build is then `--offline` and runs with the drawer ticking: one
  # pause around the whole install left the drawer blank for minutes, the
  # silent step its elapsed timer exists for. Nothing to download is the usual
  # case, and then the fetch takes well under a second.
  #
  # Quiet on success, but never discarded: a failure prints cargo's own error,
  # because a rerun can succeed and take the only copy of the cause with it.
  install_ui_pause
  fetch_rc=0
  cargo fetch --locked --manifest-path "$HERE/$crate/Cargo.toml" >"$log" 2>&1 || fetch_rc=$?
  install_ui_resume
  if (( fetch_rc != 0 )); then
    echo "  ❌ cargo fetch for tui/$crate failed (offline, or no access to roest1/tui-core?):"
    tail -n 20 "$log" | sed 's/^/       /'
    failed=1
  elif cargo install --locked --offline --path "$HERE/$crate" >"$log" 2>&1; then
    echo "  ✅ $crate"
    # The record first: target/ goes only once the next run can do without it.
    if [[ -n "$commit" ]] && mkdir -p "$built_dir" \
      && build_record "$crate" "$commit" >"$built_dir/$crate"; then
      rm -rf "${HERE:?}/$crate/target"
    fi
  else
    echo "  ❌ cargo install --path $HERE/$crate failed:"
    tail -n 20 "$log" | sed 's/^/       /'
    failed=1
  fi
done
exit "$failed"
