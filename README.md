# dotfiles

Terminal, editor and shell as one versioned unit — wezterm, neovim and bash in a
single repo, with every symlink and every dependency declared in one manifest.
Fedora and RHEL.

## Install

One line on a fresh machine — installs git if needed, clones, and runs `make install`:

```sh
curl -fsSL https://raw.githubusercontent.com/roest1/dotfiles/main/bootstrap.sh | bash
```

It asks where to clone; Enter keeps `~/dotfiles`. With no terminal to ask on (cloud-init,
`ssh host '...'`) it uses `~/dotfiles`, so say where up front:

```sh
curl -fsSL https://raw.githubusercontent.com/roest1/dotfiles/main/bootstrap.sh | DOTFILES_DIR=~/src/dotfiles bash
```

Before it installs anything, it shows what this machine can get, sections and plugins, and
you switch each on or off. Space flips a row, Enter saves and installs, Esc or Ctrl-C stops
with nothing changed. With no terminal it installs every section.

Later runs of the one-liner find that clone on their own. Already cloned, anywhere?
`make install` from inside it, then `exec bash`. To move the clone, do both in one go,
because a new shell in between finds `~/.bashrc` pointing at nothing:

```sh
mv ~/dotfiles ~/src/ && make -C ~/src/dotfiles install
```

The links are replaced in place; nothing is backed up for a move.

That needs no login: the repo is public and clones over HTTPS, and a clone that follows
this config pushes over SSH. Two things stay manual, because they are sign-ins:

- **Claude Code**: `make install` installs it; run `claude` once and sign in. To keep it
  off a machine, switch `claude` off on that screen.
- **Private plugins** (optional): add one on that screen, or put its line in
  `~/.config/dotfiles/plugins` before the one-liner. If it names a GitHub repo over SSH
  and GitHub does not accept a key from this machine, the bootstrap runs `gh auth login`
  (say yes to generating a key) and the plugin clones in the same run. See
  `lib/plugins.sh` for the format.

## What you get

Each section of `deps.conf` is one pillar. Install them all, or name the ones you want
(`make install bash nvim`).

