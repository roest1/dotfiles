# WezTerm Cheatsheet

## Live bindings (`wezterm.lua`)

Leader is **`Ctrl+p`** (*p* for pane — mirrors Vim's `Ctrl+w`). Status pills appear in the right corner of the tab bar when a mode is active: **`PANE`** (leader armed), **`RESIZE`** (repeat-resize active), or **`ZOOM`** (current pane is zoomed).

### Panes & splits (everyday workflow — no mux server required)

| Keys | Action | Vim equivalent |
| --- | --- | --- |
| `Ctrl+p` then `v` | Split side-by-side (vertical divider) | `:vsp` / `Ctrl+w v` |
| `Ctrl+p` then `h` | Split top/bottom (horizontal divider) | `:sp` / `Ctrl+w s` |
| `Ctrl+h / j / k / l` | Move seamlessly across Neovim splits (including Oil) **and** WezTerm panes (auto-unzooms if zoomed) | `Ctrl+h/j/k/l` |
| `Ctrl+t` | New tab | `:tabnew` |
| `Ctrl+Shift+t` | New tab on **this** machine, even from an ssh pane | — |
| `Ctrl+p` then `z` | Zoom / unzoom current pane (fullscreen toggle; shows `ZOOM` pill) | *(reversible `Ctrl+w o`)* |
| `Ctrl+p` then `q` | Close current pane (prompts to confirm; `Ctrl+d` closes a shell immediately) | `:q` / `Ctrl+w q` |
| `Ctrl+p` then `H / J / K / L` | Resize pane (5 cells) and stay in **`RESIZE`** mode — keep pressing `H/J/K/L` (with or without `Ctrl`/`Shift`) until you type anything else, press `Esc`/`Enter`, or pause 1.5s | `Ctrl+w > / < / + / -` |
| `Ctrl+p` then `p` | Visual pane picker (`PaneSelect`) | — |

A split, a new tab (the `+` button too) and a new window (`Ctrl+Shift+n`) open **where you are**: same machine, same folder. In an ssh pane that is a new login to the same host, over the first one's connection, so a password is asked for once.

### Selecting with the mouse

Letting go of a selection copies it, and **`copied 72 chars to clipboard`** shows for three seconds: over the input box in agy, where Claude Code puts its own, and in the right corner of the tab bar anywhere else. In a program that takes the mouse itself (Claude Code, nvim), hold `Shift` while dragging to select with WezTerm.

### Pasting a screenshot over ssh

`Ctrl+v` with a picture on the clipboard, in an ssh pane, saves it on that machine in `~/.cache/pasted-images` and pastes the path, which Claude Code attaches. The first time for each host it asks, and `~/.config/dotfiles/image-hosts` keeps the ones you said yes to. Copies are deleted by the first paste after they are 7 days old. In a local pane, and in nvim, `Ctrl+v` is the program's own.

### Escape hatches & window controls

| Keys | Action |
| --- | --- |
| `Ctrl+p` then `Ctrl+p` | Send a literal `Ctrl+p` to the app (e.g. nvim completion/Telescope previous item, Oil preview, or bash previous history) |
| `Ctrl+p` then `Ctrl+l` | Send literal `Ctrl+l` (clear screen inside a split tab; unsplit tabs pass `Ctrl+l` straight through) |
| `Ctrl+Shift+G` | Cycle reader-mode side gutters (0% → 15% → 25%) on tabs with a Claude Code or `agy` pane |
| `Ctrl+Shift+E` | Rename active tab (empty clears override) |
| `Ctrl+Shift+I` | Toast current pane title + foreground process name (debug aid) |
| `Ctrl+p` then `w` | Fuzzy workspace switcher (when using mux sessions) |

---

## Mux server & sessions (optional — persistence, remote, agents)

You do **not** need the mux server for splits/panes above. Use this layer when you want sessions to survive closing the GUI or be reachable by other devices / `wezterm cli`.

### Mental model

| WezTerm | tmux equivalent |
| --- | --- |
| mux server (`wezterm-mux-server`) | tmux server |
| domain (`mux`, `SSHMUX:host`, TLS) | connection to the server |
| **workspace** | **session** |
| window | real OS window |
| tab | window |
| pane | pane |

Panes live in tabs, tabs in windows, windows in workspaces. `wezterm.lua` already declares the `mux` unix domain at `$XDG_RUNTIME_DIR/wezterm/sock`.

### Sessions (workspaces)

| Task | How |
| --- | --- |
| Start / attach to the mux | `wezterm connect mux` (spawns the server if not running) |
| List workspaces | `wezterm cli list --format json \| jq -r '.[].workspace' \| sort -u` |
| List clients attached | `wezterm cli list-clients` |
| Switch workspace | `Ctrl+p` then `w` (or `CTRL+SHIFT+P` → "Switch to workspace") |
| Rename workspace | `wezterm cli rename-workspace --workspace old new` |
| Kill a workspace | kill its panes: `wezterm cli kill-pane --pane-id N` for each |
| Kill the whole server | `pkill -f wezterm-mux-server` |

### Panes — CLI

```bash
wezterm cli list                        # windows/tabs/panes with ids + workspace
wezterm cli split-pane --right          # or --left --top --bottom
wezterm cli split-pane --bottom --percent 30
wezterm cli split-pane --right -- htop  # run a program in the new pane
wezterm cli activate-pane --pane-id 3
wezterm cli activate-pane-direction Left
wezterm cli zoom-pane --zoom            # --unzoom / --toggle
wezterm cli kill-pane --pane-id 3       # no prompt
wezterm cli spawn                       # new tab
wezterm cli move-pane-to-new-tab --pane-id 3
```

`--horizontal` is equivalent to `--right`; with no direction given the default is `--bottom`. If `--pane-id` is omitted it uses `$WEZTERM_PANE`.

Run `wezterm show-keys --lua` to dump your effective bindings in copy-pasteable form.
