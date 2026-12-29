# Bun manages packages; Node runs the tools

**Status:** adopted 2026-11-16 as "remove node", revised 2026-11-17 after it broke
a project, on 2026-11-25 when apt was gone, and on 2026-12-29: node is its own section,
pinned through mise; nvim still needs none.
**Applies to:** every JS project on these machines, `nvim/lsp-servers/`, `nvim/diagrams/`, `bunfig.toml`.

## The split

| job | tool | notes |
| --- | --- | --- |
| install / add / remove packages | `bun install`, `bun add`, `bun add -d` | `bun.lock` is the lockfile. npm, pnpm and yarn are not used anywhere. |
| run a package.json script | `bun run <script>` | bun starts the script; the *tool* inside it picks its own runtime (below). |
| runtime for third-party tooling | **node** | anything whose bin starts `#!/usr/bin/env node`: vite, astro, wrangler, tsc, prettier, eslint. `bun run` already hands these to node when node is on PATH. That is the behavior we want. |
| runtime for your own scripts | bun | `bun scripts/foo.ts`, with no build step and no ts-node. |
| one-off command (scaffold, init) | `bunx <pkg>@<version>` | `bunx create-vite`, `bunx tsc --init`. Pin a version when the result must be reproducible. |
| tool a project runs repeatedly | `bun add -d <pkg>` | then call it from a script. It is in the lockfile, so `bun audit` sees it. |
| global CLI on this machine | mise, or `bun add -g` | prefer mise (pinned and checksummed, see `toolchain-policy.md`). `bun add -g` is unpinned. |

**`bunx` is not an install.** It fetches whatever the registry serves at that moment
and runs it from a cache, so it never appears in a lockfile. That is fine for a
one-off and wrong for anything a project depends on. **In this repo it is `bun`,
never `bunx`**: every JS tool nvim needs is declared in `nvim/lsp-servers/package.json`
and run as `bun <path>`, so audit, the Socket scan and the `yarn.lock` mirror describe
the tree that actually runs.

One tool is the exception to `bun <path>`, and it is not in that tree: mermaid-cli, in
`nvim/diagrams/package.json`, which nvim's markdown reader runs on a machine with a
screen. bun installs it from its lockfile like the rest, and node runs it, as the table
above says for a third-party tool. Under bun with no node on `PATH` it drew nothing, did
not stop, and took a machine's memory (2026-12-08, bun 1.4.5, mermaid-cli 12.2.0). Where
there is no node, diagrams are off and nothing else changes
([`nvim/diagrams/README.md`](../../nvim/diagrams/README.md)).

## Why node stays

The first version of this doc removed node on the premise that "nothing this repo
runs depends on it." That held for dotfiles. It did not hold for the machine.
Reproduced 2026-11-17 in `portfolio`:

- Astro 7 declares `engines.node >=22.23.4`, and apt's node is 18.19.1, so `bun run dev`
  refused to start. Bun was not at fault: `astro`'s bin is `#!/usr/bin/env node`.
- Forcing Astro onto bun (`bun --bun run dev`) printed `ws.WebSocket 'upgrade' event is
  not implemented in bun` (the socket Vite's live reload uses) and never served the page.

Astro, Vite and Cloudflare's dev tooling are built and tested against node. Bun's node
compatibility is good but incomplete, and when it falls short the failure blames the
wrong tool. That is the same argument as the shim rule below. **Bun's speed is in
installs, and installs are where it is used.**

## Installing node: `[node]`, pinned through mise

Node is a section of its own in `deps.conf`, on the mise lane, pinned in `mise.toml` with
its sha256 in `mise.lock`. Renovate bumps it.

**Why not the distro's package**, which is tier 1 in `toolchain-policy.md` and was the answer
from 2026-11-25 to 2026-12-29: its security fixes come late. Measured 2026-12-29 on Fedora 45,
from [nodejs.org's release index](https://nodejs.org/dist/index.json) and
[Bodhi](https://bodhi.fedoraproject.org/updates/?packages=nodejs26&releases=F45):

| security release | upstream | in Fedora 45's updates | days |
| --- | --- | --- | --- |
| 26.12.1 | 2026-10-21 | 2026-12-09 | 49 |
| 26.15.0 (four High CVEs) | 2026-12-07 | 2026-12-27, as 26.15.1 | 20 |
| 24.24.0 (the same four) | 2026-12-07 | not yet: 24.22.3 | 22 and counting |

A pin waits for Renovate's seven-day `minimumReleaseAge`, a merge and `make install`. Node has
its own Renovate rule for this: on the monthly schedule the other pins keep, the December
release would have waited until January and been no faster than Fedora. The cost is up to a few
PRs a month, since Renovate cannot tell a security release from any other.

- **Which major:** the newest LTS. Renovate's
  [node versioning](https://docs.renovatebot.com/modules/versioning/node/) offers a major only
  once it is LTS.
- **A project that needs another version** pins node in its own `mise.toml`
  (`mise use node@<x>` in that directory), and mise switches when you `cd` into it.
- **nvm, fnm, Vite+** are each a second version manager beside mise, which recreates
  the problem `tool-duplication.md` documents.
- **Docker** fits a deployed service, not a dev server you edit live.

Node ships npm. It stays installed and unused, and nothing calls it.

**No other section may need node.** nvim's servers run under bun, and a machine with no JS
projects can leave `[node]` off. CI rejects node declared in any other section.

A machine that has the distro's node removes it before its first `make install node`, because
`make install` leaves a command that is already there alone:

```bash
sudo dnf remove 'nodejs*'
make install node
type -a node   # expect only the mise shim
```

Go back to the distro's package if its security releases start arriving within the week.

### History: the Ubuntu box, 2026-11-17

Before apt was dropped, node went onto the Alienware WSL box through mise
(`mise use -g node@26`), and apt's copy came out so that nothing on PATH shadowed it:

```bash
sudo apt remove nodejs npm && sudo apt autoremove
type -a node   # expect only the mise path
```

`apt remove nodejs npm && apt autoremove` removed 425 packages. Most were Debian's
node module packages (`node-*`, `libjs-*`) and apt's own node 18, npm 9, eslint 6, webpack,
terser and handlebars, none of which anything here uses. The full list with versions is in
`~/.local/state/dotfiles/apt-node-removed-2026-11-17.txt` on that machine.

Four were not node, and went only because node's dev packages had pulled them in:

| package | what it gave you | when you'd notice | restore |
| --- | --- | --- | --- |
| `libnotify-bin` (+ `libnotify4`) | `notify-send` | **`alert` in `bash/bashrc` now fails** with `notify-send: command not found` | `sudo apt install libnotify-bin` |
| `libssl-dev` | OpenSSL C headers | building something that links OpenSSL: a Rust crate using `openssl-sys`, `pyenv`/mise compiling Python | `sudo apt install libssl-dev` |
| `libuv1-dev` | libuv C headers | compiling a native libuv binding (rare) | `sudo apt install libuv1-dev` |

The other machines in the fleet still have whatever their distro installed alongside
node. Check them before assuming this table applies to them.

## No node shim, including `bunfig.toml` `[run] bun = true`

That setting "prepends `$PATH` with a `node` symlink that points to the `bun` binary,"
so it *is* a node shim, forbidden for the reason above. Prettier's `--stdin-filepath`
exits 0 and writes nothing under bun. Behind a shim that reads as "the tool is broken,"
not "this is bun." The setting is also only read from a project-local `bunfig.toml`;
`~/.bunfig.toml` is ignored for `bun run`.

## Revisit when

Astro and Vite list bun as a supported dev runtime, not just a package manager. Until
then, bun installs and node runs.
