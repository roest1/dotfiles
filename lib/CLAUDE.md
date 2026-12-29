# lib/ — the engine

`manifest.sh` parses `deps.conf`, `link.sh` is the single implementation of symlinking,
backups, and orphan pruning (shared by `install.sh` and `run.sh`), `providers.sh` maps a
provider to an installer and walks `||` chains, `pkg.sh` is the only implementation of
"install a tool", `install_ui.sh` manages `make install`'s persistent log
(`~/.local/state/dotfiles/install.log`), output classifier (`❌`/`⚠️`/changes), and pinned
final panels, `run.sh` runs sections (`run_install`, `run_tools`, `run_check`), `status.sh`
compares the machine with the manifest, `plugins.sh` runs other repos through the same
engine, `update.sh` pulls this clone and its plugins forward as `make install`'s first step and names them
for `git-autofetch`, `submodules.sh` checks out submodules that are not checked out (for `install.sh`
and the `post-merge` hook), `nvim_plugins.sh` compares the installed nvim plugins with
their lockfile (for `status.sh` and `git-autofetch --report`), `machine.sh` keeps the
files in `~/.config/dotfiles` complete (tests: `tools/test-machine.sh`), `picker.sh` is the screen that asks what goes in them
(tests: `tools/test-picker.sh`). The rules for using them are in the root `CLAUDE.md`; what
follows is what you need before editing `status.sh` and the two escape files.

## `make status` (`status.sh`)

It prints with `install_ui.sh`'s row, rule and command helpers, so the two commands read
as one, but keeps its own findings (`DOTFILES_STATUS_DIR`) and never opens the install log.
`make status` creates that directory, so the core and every plugin, each its own process,
land in one set of panels.

**To add a check:** report through `_st_bad` (drift, the exit code), `_st_warn` (needs you,
not drift) or `_st_note` (nothing to fix), plus `_st_line` for the detail view, and call it
from `_status_section` or, for a fact about the machine that no section declares, from
`status_machine`. Print nothing yourself. Then test both directions in
`tools/test-status.sh`: it fires on the broken case and is quiet on the healthy one.

- **Every fix is a command the user runs.** Status never changes the machine.
- **Never suggest a `dnf` or reboot command.** The work RHEL box is change-controlled, so
  pending updates and a newer kernel are notes.
- **No network.** Pending updates come from dnf's cache, "behind" from the last fetch.

### The font check

It admits a limit rather than answering. It reports what a program can prove: the files
are where `font_dirs` points, what `wezterm ls-fonts` resolved the family to, and that
every lane names a family this machine has. **Only that counts as drift.** Whether
wezterm draws the lanes is for an eye, so `make status wezterm` (or `VERBOSE=1`) also runs
`theme show`, whose carrier prints real SGR 6 and SGR 5 text. The carrier is unreadable
over ssh, in a pipe and on any other terminal, and counting it would report red on
machines that are fine. This replaced a `wezterm/MIN_VERSION` floor that inferred
render-time behavior from a build stamp; don't restore it, for the reason in
`wezterm/deps.sh` — a floor cannot fail safe, so every build above it passed untested and
the silent failure survived inside a green tick.

## `sgr.sh`: the Science Gothic Mono carrier (SGR 6)

`make` output is rendered in Science Gothic Mono, and the carrier is `SGR 6`.
`lib/sgr.sh` is the only thing that emits it, and every escape it defines is empty
unless **all three** of `[ -t 1 ]`, `TERM_PROGRAM=WezTerm`, and a linked
`~/.config/wezterm/fonts` hold. That guard is not belt-and-braces; each condition is a
different failure. Without the tty half, escapes reach a pipe — and CI itself greps
`make check bash | tee`. Without the WezTerm half, SGR 6 means what it actually says on
every other terminal: **rapid blink**, over ssh, in GNOME Terminal, in a plain console. And being
*in* WezTerm still isn't enough, because WezTerm only honours the attribute if this
repo's config is the live one — on a machine that hasn't run `make link`, or one
pointed at a stock config, it blinks again. The linked font directory is the cheapest
true proxy for that, since `deps.conf` links config and fonts together. All three
directions are asserted in the `engine` CI job, because none of them is visible to
whoever writes the code — they're always in WezTerm, always on a tty, always linked.

