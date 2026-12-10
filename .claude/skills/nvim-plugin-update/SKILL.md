---
name: nvim-plugin-update
description: Propose updates to the nvim plugins pinned in nvim/nvim-pack-lock.json, after reading each plugin's diff for supply-chain risk and for breakage against this config, as one pull request. Use when asked to update, bump or check the nvim plugins, when running on the plugin-update schedule, or when asked what `:lua vim.pack.update()` would change.
---

# Update the nvim plugins

This is the plugin lane's version of what Dependabot and Renovate do for the
other lockfiles (`docs/decisions/toolchain-policy.md`, the table under
"Every version PR"): a pull request that waits out the same 7-day cooldown.
What it adds is a reading of the code. No advisory database covers nvim
plugins, so the pinned commit, and someone reading what moves it, are the only
screen. You are the someone; the user reads your report and merges.

Never switch, reset or commit on the user's `~/dotfiles` checkout. Work in a
fresh clone or worktree on a new branch, `nvim-plugins/<YYYY-MM-DD>`. Never
merge the pull request.

Do not run `vim.pack.update()` to find updates. It moves the user's installed
plugins, and without `force` it waits on a confirmation buffer no one is
there to answer. The script below reads the same sources with git instead.

## 1. Find what can move

```sh
nvim -l .claude/skills/nvim-plugin-update/candidates.lua \
  nvim/nvim-pack-lock.json "$CACHE" 7 > candidates.jsonl
```

`$CACHE` is a scratch directory; keep it between runs if you can. Each line is
one plugin, with the `cooldown` it was held to: a few plugins are exempt, and
`COOLDOWN_DAYS` in the script says which, who decided and why. Exempt plugins
get the same reading in step 2; say in the report when one moved to a commit
younger than 7 days. Act on its `status`:

- `update`: review it, step 2. `to` is the newest commit at least 7 days old
- `current`, `cooling`: list them in the report (with `waiting`, the number of
  commits still cooling) and nothing else
- `rewritten`: the pinned commit is no longer on its branch (the default one,
  or the one the plugin's `version` names). Do not
  update it. Report it as a finding: a force-push is how a hijacked plugin
  hides what changed
- `error`: report the error; do not guess

If nothing is `update` or `rewritten`, stop: no branch and no pull request.
Say so in one line.

## 2. Read each diff

In the plugin's cache clone: `git log --format='%h %an %ad %s' <from>..<to>`,
then `git diff <from> <to>`. Read every changed Lua, Vim script, shell or
Python file in full, not only the stat. Then answer two questions per plugin.

**Is anything in it hostile or newly dangerous?** Look for:
- new process, file or network access: `vim.system`, `vim.fn.system`,
  `jobstart`, `io.popen`, `os.execute`, `os.remove`, `curl`, `wget`, `http`
- code built at runtime: `load`, `loadstring`, `dofile` on anything that is
  not a file the plugin ships; long base64 or hex blobs; minified Lua
- changes to build steps, Makefiles, install hooks, or anything run on
  install or update (this repo runs `build` hooks from `plugins/<name>.lua`)
- a new author, or one who has not committed before, touching any of the above
- binary files added

A hit is not automatically a refusal: a formatter calling `vim.system` is its
job. Say what the code does and whether it fits what the plugin is for.

**Will it break this config?** Find what the config uses: the plugin's file in
`nvim/lua/external/plugins/`, and `grep -rn "require('<module>"` across
`nvim/lua`. Check every option key, function, command and highlight group used
there against the diff: renamed, removed, deprecated, or a changed default.
Also check whether the plugin now needs a newer nvim than `nvim --version`.

Give each plugin one verdict: **update**, **hold** (say what would change your
mind), or **needs you** (say exactly what the user must check).

## 3. Apply and test

Test against an isolated nvim, never the user's. Start it once on the old
lockfile, to know which messages were already there (a machine without the
language servers installed warns about them, and that is not news):

```sh
T=$(mktemp -d)
mkdir -p "$T/config" && ln -s "$PWD/nvim" "$T/config/nvim"
export XDG_CONFIG_HOME="$T/config" XDG_DATA_HOME="$T/data" \
       XDG_STATE_HOME="$T/state" XDG_CACHE_HOME="$T/cache"
startup() { nvim --headless -c "lua require('external.plugins').sync()" \
  -c "redir! > $T/$1 | silent messages | redir END" -c 'qa!'; }
startup before
```

For each **update**, replace its `"rev"` in `nvim/nvim-pack-lock.json` with
`to`. Edit only the hash so the file stays as vim.pack writes it. Then:

```sh
startup after && diff "$T/before" "$T/after"
make test   # the repo root's: plugins_spec (list vs lockfile) and theme specs
```

A message in `after` that is not in `before` is a finding. For each updated plugin that has a
health check, run `:checkhealth <name>` in the same isolated nvim and report
any new ERROR. If a test fails because of an update, set that plugin back to
its old rev, mark it **hold**, and say why.

`scaled_markdown.nvim` has its own smoke test, because `:Render` is the only
way it gets used: open a markdown file with headings, a list, a table and a
`> [!NOTE]`, run `:Render`, and check that the buffer attached with no error.
It cannot show you the pictures; say so.

## 4. Open the pull request

One commit, `nvim: plugin updates <YYYY-MM-DD>`, holding only the lockfile.
The pull request body:

1. One line per plugin moved: name, `from`..`to` (short hashes, linked to the
   compare view), commit count, verdict
2. Findings, worst first: anything from the hostile-code check, then breakage
3. Held, rewritten and errored plugins, each with its reason
4. Still cooling: name and `waiting`
5. What to try by hand after `make -C nvim sync`, for each plugin moved:
   the commands and keys that use it

Keep it in plain words; the user reads it on a phone. If a finding is
serious enough that the user should not merge anything, put it as the first
line of the body.
