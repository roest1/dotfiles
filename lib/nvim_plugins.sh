#!/usr/bin/env bash
# ─── nvim plugins: what is installed vs. nvim/nvim-pack-lock.json ────────────
#
# A pull moves the lockfile and nothing else; the plugins move when someone runs
# `make sync`. Until this check, a machine could sit on old plugin code with
# nothing saying so. Asked by `make status` and by every new shell
# (git-autofetch --report), so it reads files and, past one jq, starts no process.

# Where vim.pack keeps its plugins.
nvim_plugins_dir() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site/pack/core/opt"; }

# The URL a clone fetches from, as written in its config. Not `git remote
# get-url`, which answers with ~/.gitconfig's insteadOf rewrites applied.
_nvim_plugin_origin() {
  local line section=""
  NVIM_PLUGIN_ORIGIN=""
  while read -r line; do
    case "$line" in
      \[*) section="$line" ;;
      url\ =\ *) [[ "$section" == '[remote "origin"]' ]] && NVIM_PLUGIN_ORIGIN="${line#url = }" ;;
    esac
  done <"$1/.git/config"
  return 0
}

# nvim_plugins_off <lockfile> <plugin dir>
#
# One "<name><TAB><what is off>" line per plugin that is not what the lockfile
# says. The source counts as well as the commit: a clone left pointing at a fork
# that is gone cannot fetch the commit it is missing. Returns 2 when it cannot
# tell (no jq, or no readable lockfile).
nvim_plugins_off() {
  local lock="$1" pack="$2" rows name rev src head off
  command -v jq >/dev/null 2>&1 || return 2
  rows="$(jq -er '.plugins | to_entries[] | [.key, .value.rev, .value.src] | @tsv' "$lock" 2>/dev/null)" || return 2
  while IFS=$'\t' read -r name rev src; do
    if [[ ! -f "$pack/$name/.git/HEAD" || ! -f "$pack/$name/.git/config" ]]; then
      printf '%s\tnot installed\n' "$name"
      continue
    fi
    # vim.pack leaves a detached HEAD, so the file holds the commit itself.
    read -r head <"$pack/$name/.git/HEAD"
    [[ "$head" != ref:* ]] || head="$(git -C "$pack/$name" rev-parse HEAD 2>/dev/null)"
    _nvim_plugin_origin "$pack/$name"
    off=""
    [[ "$head" == "$rev" ]] || off="at ${head:0:7}, the lockfile pins ${rev:0:7}"
    [[ "$NVIM_PLUGIN_ORIGIN" == "$src" ]] \
      || off+="${off:+; }fetches from ${NVIM_PLUGIN_ORIGIN:-nowhere}, the lockfile says $src"
    [[ -z "$off" ]] || printf '%s\t%s\n' "$name" "$off"
  done <<<"$rows"
}
