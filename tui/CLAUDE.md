# CLAUDE.md — `tui/`

The Rust terminal UIs. One crate per screen, **one binary per command**, each in its own
repo and pinned here as a submodule: `theme`
([roest1/theme-tui](https://github.com/roest1/theme-tui) at `tui/theme`), `services`
([roest1/services-tui](https://github.com/roest1/services-tui) at `tui/services`) and `tasks`
([roest1/tasks-tui](https://github.com/roest1/tasks-tui) at `tui/tasks`). Their notes
are in their own `CLAUDE.md` or `AGENTS.md`. They share [roest1/tui-core](https://github.com/roest1/tui-core)
(the framework) as a Cargo git dependency, and nothing else, because a font picker,
a list of systemd units and a task manager have nothing else in common.

`github` ([roest1/github-tui](https://github.com/roest1/github-tui)) is a plugin instead, and
why is in [`docs/decisions/components.md`](../docs/decisions/components.md).

This directory holds no crate of its own: only `deps.sh`, which installs each from its path.

`dots`, a console over the Makefile's targets and the sections, was the third until
2026-12-15. It was deleted because it was never used: `make help` lists the targets, and a
section is switched in `make config` (`lib/picker.sh`, which is bash because it runs before
this section is built).

## Why Rust here and not elsewhere

The fzf picker this replaced re-spawned a previewer on **every cursor move** —
~300ms a keystroke, most of it `uv` startup and re-parsing fonts that had not
changed. The architecture was the problem before the language was: a persistent
process parses once and renders from memory.

Rust then buys the rest. Startup is ~1ms against 130ms, and the reticle can
hold 60fps *while* rasterising type. `lib/tui.sh` on `feat/make-console`
advances its animation once per `read -n1 -t 0.03`, so it moves at whatever
rate the terminal delivers keystrokes; here the step is driven by elapsed time
and is the same on any machine. `tui_core::tests::one_big_step_matches_several`
pins that.

## Things not to undo

- **cargo is required, and this section does not apologise for it.**
  `tui/deps.sh` used to warn and return 0 when Rust was absent, so `make
  install` finished green and left the picker missing — the silently-dead
  install `[nvim]` already learned from. It now fails loudly, because not
  wanting Rust finally has a real place to live: comment `tui` out of
  `~/.config/dotfiles/sections`. An opt-out that survives a pull is worth more
  than a skip that pretends the install worked. `ensure_cargo` (lib/pkg.sh)
  installs rustup if it has to; CI asserts there is no second copy of that
  bootstrap here.

  rustup rather than the distro package, which inverts this repo's usual
  preference for the same reason [nvim] does: the workspace sets a
  rust-version floor and distro rust lags it, so a too-old toolchain fails at
  the END of a long install rather than the start.
- **`deps.conf` says `manual`, not `cargo`.** The cargo provider installs by
  crate NAME from crates.io, and `theme` is a name someone else owns there — it
  would install a stranger's crate and report success. The install is
  `cargo install --path` in `tui/deps.sh`. CI asserts both halves.
- **A crate is built once per commit, and its `target/` is deleted.** cargo never cleans
  it, and two crates held 1.2 GB for 7 MB of programs. The two halves need each other:
  without the skip, deleting it would compile everything on every `make install`. A tree
  with edits keeps its `target/`. How `tui/deps.sh` knows what is built is in its comment;
  `tools/test-tui.sh` pins it.
- **No bash function may be named after a binary here.** A shell function wins
  over PATH, so a `font()` in `bash_productivity` would silently reinstate the
  picker this replaced. CI asserts it.

## Adding a screen

1. A new repo on tui-core, pinned here as a submodule under `tui/` (the
   `extract-component` skill has the steps).
2. Add it to `crates=(...)` in `tui/deps.sh` and a `tool manual <name>` line to
   `deps.conf`'s `[tui]`.
3. Do not add keys to `tui_core::nav` for one screen — `Action::Key(char)` is
   the escape hatch, and it exists so the shared table stays shared.
4. Prefer a ROW over a key for anything a newcomer has to discover. `Flow::Push`
   makes a row into a screen.
