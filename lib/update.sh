#!/usr/bin/env bash
# ─── make install's first step: this clone and its plugins, brought up to date ─
#
# The repos are the ones whose changes reach this machine through `make
# install`: this clone and each plugin clone (update_repos). Every other repo
# under ~/github is git-autofetch's to fetch and yours to pull.
#
# Nothing is lost, in any clone:
#
#   - A branch behind its upstream moves forward only (--ff-only). Uncommitted
#     changes stay where they are: git refuses rather than overwrite a changed
#     file, and the clone is left as it was.
#   - Commits not pushed yet are replayed on top of the upstream (a rebase) when
#     the tree is clean. They exist nowhere else, so no history on the remote is
#     rewritten. On a conflict the rebase is aborted and the clone is as it was.
#   - A branch whose upstream was deleted is left alone, unless gh says its pull
#     request merged. Then the clone switches to the default branch and moves it
#     forward. The branch itself stays: deleting branches is gprune's, and asks.
#   - A branch other than the default is never rebased onto the default. Its
#     commits are on the remote, so rewriting them would take a force push of it
#     and of every branch stacked on it. It is named, with how far behind it is.
#   - Moving a clone checks out the commits it pins in its submodules, over
#     whatever they were on. So a clone is left alone while a submodule sits on
#     commits that no branch, tag or remote holds: only the reflog would.
#   - A clone mid-rebase, mid-merge or on no branch is skipped.
#   - A fetch that fails skips the clone, as an offline plugin clone is skipped:
#     `make install` must work offline.
#
# Pulling is never automatic: git-autofetch only fetches, and this runs when
# you type `make install`. A work machine must not update itself.

HERE_UPDATE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./plugins.sh
source "$HERE_UPDATE/plugins.sh"

# gh answers "did this branch's pull request merge?". A stand-in for tests.
UPDATE_GH="${UPDATE_GH:-gh}"

# The 60 seconds git-autofetch allows: a stalled remote (a captive portal, a
# half-up VPN) must not hold `make install` before it prints anything.
UPDATE_FETCH_TIMEOUT="${UPDATE_FETCH_TIMEOUT:-60}"

# This clone, then each plugin clone, one directory a line.
update_repos() {
  echo "$DOTFILES_CORE"
  local dir
  while IFS=$'\t' read -r _ _ dir; do
    [[ -d $dir/.git ]] && echo "$dir"
  done < <(plugins_list 2>/dev/null)
}

# Why a repo must be left alone, if anything: an operation git is in the middle
# of. Prints nothing when the repo is free.
update_busy() {
  local repo=$1 f
  for f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    [[ -e $(git -C "$repo" rev-parse --path-format=absolute --git-path "$f") ]] && { echo "$f in progress"; return; }
  done
}

# The branch a clone's remote points HEAD at, as <remote>/<branch>.
_update_default() {
  local repo=$1 remote=$2
  git -C "$repo" rev-parse -q --verify "refs/remotes/$remote/HEAD" >/dev/null \
    || git -C "$repo" remote set-head "$remote" --auto >/dev/null 2>&1 || return 1
  git -C "$repo" rev-parse --abbrev-ref "$remote/HEAD"
}

_update_clean() { [[ -z $(git -C "$1" status --porcelain --untracked-files=no) ]]; }

# "<path> (<n> commit(s))" for each submodule on commits that moving this clone would
# drop, comma-separated. A submodule is checked out on no branch, so a commit made in
# one is held by HEAD alone. $sha1 is the pin: it may be on no remote branch (a branch
# deleted since), but the clone records it, so it is not lost. --ignore-missing, because
# a pin not fetched yet is what the pull is for, and must not hold it back.
_update_submodule_commits() {
  # shellcheck disable=SC2016  # for `submodule foreach` to expand
  git -C "$1" submodule --quiet foreach --recursive '
    n=$(git rev-list --count --ignore-missing HEAD --not "$sha1" --branches --tags --remotes 2>/dev/null) || n=0
    [ "$n" = 0 ] || echo "$displaypath ($n commit(s))"' 2>/dev/null | paste -sd, | sed 's/,/, /g'
}

