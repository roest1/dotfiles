#!/usr/bin/env bash
# The status line's GitHub answers, fetched in the background (statusline.sh starts this
# detached, at most once a minute per repo and branch, so the line never waits on it):
#
#   🌍 / 🔒   the repo is public / private (or internal)
#   🛡️        the branch has protection rules, classic or rulesets
#   #217      the branch's open pull request, with its review state
#
# The same three questions roest1/PS1 asks for the prompt, asked the same way, so the two
# agree: visibility from the repo, protection from the branch's own `.protected` (which
# covers rulesets too) with the rulesets endpoint as the fallback for a branch GitHub has
# not seen yet, and only on a 404, so a rate limit never reads as "unprotected".
#
# The pull request is Claude Code's own `pr` field when it sends one; this fills in when it
# does not, which is the case once its footer badge is off (`prStatusFooterEnabled`, "Show
# PR status footer" in /config, also stops the check behind it). Only a PR whose head is in
# this repo counts: on `main`, a fork's PR from ITS main is not yours.
#
#
# Given a commit, it also asks for that commit's GitHub Actions, as the prompt's
# `[11/11 ✅ 22h]` counts them: every check run, paginated; a finished run that did not
# succeed, skip or come out neutral is a failure; the age is the newest run's.
#
# Usage: statusline-github.sh <state dir> <host> <owner/name> <branch> [commit]
# Writes <state dir>/gh/<key>, one line, `|`-separated:
#   visibility|protected|pr number|pr state|expires epoch
# with each field empty when there is no answer. Visibility, which belongs to the repo,
# also gets an entry of its own and is asked every 5 minutes, not every minute. The
# commit's checks go to <state dir>/gh/ci#<repo key>#<commit>:
#   succeeded|total|fail, run or ok|newest run epoch|skipped|expires epoch
# Needs gh, logged in for that host, and jq. Silent; never prints.
set -u
rt=${1:?} host=${2:?} repo=${3:?} branch=${4-} sha=${5-}
command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || exit 0
dir="$rt/gh"; mkdir -p "$dir" 2>/dev/null || exit 0
key() { local k="$1"; k=${k//\//%}; printf '%s' "${k//[^A-Za-z0-9._%#-]/_}"; }
file="$dir/$(key "$host%$repo#$branch")" vfile="$dir/$(key "visibility#$host%$repo")"
now=$EPOCHSECONDS

# Atomic, so the status line never reads half a line.
put() { printf '%s\n' "$2" >"$1.$$" 2>/dev/null && mv -f "$1.$$" "$1" 2>/dev/null; }

# A branch goes into an API path: `fix#12` sent raw is `fix`.
enc() {
  local LC_ALL=C s="$1" c i out=''
  for (( i = 0; i < ${#s}; i++ )); do
    c=${s:i:1}
    case "$c" in [A-Za-z0-9._~/-]) out+=$c ;; *) printf -v c '%%%02X' "'$c"; out+=$c ;; esac
  done
  printf '%s' "$out"
}

# gh prints an error's BODY to stdout, so every call is judged by its status, not its output.
vis=; [[ -f "$vfile" ]] && IFS='|' read -r vis vexp <"$vfile"
if [[ ! "${vexp-}" =~ ^[0-9]+$ ]] || (( now > vexp )); then
  vis=$(gh api --hostname "$host" "repos/$repo" -q .visibility 2>/dev/null) || vis=
  case "$vis" in public|private|internal) put "$vfile" "$vis|$(( now + 300 ))" ;; *) vis= ;; esac
fi
# No visibility means no GitHub repo this login can see: record the miss, ask again later.
[[ -n "$vis" ]] || { put "$file" "||||$(( now + 60 ))"; exit 0; }

prot='' num='' state=''
if [[ -n "$branch" ]]; then
  b=$(enc "$branch")
  if out=$(gh api --hostname "$host" "repos/$repo/branches/$b" -q .protected 2>/dev/null); then
    [[ "$out" == true ]] && prot=1 || prot=0
  elif [[ "$out" == *'"status":"404"'* ]] \
    && out=$(gh api --hostname "$host" "repos/$repo/rules/branches/$b" -q length 2>/dev/null); then
    [[ "$out" =~ ^[0-9]+$ ]] && (( out > 0 )) && prot=1 || prot=0
  fi
  # Claude Code's words for the state, so either source reads the same.
  out=$(GH_HOST=$host gh pr list --repo "$repo" --head "$branch" --state open --limit 10 \
          --json number,isDraft,reviewDecision,headRepositoryOwner \
          -q "[.[] | select(.headRepositoryOwner.login == \"${repo%%/*}\")][0]
              | select(. != null)
              | \"\(.number) \(if .isDraft then \"draft\"
                               elif .reviewDecision == \"APPROVED\" then \"approved\"
                               elif .reviewDecision == \"CHANGES_REQUESTED\" then \"changes_requested\"
                               else \"pending\" end)\"" 2>/dev/null) || out=
  [[ "$out" =~ ^([0-9]+)\ ([a-z_]+)$ ]] && num=${BASH_REMATCH[1]} state=${BASH_REMATCH[2]}
fi
put "$file" "$vis|$prot|$num|$state|$(( now + 60 ))"

[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || exit 0
cfile="$dir/ci#$(key "$host%$repo")#$sha" cexp=0
[[ -f "$cfile" ]] && IFS='|' read -r _ _ _ _ _ cexp <"$cfile"
[[ "$cexp" =~ ^[0-9]+$ ]] && (( now <= cexp )) && exit 0
out=$(gh api --hostname "$host" --paginate "repos/$repo/commits/$sha/check-runs?per_page=100" \
        2>/dev/null) || exit 0
out=$(jq -rs '
  [ .[].check_runs[] ] as $r
  | if ($r | length) == 0 then "" else
    [ ($r | map(select(.conclusion == "success")) | length),
      ($r | length),
      ( if any($r[]; .status == "completed"
                     and (.conclusion | IN("success", "skipped", "neutral") | not)) then "fail"
        elif any($r[]; .status != "completed") then "run" else "ok" end ),
      ( $r | map(.completed_at // .started_at // empty) | max
        | if . == null then "" else (try fromdateiso8601 catch "") end ),
      ($r | map(select(.conclusion == "skipped")) | length)
    ] | map(tostring) | join("|") end' <<<"$out" 2>/dev/null) || exit 0
# Passed is final short of a re-run, so it keeps for ten minutes. Everything else, a failure
# included (that is when a re-run comes), is asked again in a minute.
ttl=60; [[ "$out" == *'|ok|'* ]] && ttl=600
put "$cfile" "${out:-||||}|$(( now + ttl ))"