Italic looks like the obvious carrier and is wrong: rose-pine italicises nvim's
comments, so the whole editor would silently change font. Why blink is the only
attribute available, and why there is no third carrier: `wezterm/CLAUDE.md`.

## `tty.sh`: escapes that need a terminal, not a particular one

**`lib/tty.sh` is the sibling file, and the split between them is the guard,
not the feature.** It holds the escapes that need a terminal but
nothing about *which* terminal — the green/red/yellow marks in `make status`,
and the decrypt animation on `make help`'s banner. Green means green and `\r`
means `\r` everywhere, where SGR 6 means *rapid blink* off this setup.

So the two files ask different questions. `sgr.sh` asks "is this WezTerm,
running our config". `tty.sh` asks "is this a terminal at all, and does its
owner want decoration" — a tty, `TERM` not `dumb`, and `NO_COLOR` unset.
**`NO_COLOR` is tested for being SET, not for being non-empty**: the spec says
any value including the empty string means no, and `[ -n "$NO_COLOR" ]` is
exactly how that gets missed. CI asserts the empty case on its own for that
reason. `TERM=dumb` is the value defined as having no capabilities, so CSI
lands in it as literal text — an animation there is not a degraded effect,
it is garbage.

The animation is gated on `NO_COLOR` too, which reads past the letter of a
spec that only governs color. It is right anyway: the banner is decoration by
exactly the argument `NO_COLOR` is making, and someone who asked for less has
not asked for more. `TTY_ANIM` is computed separately from the color block so
the two can diverge if that turns out to be wrong. Folding the two together would have put two
different guarantees behind one set of variables whose header promises "empty
unless all three hold", and a caller could no longer tell which it was getting.

The cost is real and worth naming: the CI row that used to assert **no escape
at all** reaches a non-wezterm tty can no longer say that, because the banner
legitimately animates there. It now asserts the absence of both *carriers*
(SGR 6 and SGR 5) instead, plus the presence of the cursor-hide escape — that
last one in the other direction, so `lib/tty.sh` cannot quietly acquire
`lib/sgr.sh`'s three conditions and go plain everywhere without failing.
Probing that with `\r` would have passed vacuously: `script(1)` writes CRLF,
so a carriage return is in the capture whether anything animated or not.

## The `make help` banner animation

**`tty_banner` runs two effects on ONE frame clock**: the banner decrypts
while every menu row types out. Sharing the clock is why they compose — run
in sequence they would be two delays stacked and `make help` would cost the
sum; together the whole thing is one ~400ms budget. The budget is a TOTAL,
not a per-character delay, because the obvious 50ms-a-character spelling gets
slower every time a target is added, silently.

**The rows type in PARALLEL, not one after another.** Sequentially, 22 rows
at any readable speed is several seconds. In parallel the menu costs the same
as its longest row — and because typing runs left to right and `make <target>`
is the left column, the useful half is legible at ~25% of the budget, with the
descriptions you already know arriving last.

There was an intermediate design where only the banner animated and the menu
printed instantly, and the reason it lost is worth keeping: it was chosen
because a *sequential* typewriter leaves the menu unreadable for its whole
duration, which is a real cost on the command you run when you are lost. The
parallel version does not have that property, which is what made the trade
affordable. If this ever feels like a tax again, that intermediate shape is
the fallback, not "make it faster".

That buys two more preconditions, both decided *before* anything is printed,
because once a half-drawn menu is on screen there is no safe way back — the
same cursor movement would be needed to undo it. The output must fit the
screen, and no line may wrap: a wrapped line occupies two screen rows, so the
up-count undercounts and the cursor scribbles into the middle of the menu.
Measuring the width means stripping the escapes first, since the SG codes are
zero-width on screen but are characters in the string.

Scrolling is *not* one of the failure modes, which is the case that looks
fatal and isn't: relative cursor movement survives a scroll, because the
banner and the cursor move up together. Running `make help` at the bottom of
a full screen is fine.

