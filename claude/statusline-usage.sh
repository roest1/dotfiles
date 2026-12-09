#!/usr/bin/env bash
# statusline-usage.sh <runtime dir>: fetch the plan's weekly limits for statusline.sh.
#
# Claude Code hands its status line only `rate_limits.seven_day`, the all-models figure.
# The per-model weekly limits (Fable has its own) come from the endpoint Claude Code's
# /usage reads, GET https://api.anthropic.com/api/oauth/usage. It is undocumented: only
# `limits[]` is read here, by `kind`, because the response is full of codenamed fields that
# look like they change. Any surprise writes nothing, and the status line falls back to
# Claude Code's own figure once the cache is 15 minutes old.
#
# Measured 2026-12-09: 0.25 s, 2.5 KB, 0.02 s CPU a call, no rate-limit headers. statusline.sh
# starts this at most every 5 minutes, detached (setsid), so its own run never waits.
#
# Writes <runtime dir>/usage, one line: "<all %> <all resets_at> <fable %> <fable resets_at>
# <fetched_at>", percents as integers (the endpoint's `percent`, which /usage shows), times
# as epoch seconds, "-" for a field the answer did not have. On failure, the HTTP status or
# reason goes to <runtime dir>/usage.err and the old cache is left alone.
#
# The OAuth token is read from the file Claude Code keeps fresh, and sent to curl through a
# file descriptor so it is never on a command line. It is never printed or stored.
#
#   statusline-usage.sh --parse <file.json>   prints the line from a saved answer (tests)
set -u

parse() {  # <file>: the cache line, or nothing when the answer has no weekly_all row
  jq -r --arg now "$EPOCHSECONDS" '
    def epoch: if type == "string"
      then (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | try fromdateiso8601 catch null)
      else null end;
    def row(f): [.limits[]? | select(f)][0];
    row(.kind == "weekly_all") as $all
    | row(.kind == "weekly_scoped" and .scope.model.display_name == "Fable") as $fable
    | select($all.percent | type == "number")
    | [ ($all.percent | floor), ($all.resets_at | epoch // "-"),
        ($fable.percent // "-" | if type == "number" then floor else . end),
        ($fable.resets_at | epoch // "-"), $now ]
    | map(tostring) | join(" ")' "$1" 2>/dev/null
}

if [[ "${1-}" == --parse ]]; then parse "$2"; exit; fi

rt=${1:?runtime dir}
mkdir -p "$rt" || exit 1
exec 9>"$rt/usage.lock"
flock -n 9 || exit 0                       # another session is already asking

cred="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
tok=$(jq -r '.claudeAiOauth.accessToken // empty' "$cred" 2>/dev/null)
[[ -n "$tok" ]] || { echo "no OAuth token in $cred" >"$rt/usage.err"; exit 0; }

body=$(mktemp "$rt/usage.XXXXXX") || exit 1
trap 'rm -f "$body"' EXIT
code=$(curl -sS --max-time 10 -o "$body" -w '%{http_code}' \
  -H @<(printf 'Authorization: Bearer %s\n' "$tok") \
  -H 'anthropic-beta: oauth-2025-04-20' \
  https://api.anthropic.com/api/oauth/usage 2>/dev/null)
unset tok
if [[ "$code" != 200 ]]; then echo "HTTP ${code:-none} at $EPOCHSECONDS" >"$rt/usage.err"; exit 0; fi

line=$(parse "$body")
if [[ -z "$line" ]]; then echo "no weekly_all row at $EPOCHSECONDS" >"$rt/usage.err"; exit 0; fi
printf '%s\n' "$line" >"$rt/usage.tmp" && mv -f "$rt/usage.tmp" "$rt/usage"
rm -f "$rt/usage.err"
