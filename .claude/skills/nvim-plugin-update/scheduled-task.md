# The weekly run

A Claude scheduled task follows `SKILL.md` in a throwaway sandbox on Anthropic's cloud.
The task lives in a Claude account, where git cannot see it, so this is the copy to rebuild
it from. Change the task and this file together.

| Setting | Value |
| --- | --- |
| Name | dotfiles: weekly nvim plugin updates |
| ID | `trig_01TZVRuojNLhdHrLjWtF9Wp2` |
| Schedule | `CRON_TZ=America/New_York 0 9 * * 1` (Mondays, 9am) |
| Repository | `https://github.com/roest1/dotfiles`, default branch |
| Model | `claude-opus-5-5` |
| Tools | Bash, Read, Write, Edit, Glob, Grep |
| Connectors | none |

**Why not a systemd timer on one of the machines.** The run starts nvim with plugin code
nobody has approved yet, unattended. In the cloud that code lands in a sandbox with no SSH
key and no home folder, and what it can touch is a pull request a person still has to merge.
A local timer would run it as you, and two machines would open two pull requests. What the
cloud cannot do is look at `:Render` in WezTerm or download tree-sitter parsers (blocked
there), so the pull request lists what to try by hand. Noticing that a machine has not
applied a merged bump is the local half, and that is `lib/nvim_plugins.sh`.

## Prompt

````text
This is the weekly nvim plugin-update run for the roest1/dotfiles repo, which is checked out in your working directory. Run in reasoning effort high: read carefully, this is a supply-chain review.

Follow `.claude/skills/nvim-plugin-update/SKILL.md` from start to finish. Read it in full first; it is the whole procedure, and these notes only adapt it to this cloud machine:

1. The checkout here is a fresh clone, not the user's machine, so working in it on a new branch satisfies the skill's "never touch the user's checkout" rule. Branch from the default branch as `nvim-plugins/<YYYY-MM-DD>` (today's date). If the remote refuses that branch name, use `claude/nvim-plugins-<YYYY-MM-DD>`.

2. The skill needs nvim 0.12. If `nvim --version` is missing or older than 0.12, install the exact version pinned in `mise.toml` (`"aqua:neovim"`), from the URL in `mise.lock` under `[tools."aqua:neovim"."platforms.linux-x64"]` (or the arm64 entry if `uname -m` says aarch64). Verify the tarball's sha256 against that entry's `checksum` before extracting, and stop with a report if it does not match. Extract under a temp directory and put its `bin` first on PATH. Do not install nvim any other way.

3. `$CACHE` for candidates.lua can be any temp directory; nothing persists between runs here.

4. If nothing is `update` or `rewritten`, stop as the skill says: no branch, no pull request, and end with one line saying so.

5. Otherwise push the branch and open one pull request against the default branch with the body the skill describes, using whatever GitHub access this session has. Never merge it, never approve it, and never enable auto-merge. If you cannot open the pull request, push the branch and end your final message with the branch name, the compare URL, and the full body you would have used, so the user can open it.

End with a short summary: plugins moved (with verdicts), anything held or rewritten, and the pull request link.
````