**CI compares the animation's FINAL FRAME against the plain render**, and
that is the assertion worth keeping rather than the byte-order one it
replaced. The animation may hide characters that are about to arrive; it may
never drop one. A bug in the escape-aware prefix walk would truncate a row and
the final frame would still look entirely plausible — only the comparison
catches it. (A row cannot be cut with `${row:0:k}`: the SG codes are
zero-width on screen but real characters in the string, so slicing by
character both miscounts and can sever an escape, leaving the terminal in
whatever state the fragment implied. Each row is walked once and snapshotted
at the frame points instead.)

Both CI rows drive `script(1)` with an explicit `stty rows 50 cols 200`. A
runner's pty is unsized until something sets it — `stty size` reports `0 0` —
so without it the animation would correctly decline and the row asserting it
happens would fail for a reason unrelated to the guard being tested.

**The screen size comes from `stty size < /dev/tty`, never `tput`.** `tput
lines` needs a valid `$TERM` and exits 2 with *"No value for $TERM and no -T
specified"* without one — and CI sets no TERM, so the tput version declined on
every runner and failed the row asserting the animation happens. `stty` reads
the ioctl and never consults terminfo, so it answers in strictly more places.
It has to read `/dev/tty` rather than fd 1: inside `$( )` fd 1 is the capture
pipe, so `stty size <&1` reports *"Inappropriate ioctl for device"*.

## The picker (`picker.sh`)

- **Nothing is written before the Enter that saves**, and then each file once, whole: the answers go into
  `machine_sync_sections` and `machine_sync_plugins` as lists of names, not as a second pass
  over the file. It reads the files back and stops the install when they disagree.
- **Ctrl-C is a key, not a signal** (`stty intr undef`). As a signal it reaches make and
  `bootstrap.sh` in the same moment, and the terminal was left without echo. `stty -isig`
  does not do it: bash's `read` turns `isig` back on.
- **Enter saves only once the cursor has been on every new row.** Until then it goes to the
  next one, and the key line says so. When it always saved, a second new section could be
  installed without being noticed. Being on a row counts, however the cursor got there:
  asking for an Enter on each would send people back over rows they had already read.
- **A key press forks nothing.** Everything a row shows is worked out when the screen opens.
- **`bootstrap.sh` asks before `make` does**, because a plugin added on the screen can need the
  GitHub login that comes next. `make install` then finds nothing left to ask, except which
  sections of a plugin it has just cloned.

## The `make install` transient stream drawer (`lib/install_ui.sh`)

`make install` shares `TTY_ANIM` with `make help` (tty, `TERM != dumb`, `NO_COLOR`
unset, UTF-8 locale, and `VERBOSE` unset) to draw an ephemeral per-section
drawer (braille spinner, active step label + live elapsed timer, up to 3 lines
of cleaned output, and a statusline-style `▉` gradient/sheen progress bar) that
collapses into one permanent summary row when each section finishes.

- **Auto-wrap off while drawing (`TTY_NOWRAP` / `TTY_WRAP`):** Wide glyphs
  (`✅`, `⚠️`, `❌`) take 2 terminal columns for 1 character, so length-based
  truncation can still wrap on narrow (60-col) terminals and break cursor-up
  math. Wrapping is disabled for the draw call and restored immediately after
  and in `INT`/`TERM`/`EXIT` traps alongside `TTY_SHOW`.
- **Regular-file log tailing + `$rc_file` completion:** Steps write to a regular
  temp file rather than a pipe, and partial lines are joined across reads. A
  leaked background child holding stdout open cannot stall the drawer waiting
  for pipe EOF.
- **Unified prompt pausing (`install_ui_pause` / `install_ui_resume` in
  `lib/tty.sh`):** Marker-file handshake with a 0.6s timeout so `sudo`
  (all three sites in `lib/pkg.sh`) and SSH prompts (`submodules.sh`,
  `plugins.sh`, `theme/deps.sh`) clear the drawer even when their own stdout is
  redirected, and a dead UI can never hang the install. Pause around the step
  that can prompt and nothing longer: `theme/deps.sh` pauses for `cargo fetch`
  only and builds `--offline`, because pausing around a whole build blanks the
  drawer for minutes.
- **Steps run in a background worker,** so a `PATH` change made by one step
  (an installer adding its bin folder) does not reach the next. It works
  because `_run_ensure_tool_paths` in `lib/run.sh` puts every tool folder on
  `PATH` up front. A new installer that uses a folder of its own must add that
  folder there too.
