# Diagram tools

[mermaid-cli](https://github.com/mermaid-js/mermaid-cli), which nvim's markdown
reader (`:Render`) runs to draw a ` ```mermaid ` block as a picture. Installed
with **bun**, run with **node**.

```sh
bun install --cwd nvim/diagrams --frozen-lockfile   # deps.conf's [wezterm] post step
```

`nvim/lua/external/plugins/markdown.lua` gives the plugin the path of
`node_modules/.bin/mmdc` here. Nothing is put on `PATH`.

## Why a second tree, beside `nvim/lsp-servers`

`nvim/lsp-servers` goes on every machine. This tree is 460 MB of packages and a
410 MB browser, and only a machine someone sits at can show a picture. So
`[wezterm]` installs it, and a box reached over ssh leaves it out. The cost is
that everything that watches `nvim/lsp-servers` has to name this directory too:
Dependabot, `bun audit`, the generated `yarn.lock` and the Socket scan in CI.

## Why node runs it

Every other JS tool nvim uses runs as `bun <path>`, and needs no node. mermaid-cli does not. Measured on 2026-12-08 with bun 1.4.5 and
mermaid-cli 12.2.0: with node off `PATH`, `bun src/cli.js` drew nothing and did
not stop, and in ninety seconds it used five minutes of kernel time and this
machine's memory. With node 24 the same diagram took two seconds.

So this follows the split in
[`docs/decisions/bun.md`](../../docs/decisions/bun.md): bun installs, and node
runs a third-party tool whose bin starts `#!/usr/bin/env node`. Node is its
own section, `[node]`, which a machine may leave off. `markdown.lua` turns diagrams
off where there is no node, and a Mermaid block is then a code block.

Do not add a wrapper that runs it with bun until that is measured again.

## The browser

mermaid-cli draws in a headless Chrome through Puppeteer. Puppeteer's install
script downloads the Chrome it was built against into `~/.cache/puppeteer`, and
bun runs that script. That is the only browser mermaid-cli supports, and
`bun.lock` pins it through Puppeteer's version.

- A Puppeteer bump downloads the next Chrome and leaves the old one. Delete old
  versions from `~/.cache/puppeteer/chrome` by hand.
- CI sets `PUPPETEER_SKIP_DOWNLOAD`, because no job there draws a diagram.
- The plugin starts the browser with all host names resolving to nothing, so a
  diagram in a file from someone else cannot fetch anything.

## Updating

```sh
cd nvim/diagrams
bun update --minimum-release-age=604800   # the seven-day cooldown `make -C nvim servers` uses
bun install --yarn                        # yarn.lock mirrors bun.lock for GitHub's dependency graph
bun audit
```

Commit `package.json`, `bun.lock` and `yarn.lock` together. Dependabot opens the
routine bumps, and `.github/workflows/dependabot-yarn-lock.yml` regenerates
`yarn.lock` on its pull requests.
