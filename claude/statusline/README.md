# Claude Code status line

A status line for [Claude Code](https://code.claude.com/docs/en/statusline): model and
effort, repo and branch, a bar of the whole context window with the auto-compact mark in it,
and the plan's weekly limits. It is part of [roest1/dotfiles](../../README.md), and it is
also two files you can install on their own.

![The status line at 136, 124 and 96 columns: model, repo and branch, the context bar filling with its auto-compact mark, and the weekly limits; at 96 columns the bar moves to a line of its own](demo.gif)

The same line at three widths, from made-up input. It refreshes every second, so the bar
eases to a new fill and a sheen walks along it while Claude is working.

## Install

```sh
mkdir -p ~/.claude/statusline
curl -fsSL https://raw.githubusercontent.com/roest1/dotfiles/main/claude/statusline/statusline.sh \
  -o ~/.claude/statusline/statusline.sh
chmod +x ~/.claude/statusline/statusline.sh
```

Then point Claude Code at it in `~/.claude/settings.json`:

```json
"statusLine": {
  "type": "command",
  "command": "~/.claude/statusline/statusline.sh",
  "refreshInterval": 1
}
```

Or let `jq` add it, keeping the rest of the file (and the file itself, if it is a symlink):

```sh
f=~/.claude/settings.json; [ -s "$f" ] || echo '{}' >"$f"
jq '.statusLine = {type: "command", command: "~/.claude/statusline/statusline.sh", refreshInterval: 1}' \
  "$f" >"$f.new" && cat "$f.new" >"$f" && rm "$f.new"
```

It shows up at Claude Code's next status update; no restart is needed. To update, run the
`curl` again. To remove it, delete the `statusLine` entry and `~/.claude/statusline/`.

To keep up with changes instead, clone this repo and point `command` at
`claude/statusline/statusline.sh` in the clone.

### Optional: the per-model weekly limits

Claude Code tells a status line the plan's all-models weekly figure, not the per-model ones
(Fable has its own). `statusline-usage.sh` gets those from the endpoint Claude Code's
`/usage` command reads. **Install it only if you accept what it does:**

- It reads your Claude Code login token from `~/.claude/.credentials.json` and sends it to
  `api.anthropic.com`, the host it came from. It never prints or stores it.
- The endpoint is undocumented and may change. When it fails, the line falls back to Claude
  Code's own weekly figure.
- It runs at most every 5 minutes, in the background, so the line never waits on it.

```sh
curl -fsSL https://raw.githubusercontent.com/roest1/dotfiles/main/claude/statusline/statusline-usage.sh \
  -o ~/.claude/statusline/statusline-usage.sh
chmod +x ~/.claude/statusline/statusline-usage.sh
```

`statusline.sh` uses it only when it sits in the same folder, so deleting the file turns it
off.

## What it shows

![The end of a Claude Code reply, the empty input box, and under it the status line: Opus 5.5 medium, dotfiles main, a context bar with its auto-compact mark at 36k/400k/1M, and weekly 47% all, 65% fable, resets 2d 0h](session.png)

A real session at 136 columns, in a clone of this repo, with `command` pointed at the
clone's `statusline.sh` as above.

| Part | Meaning |
| --- | --- |
| `Opus 5.5 medium` | the model and its effort; `no-think` and `fast` when they apply |
| `dotfiles main` | the repo (or the folder, outside one) and its branch, plus `REBASE`, `MERGING` or `CHERRY-PICKING` mid-operation |
| `▉▉▉│▉▉▉` | the context window. `│` is where auto-compact starts: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` when set, else 400k on a 1M window, else the window itself. Cells past it are darker |
| `36k/400k/1M` | tokens used, the auto-compact mark, the window |
| `weekly (47% all, 65% fable)` | the plan's weekly limits; the Fable figure needs `statusline-usage.sh` |
| `resets 2d 0h` | when the weekly limit resets |

The bar takes whatever width the rest leaves, so the limits end flush right. When the
terminal is too narrow, the Fable figure goes first, then the bar moves to a line of its own,
then the limits go.

## Requirements

- **Claude Code.** It reads the JSON Claude Code sends a status line command on stdin, so it
  does not work with other coding agents, such as Pi.
- **Linux, bash 5 and `jq`.** Tested on Fedora and RHEL. macOS is not supported: its bash is
  3.2.
- **A terminal with true color** and a font that has `▉`.
- For `statusline-usage.sh`: `curl`, and `flock` and `setsid` from util-linux (on Fedora
  and RHEL they already are).

## Taps

When the plan's usage numbers change, the script starts each executable in
`~/.config/dotfiles/statusline.d/` in the background, with the same JSON on stdin, and
discards its output. That is how another tool can collect the plan's usage without a second
status line. With the folder absent it costs nothing.

The reference for how it works is the comment at the top of each script.
