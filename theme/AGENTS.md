# AGENTS.md — `theme/`

`theme` ([roest1/theme-tui](https://github.com/roest1/theme-tui)), pinned here as a submodule at
`theme/tui`. It is built on [roest1/tui-core](https://github.com/roest1/tui-core) (the framework),
a Cargo git dependency, and its notes are in its own `AGENTS.md`.

The other TUIs on tui-core, `github`, `services` and `tasks`, are plugins: they use nothing from
this repo, and `theme` writes the file nvim and wezterm read
([`docs/decisions/components.md`](../docs/decisions/components.md)). A plugin's `deps.sh` calls
`cargo_install_clone` (`lib/pkg.sh`).

This directory holds no crate of its own: only `deps.sh`, which installs `theme` from its path.

The submodule is one folder down because `theme/deps.sh` belongs to this repo.

`dots`, a console over the Makefile's targets and the sections, was here until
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
  `theme/deps.sh` used to warn and return 0 when Rust was absent, so `make
  install` finished green and left the picker missing — the silently-dead
  install `[nvim]` already learned from. It now fails loudly, because not
  wanting Rust finally has a real place to live: comment `theme` out of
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
  `cargo install --path` in `theme/deps.sh`. CI asserts both halves.
- **A crate is built once per commit, and its `target/` is deleted.** cargo never cleans
  it, and two crates held 1.2 GB for 7 MB of programs. The two halves need each other:
  without the skip, deleting it would compile everything on every `make install`. A tree
  with edits keeps its `target/`. How `theme/deps.sh` knows what is built is in its comment;
  `tools/test-theme.sh` pins it.
- **No bash function may be named after a binary here.** A shell function wins
  over PATH, so a `font()` in `bash_productivity` would silently reinstate the
  picker this replaced. CI asserts it.

## Adding a screen

1. A new repo on tui-core. If it works without this one, make it a plugin: a `deps.conf`, and
   an `app/deps.sh` that calls `cargo_install_clone`. roest1/tasks-tui is one to copy.
2. If this repo's own config needs it, give it a section of its own, with the repo pinned as a
   submodule in the section's folder (the `extract-component` skill has the steps).
3. Do not add keys to `tui_core::nav` for one screen — `Action::Key(char)` is
   the escape hatch, and it exists so the shared table stays shared.
4. Prefer a ROW over a key for anything a newcomer has to discover. `Flow::Push`
   makes a row into a screen.