| Pillar | What it gives you |
| ------ | ----------------- |
| `[bash]` | `~/.bashrc`, colors, the prompt, everyday commands (`h` lists them), git and `gh` helpers, `~/.gitconfig` |
| `[uv]` | Astral's uv, kept self-updating, for Python tools |
| `[node]` | Node.js for JavaScript projects, pinned. Nothing else here needs it, so leave it off a machine that has none |
| `[nvim]` | Neovim config with language servers and formatters ([nvim/README.md](nvim/README.md)) |
| `[wezterm]` | The terminal config, the Science Gothic Mono font, and ImageMagick and ffmpeg so Neovim can draw pictures in it |
| `[theme]` | `theme`, a terminal app that picks fonts and colors per lane ([roest1/theme-tui](https://github.com/roest1/theme-tui)). The other terminal apps are [plugins](#plugins) |
| `[claude]` | Claude Code (official installer) and its settings: deny rules for secrets, terminal status and session title hooks |
| `[git-autofetch]` | Fetches and prunes this repo, its plugins and `~/github` every 20 minutes, never pulls or deletes a local branch, and tells each new shell when you are behind |
| `[tailscale]` | Checks that [Tailscale](https://tailscale.com) is its own current package, running and connected, and prints the command for whatever is not. Never installs it or signs in |

### Use a piece on its own

These parts are their own repos, each with an install that needs nothing from here. In
this repo they are git submodules, pinned to a commit and bumped by Dependabot, so a
change there reaches your machines only through a PR here.

| Component | Here at | What it is |
| --------- | ------- | ---------- |
| [roest1/PS1](https://github.com/roest1/PS1) | `ps1/` | The bash prompt: one file, a two-line install |
| [roest1/fonts](https://github.com/roest1/fonts) | `wezterm/fonts/` | Science Gothic Mono, and the catalogue the other fonts install from |
| [roest1/theme-tui](https://github.com/roest1/theme-tui) | `theme/tui/` | `theme`: pick themes, fonts and icons |

The prompt's colors and icons are `PS1_COLOR_*` and `PS1_ICON_*` variables
([list](https://github.com/roest1/PS1#colors-and-icons)); here they go in
`~/.bash_local`, which bashrc loads before the prompt.

Dependabot proposes bumps daily. To bump one now, move its pin to `main` and open the
same PR it would:

```bash
git switch -c ps1-bump
git submodule update --remote ps1
git commit -am "ps1: bump"
gh pr create --fill
```

Once it merges, every machine gets it on `git pull`. Why these are submodules and not
plugins: [docs/decisions/components.md](docs/decisions/components.md). The TUIs' framework,
[roest1/tui-core](https://github.com/roest1/tui-core), is a Cargo dependency of each, bumped in
their own repos with `cargo update -p tui-core`.

## Everything lives in `deps.conf`

One file declares every config symlink and every dependency. **Toggling is
commenting** — there's no flag to remember and no profile vocabulary to learn.

```conf
[nvim]
link  nvim                    ~/.config/nvim
tool  mise||pkg    nvim       neovim     # mise first: RHEL 9's is too old
tool  mise||cargo  stylua
tool  uv||pkg      ruff
# tool  pkg        shfmt                 ← commented out = skipped
post  bun install --cwd nvim/lsp-servers --frozen-lockfile
```

| Line | What |
| ---- | ---- |
| `link <repo-path> <dest>` | a symlink; `~` expands to your home |
| `tool <provider> <command> [package]` | a dependency; package defaults to the command name |
| `post <shell command>` | runs after that section's tools |

| Command | What |
| ------- | ---- |
| `make config` | choose this machine's sections and plugins, any time |
| `make install` | pull this clone and every plugin forward, keeping work not pushed yet, then install what `make config` chose; also how a machine updates |
| `make install nvim` | pull this clone, then one section (repeatable: `make install bash nvim`) |
| `make status` | is this machine what `deps.conf` says? One row per section, then each problem with the command that fixes it. Name a section, or set `VERBOSE=1`, to list every link and tool |
| `make help` | also the steps of install on their own (`link`, `plugins`, `sync`) and work on this repo |

**Adding a program is a new section plus its config file**, and no other edits: the
`Makefile` reads sections from the manifest.

To skip a section on one machine without editing the tracked file, `make config`. The same
screen opens by itself on a first `make install` or `make link`, and after a `git pull` that
brings a new section; otherwise neither asks anything. Switching off a section that is
installed removes nothing. The answers are lines in `~/.config/dotfiles/sections`, where a
commented name is off, so an editor works too. Deleting a line does not skip it. The
one-liner takes a subset too: `DOTFILES_TARGET=bash curl ... | bash`.

### Providers

Each `tool` line names how to install it; `||` is a fallback chain, tried left to right.

| Provider | Use |
| -------- | --- |
| `pkg`    | the system package manager, dnf |
| `mise`   | tools distros don't reliably carry — pinned versions, checksummed downloads |
| `uv`     | Python tools (replaces pip) |
| `cargo`  | compiles from source — slow, prefer `mise` |
| `manual` | an official installer or extracted build is the source; the install lives in the section's `deps.sh` |

**No section but `[node]` needs node, npm or pip.** `[node]` installs Node for your own
projects; the toolchain here is bun and uv. The JavaScript language servers run as
`bun <path>`, and CI proves each one completes a real LSP handshake with node absent.
`[bash]` is near-pure `pkg`, so a locked-down machine can install the whole shell without a
curl-piped installer.

`./tools/adopt.sh <command>` prints a correct `tool` line for something already installed
(provider and package name). It never edits `deps.conf`.

## Plugins

Other repos can ride the same engine: a repo with its own `deps.conf` is a plugin. Add one
with `make config`, or list it yourself in `~/.config/dotfiles/plugins` (machine-local, never
in this repo):

```conf
# name   git-url                            [clone dir]
roest    git@github.com:roest1/roest.git    ~/roest
```

Three terminal apps are plugins anybody can add: `github` (the current repo on GitHub, live;
[roest1/github-tui](https://github.com/roest1/github-tui)), `services` (`systemctl` and
`journalctl` on one screen; [roest1/services-tui](https://github.com/roest1/services-tui)) and
`tasks` (what is slow right now, and every program by its app;
[roest1/tasks-tui](https://github.com/roest1/tasks-tui)):

```conf
github-tui    https://github.com/roest1/github-tui.git
services-tui  https://github.com/roest1/services-tui.git
tasks-tui     https://github.com/roest1/tasks-tui.git
```

`make install` clones what is missing, pulls the rest forward and installs them; `make link`, `check` and `status` include plugins; naming a section (`make install bash`) leaves them alone. No file means no
plugins, and one you cannot clone is skipped — the core never needs any. At a terminal, a
plugin that was just cloned asks which of its sections to run. The answer is in
`~/.config/dotfiles/sections.<plugin>`: no file means all of them, and a list you write
yourself means only those, now and later. To move a
plugin, `mv` its clone, change its clone dir here, then `make install`; leave the line
unchanged and `make install` clones a fresh copy at the old path. A plugin adds shell code by
linking a `*.bash` file into `~/.config/dotfiles/bashrc.d/`, which `~/.bashrc` sources last.

## Machine-local config

One file holds host-specific shell setup, secrets included, and `bashrc` sources it when it
exists:

```sh
touch ~/.bash_local && chmod 600 ~/.bash_local   # paths, exports, PS1 colors, anything sensitive
```

[`bash/bash_local.example`](bash/bash_local.example) has ideas to copy into it, such as a
function that copies a password from the desktop keyring, so the file never holds it.

What dotfiles itself installs and looks like on this machine is in `~/.config/dotfiles/`:

| File | Holds |
| ---- | ----- |
| `sections`, `sections.<plugin>` | what runs here; a commented name is skipped |
| `plugins` | the plugins this machine uses |
| `theme.conf` | fonts, colors and icons, written by `theme` |
| `tz` | your usual time zones, your own first; optional, and only you write it (`tz --help`) |

`make install`, `make link` and `make config` keep the first three complete: they rewrite the lines that
start with `##`, add a section or theme key that is new in the repo, and leave every other
line alone. In `sections`, the `*` line says whether a section added later arrives on (`*`)
or off (`# *`). It is a row in `make config` too. At a terminal you are asked about a new
section either way; `*` is how its box starts.

**They all live in `$HOME`, not in this repo, and that is the security design:** git cannot
commit a file outside its work tree. A gitignored file inside the repo would be protected
only by a rule that `git add -f` overrides. Two layers catch a secret file created inside
the repo anyway:

| Layer | Catches |
| ----- | ------- |
| `.githooks/pre-commit` | a staged secret, before the commit exists |
| CI: *No secret or machine-local files are tracked* | anything that got past the hook, before it reaches `main` |

Both read [`.githooks/secret-patterns`](.githooks/secret-patterns), and `install.sh` turns
the hook on with `core.hooksPath`. GitHub's push protection is on for this repo as a third.

## Layout

```
deps.conf        THE MANIFEST — links + dependencies
Makefile         reads sections from deps.conf
bootstrap.sh     curl-able fresh-machine entry point
install.sh       symlinks (backs up what it replaces, prunes orphaned links)
lib/             the engine: parser, providers, installers, status, plugins
tools/           adopt.sh, usage.sh, mise and lint helpers; media/ records demo clips (make media)
bash/            [bash] — bashrc and the files it sources
ps1/             submodule: roest1/PS1, linked as ~/.bash_prompt
git/             gitconfig, plus GitHub setup notes
uv/              [uv]
nvim/            [nvim] — its own Makefile and README
wezterm/         [wezterm] — config; fonts/ is roest1/fonts
theme/           [theme] — tui/ is roest1/theme-tui
claude/          [claude]; the status line is roest1/claude-statusline
git-autofetch/   [git-autofetch] — the script, its systemd units, the shell notice
tailscale/       [tailscale] — the checks
docs/decisions/  why things are the way they are
```

## Portability is tested, not claimed

`.github/workflows/ci.yml` runs `make link` and full installs in Fedora 45 and RHEL 9
(AlmaLinux) containers, plus shellcheck, manifest validation and supply-chain checks, on
every push.

## Contributing

Portability fixes and machinery bugs are welcome; personal-preference changes
aren't (fork instead — the layout is built for it). See
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT ([LICENSE](LICENSE)). The fonts at `wezterm/fonts/` are the [roest1/fonts](https://github.com/roest1/fonts) submodule, under the OFL.
