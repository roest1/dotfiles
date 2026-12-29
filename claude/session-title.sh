#!/usr/bin/env bash
# claude/session-title.sh: which machine is this session on?
#
# claude.ai lists the Remote Control sessions of every machine together and
# shows no machine. A new one is named after its host, but Claude Code drops
# that name at the first prompt, for a summary of it. This UserPromptSubmit hook
# titles the session "<host>: <topic>" instead.
#
# stdin: the hook's JSON. stdout: the JSON that sets the title, or nothing.
# Always exits 0: a hook that fails would print into the session.
#
# A title someone chose (--name, /rename, claude.ai) arrives as session_title
# and is left alone. Claude's own summary does not, so an empty session_title
# means nobody named the session. Setting a title stops Claude from writing its
# summary, so a session titled at its first prompt keeps that prompt's words.

command -v jq >/dev/null 2>&1 || exit 0
input=$(cat)
field() { jq -r "$1 // empty" <<<"$input" 2>/dev/null; }

[ -z "$(field .session_title)" ] || exit 0

# Claude's summary, if the session got one before this hook reached it. The
# transcript's format is undocumented: without a match the prompt's words do.
topic=$(grep -F '"type":"ai-title"' "$(field .transcript_path)" 2>/dev/null |
  tail -n 1 | jq -r '.aiTitle // empty' 2>/dev/null)
[ -n "$topic" ] || topic=$(field .prompt)

# The variable is Claude Code's own, for the name this replaces.
host=${CLAUDE_REMOTE_CONTROL_SESSION_NAME_PREFIX:-${HOSTNAME%%.*}}

# 50 characters: about what a phone's session list shows of a title.
jq -cn --arg host "$host" --arg topic "$topic" '
  ($topic
    | gsub("</?pasted_content[^>]*>"; " ")
    | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ")) as $t
  # A tag first is a report from a background task, not something typed.
  | if $t == "" or ($t | startswith("<")) then empty else
      {hookSpecificOutput: {
        hookEventName: "UserPromptSubmit",
        sessionTitle: ($host + ": " +
          (if ($t | length) > 50 then ($t[:50] | sub(" [^ ]*$"; "")) + "…" else $t end))}}
    end' 2>/dev/null
exit 0
