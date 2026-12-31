# wezterm

My [WezTerm](https://wezterm.org) config: a tab bar that says what each Claude Code session is doing, its own fonts, and new panes that open where you are, over ssh too.

![One Claude Code tab going through its states, then a tab in each](https://raw.githubusercontent.com/roest1/claude-tab-state/main/tabs.gif)

WezTerm's default look, with only the icons added:

![Five tabs in WezTerm's default look](https://raw.githubusercontent.com/roest1/claude-tab-state/main/by-hand.png)

This config:

![The same five tabs with this config](https://raw.githubusercontent.com/roest1/claude-tab-state/main/dotfiles.png)

What each icon means, and the few lines that add them to a config of your own: [roest1/claude-tab-state](https://github.com/roest1/claude-tab-state).

## Install

With this repo's installer, from a clone: `make install wezterm`. It links the config, installs the fonts and what Neovim needs to draw pictures here, and prints how to get WezTerm if it is missing.

By hand, with WezTerm there already:

```sh
git clone https://github.com/roest1/dotfiles.git ~/dotfiles
cd ~/dotfiles && git submodule update --init wezterm/fonts
mkdir -p ~/.config/wezterm
ln -s ~/dotfiles/wezterm/{wezterm.lua,fonts,themes} ~/.config/wezterm/
wezterm/fonts/install.sh '0xProto Nerd Font' 'Science Gothic'
```

`ln` stops if you have a `wezterm.lua`: move yours away first. The two fonts are the text and the tabs. `FONTS` in [`deps.sh`](deps.sh) has the rest, and a missing one falls back to a font WezTerm has.

The icons also need the [plugin](https://github.com/roest1/claude-tab-state#install) on each machine that runs Claude Code. Without it a tab still shows whether Claude works or has stopped.

Any recent WezTerm runs this. Mine is [a fork](https://github.com/roest1/wezterm/blob/daily/.github/README.md) that adds fixes for pictures and dragging tabs.

## Change it

Fonts, colors and opacity are picked with [`theme`](https://github.com/roest1/theme-tui), or by hand in `~/.config/dotfiles/theme.conf`. The keys are in [`wezterm.lua`](wezterm.lua), under `config.keys`.