# Bring one clone forward. Prints one line saying what happened. Returns 1 only
# when something was tried and failed; a clone left alone on purpose is 0.
update_repo() {
  local repo=$1 name=${1/#$HOME/\~} reason branch remote upstream default ahead behind state out loose

  reason=$(update_busy "$repo")
  [[ -z $reason ]] || { echo "  ↷  $name: $reason — skipped"; return 0; }
  branch=$(git -C "$repo" symbolic-ref -q --short HEAD) \
    || { echo "  ↷  $name: on no branch — skipped"; return 0; }
  remote=$(git -C "$repo" config "branch.$branch.remote") \
    || { echo "  ↷  $name: $branch tracks no remote branch — skipped"; return 0; }

  # No submodules here: a pull, not a merge, moves the branch below because
  # submodule.recurse (install.sh) makes it fetch and check out what the new pins
  # need. That second fetch is the price of a pull that follows the pins.
  if ! out=$(timeout "$UPDATE_FETCH_TIMEOUT" git -C "$repo" fetch --all --prune --quiet --recurse-submodules=no 2>&1); then
    echo "  ↷  $name: could not fetch — skipped: ${out//$'\n'/ | }"; return 0
  fi
  default=$(_update_default "$repo" "$remote") || default=""
  loose=$(_update_submodule_commits "$repo")

  if ! upstream=$(git -C "$repo" rev-parse -q --abbrev-ref "$branch@{upstream}" 2>/dev/null); then
    # The upstream was deleted on the remote, which is what merging a pull
    # request does on a repo set to delete head branches.
    state=""
    command -v "$UPDATE_GH" >/dev/null 2>&1 \
      && state=$(cd "$repo" && "$UPDATE_GH" pr view "$branch" --json state --jq .state 2>/dev/null)
    if [[ $state != MERGED || -z $default ]]; then
      case $state in
        "") reason="gh could not say whether its pull request merged" ;;
        MERGED) reason="its pull request merged, but $remote names no default branch" ;;
        *) reason="its pull request is ${state,,}, not merged" ;;
      esac
      echo "  ⚠️  $name: $branch's upstream is gone and $reason — left on $branch"
      return 0
    fi
    if [[ -n $loose ]]; then
      echo "  ⚠️  $name: $branch merged, but a submodule has commits on no branch: $loose — left on $branch. Put them on one: git -C <submodule> switch -c <name>"
      return 0
    fi
    if ! out=$(git -C "$repo" switch --quiet "${default#*/}" 2>&1); then
      echo "  ❌ $name: $branch merged, but switching to ${default#*/} failed: ${out//$'\n'/ | }"; return 1
    fi
    echo "  ➡️  $name: $branch merged — switched to ${default#*/} ($branch kept)"
    branch=${default#*/}
    upstream=$(git -C "$repo" rev-parse -q --abbrev-ref "$branch@{upstream}" 2>/dev/null) \
      || { echo "  ↷  $name: ${default#*/} tracks no remote branch — skipped"; return 0; }
  fi

  ahead=$(git -C "$repo" rev-list --count "$upstream..HEAD")
  behind=$(git -C "$repo" rev-list --count "HEAD..$upstream")

  if (( behind > 0 )) && [[ -n $loose ]]; then
    echo "  ⚠️  $name: $branch is $behind commit(s) behind, but a submodule has commits on no branch: $loose — left as it was. Put them on one: git -C <submodule> switch -c <name>"
    return 0
  elif (( behind > 0 && ahead == 0 )); then
    if ! out=$(git -C "$repo" pull --ff-only --quiet 2>&1); then
      echo "  ❌ $name: could not move $branch forward: ${out//$'\n'/ | }"; return 1
    fi
    echo "  ⬇  $name: $branch moved forward $behind commit(s)"
  elif (( behind > 0 )); then
    if ! _update_clean "$repo"; then
      echo "  ⚠️  $name: $branch has $ahead commit(s) not pushed and uncommitted changes — left as it was"
      return 0
    fi
    if ! out=$(git -C "$repo" pull --rebase --quiet 2>&1); then
      git -C "$repo" rebase --abort >/dev/null 2>&1
      echo "  ❌ $name: $ahead commit(s) not pushed conflict with $upstream — left as it was: ${out//$'\n'/ | }"
      return 1
    fi
    echo "  ⬇  $name: $branch moved forward $behind commit(s), with $ahead commit(s) not pushed on top"
  elif (( ahead > 0 )); then
    echo "  ·  $name: $branch is up to date, with $ahead commit(s) not pushed"
  else
    echo "  ✓  $name: $branch is up to date"
  fi

  if [[ -n $default && $branch != "${default#*/}" ]]; then
    behind=$(git -C "$repo" rev-list --count "HEAD..$default")
    (( behind == 0 )) || echo "  ·  $name: $branch is $behind commit(s) behind $default; rebase it when you push"
  fi
  return 0
}

# Every repo update_repos names, each once.
update_all() {
  local repo
  while IFS= read -r repo; do
    update_repo "$repo"
  done < <(update_repos | awk '!seen[$0]++')
}
