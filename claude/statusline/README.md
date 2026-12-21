# Claude Code status line

A status line for [Claude Code](https://code.claude.com/docs/en/statusline): the machine's
name, model and effort, repo and branch, a bar of the whole context window with the
auto-compact mark in it, and the plan's weekly limits. It is part of
[roest1/dotfiles](../../README.md), and it is also two files you can install on their own.

![The status line at 136, 100 and 64 columns, always one line: host, model, repo and branch, the context bar filling with its auto-compact mark, and the weekly limits; at 100 columns the Fable figure and the reset time are gone, at 64 the limits, the host and the repo and branch too](demo.gif)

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

### Optional: GitHub markers and the pull request

`statusline-github.sh` adds what [roest1/PS1](https://github.com/roest1/PS1) shows around the
branch: 🌎 or 🔒 for a public or private repo, 🛡️ for a branch with protection rules, and
the branch's open pull request as a link, `#217`, in the color of its review state (yellow
pending, green approved, red changes requested, grey draft). Ctrl+click opens it.

```sh
curl -fsSL https://raw.githubusercontent.com/roest1/dotfiles/main/claude/statusline/statusline-github.sh \
  -o ~/.claude/statusline/statusline-github.sh
chmod +x ~/.claude/statusline/statusline-github.sh
```

It asks GitHub through `gh`, logged in, at most once a minute per repo and branch, in the
background. A branch shows its markers one refresh after the answer arrives.

Then turn off Claude Code's own PR badge, which would show the same number again under the
status line:

```sh
~/.claude/statusline/statusline.sh --setup
```

It sets `"prStatusFooterEnabled": false` in `~/.claude.json`, Claude Code's global config
(**Show PR status footer** in `/config`; it is not a `settings.json` key), changing nothing
else there and nothing when it is already off. Run it again after an update: an open Claude
Code session can save an older copy of that file and turn the badge back on. To get the
badge back, delete `statusline-github.sh` and turn the setting on in `/config`. When the
badge is on, Claude Code also hands the PR to the status line, which then prefers it to its
own answer.

Each marker can be replaced or hidden, in the `env` block of `~/.claude/settings.json`:
`STATUSLINE_ICON_PUBLIC`, `_PRIVATE`, `_PROTECTED`, and `_PR` (the `#` before the number).
Empty hides it. For an icon that is not one double-width emoji, also give its width, such as
`"STATUSLINE_ICON_PROTECTED_W": "1"` for a Nerd Font glyph.

### The status row

A second row, flush right, says what the prompt's right side says:

```
1 unmerged  2 staged  1 unstaged  3 untracked  🔼2 🔽1  [11/11 ✅ 22h]
```

Those are files left conflicted, the
working tree, commits to push and to pull, and this commit's GitHub Actions with the age of
its newest run. It shows only what is true, so a clean, pushed branch shows only its CI.

The counts come from one `git status`, run in the background at most every 3 seconds, so
they trail the tree by a few seconds. That `git status` never takes git's index lock. CI
needs `statusline-github.sh`. To turn the row off, and with it every `git status`, set
`"STATUSLINE_GIT_ROW": "0"` in the `env` block. Its icons are `STATUSLINE_ICON_AHEAD`,
`_BEHIND`, `_CI_PASS`, `_CI_FAIL`, `_CI_RUN` and `_TMP` (the ⚠️ before the temp folder's
warning), set the same way as the markers.

### In Antigravity CLI (agy)

The same script draws agy's status line: agy sends a status line command nearly the input
Claude Code does, and the script tells them apart by its `"product": "antigravity"`. Add it
to `~/.gemini/antigravity-cli/settings.json`, or pass it for one session with `agy
--settings`:

```json
"statusLine": {
  "type": "command",
  "command": "/home/you/.claude/statusline/statusline.sh"
}
```

What differs there (agy 1.5.29):

- The limits are agy's own, from its input: the Gemini 5-hour and weekly quota, or the
  third-party one when the model is not Gemini. `statusline-usage.sh` and the taps are
  Claude's and never run.
- The bar has no auto-compact mark, since agy does not say where it compacts: it is
  `312k/1M`, used and the window.
- No animation while idle: agy runs the command when something changes, not every second,
  and `refreshInterval` does nothing.
- No 🌍, 🛡️, pull request or CI: agy does not send the repo's GitHub owner and name, which
  `statusline-github.sh` needs. The status row's counts still show.

## What it shows

![The end of a Claude Code reply, the empty input box, and under it the status line: Opus 5.5 medium, dotfiles main, a context bar with its auto-compact mark at 36k/400k/1M, and weekly 47% all, 65% fable, resets 2d 0h](session.png)

A real session at 136 columns, in a clone of this repo, with `command` pointed at the
clone's `statusline.sh` as above. It predates the host in front of the model; with
`STATUSLINE_HOST` empty the line still looks like this.

| Part | Meaning |
| --- | --- |
| `laptop` | the machine the session runs on, as the prompt's `\h` gives it. `STATUSLINE_HOST` in the `env` block of `~/.claude/settings.json` replaces it; empty hides it |
| `Opus 5.5 medium` | the model and its effort; `no-think` and `fast` when they apply |
| `dotfiles main` | the repo (or the folder, outside one) and its branch, plus `REBASE`, `MERGING` or `CHERRY-PICKING` mid-operation |
| `🌎` `🛡️` `#217` | public (or 🔒 private) repo, protected branch, the branch's open pull request; need `statusline-github.sh` |
| `▉▉▉│▉▉▉` | the context window. `│` is where auto-compact starts: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` when set, else 400k on a 1M window, else the window itself. Cells past it are darker |
| `36k/400k/1M` | tokens used, the auto-compact mark, the window |
| `weekly (47% all, 65% fable)` | the plan's weekly limits; the Fable figure needs `statusline-usage.sh` |
| `resets 2d 0h` | when the weekly limit resets |
| `2 staged  1 unstaged  [11/11 ✅ 22h]` | the status row, on a line of its own; see above |

The bar takes whatever width the rest leaves, so the limits end flush right. The line never
wraps to a second one: when the terminal is too narrow, pieces go, in this order: the Fable
figure, the reset times, the bar's spare cells, the limits, the host, the repo and branch, the
bar. The status row drops pieces in the prompt's order: untracked, unstaged, staged,
ahead/behind, CI, unmerged.

## Requirements

- **Claude Code or agy.** It reads the JSON either sends a status line command on stdin, so
  it does not work with other coding agents, such as Pi.
- **Linux, bash 5 and `jq`.** Tested on Fedora and RHEL. macOS is not supported: its bash is
  3.2.
- **A terminal with true color** and a font that has `▉`.
- For `statusline-usage.sh`: `curl`, and `flock` and `setsid` from util-linux (on Fedora
  and RHEL they already are).
- For `statusline-github.sh`: `gh`, logged in (`gh auth login`), a color emoji font in the
  terminal, and a terminal that opens OSC 8 links (WezTerm, Kitty, iTerm2) for the PR link.

## Taps

When the plan's usage numbers change, the script starts each executable in
`~/.config/dotfiles/statusline.d/` in the background, with the same JSON on stdin, and
discards its output. That is how another tool can collect the plan's usage without a second
status line. With the folder absent it costs nothing.

The reference for how it works is the comment at the top of each script.
