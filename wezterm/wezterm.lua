local wezterm = require("wezterm")
local act = wezterm.action

-- A plain table, not wezterm.config_builder(). The builder checks every
-- assignment as it is made, about 6ms each and 80ms for this file, and every
-- tab switch that changes the window's font re-runs the file with the window
-- frozen (apply_overrides, at the bottom).
--
-- What that gives up: wezterm ignores a misspelled key in a plain table without
-- a word. So the builder is still here, to check the config with, and
-- `make test` runs it:
--
--   WEZTERM_CONFIG_CHECK=1 wezterm ls-fonts >/dev/null
local config = os.getenv("WEZTERM_CONFIG_CHECK") and wezterm.config_builder() or {}

-- One file. shared.lua was split out for a Windows entry point, retired
-- 2026-11-21, and folded back in 2026-11-23.

-- ─── Palette ─────────────────────────────────────────────────────────────────
--
-- rose-pine MAIN's surface ladder. One table, because format-tab-title paints
-- its own cells and must match the tab_bar block below.
--
-- nvim's lanes are transparent by default (nvim/lua/external/theme.lua), so nvim
-- paints no background of its own and `base` below IS the editor's background,
-- under dracula and onedark alike.
--
-- Why main and not moon: moon's base is OKLab L 26.0%, and the ANSI blue this
-- config deliberately leaves at wezterm's default (#5555cc) scores 2.65:1
-- against it -- under the 3:1 floor. Main's base is L 21.3%, almost exactly
-- where that pair crosses 3.00:1, and carries 35% less chroma.
local palette = {
	base = "#191724", -- the terminal
	-- The active tab, one step BELOW base. It used to be base itself so the tab
	-- merged into the pane, but base against the bar's surface is a ~1.1:1 step
	-- and the selected tab barely read as selected. Darker than the pane costs a
	-- faint seam under the tab; the accent stripe below carries the rest.
	tab_active = "#0c0b13",
	accent = "#c4a7e7", -- rose-pine iris: the active tab's stripe
	surface = "#1f1d2e", -- the bar itself and idle tabs
	overlay = "#26233a", -- hover
	highlight_med = "#403d52", -- selection
	text = "#e0def4",
	muted = "#6e6a86", -- readable, but clearly not the focus
	subtle = "#908caa",
}

-- ─── What this machine picked ────────────────────────────────────────────────
--
-- ~/.config/dotfiles/theme.conf, written by `theme` and keyed by lane:
--
--   shell.font          = 0xProto Nerd Font
--   shell.colors        = dracula
--   shell.opacity       = 0.9
--   nvim.editor.font    = JetBrainsMono Nerd Font
--   nvim.editor.colors  = onedark
--
-- One file for every reader. nvim/lua/external/theme.lua takes the nvim color
-- keys from it and this file takes the rest. It is NOT linked and NOT in
-- deps.conf, the same footing as ~/.bash_local: it describes this machine's
-- taste, not what every machine gets. A missing file means the defaults in this
-- file, which are what the repo shipped before any of it existed.
--
-- A hand-rolled `key = value` reader and not json_parse: a half-written or
-- hand-mangled line is skipped instead of taking the whole config down with a
-- parse error, and a key nobody here knows is ignored, so the config keeps
-- working while the writer and the readers are out of step.
local CONFIG_HOME = os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "") .. "/.config")
local THEME_STATE = CONFIG_HOME .. "/dotfiles/theme.conf"

local function read_conf(path)
	local set = {}
	local fh = io.open(path, "r")
	if not fh then
		return set
	end
	for line in fh:lines() do
		-- A dot is part of a key, so the class has to admit it.
		local k, v = line:match("^%s*([%a_][%w_.]*)%s*=%s*(.-)%s*$")
		if k and v ~= "" then
			set[k] = v
		end
	end
	fh:close()
	return set
end

local THEME = read_conf(THEME_STATE)

-- Picking anything rewrites that file; this is what turns the rewrite into a
-- repaint of every open window with no keystroke and no `wezterm cli`. pcall
-- because the file legitimately does not exist until the first pick.
pcall(wezterm.add_to_config_reload_watch_list, THEME_STATE)

-- `shell.colors` names a file in wezterm/themes, which deps.conf links beside
-- this one. Each holds the nine colors above and nothing else, so a theme is
-- the terminal's background and the tab bar; the ANSI 16 stay where they are
-- for the reason given over config.colors below.
--
-- Whole or not at all. A file missing a color, or holding something that is not
-- one, leaves the palette above in place: half of one theme over half of
-- another is worse than the default. That is also what a machine gets between a
-- pull that adds a theme and the `make link` that links the directory.
--
-- The default is the table above and not themes/rose-pine.conf, so this file
-- still colors the terminal when the directory is not linked. CI holds the two
-- to each other.
local function themed(name)
	if not name or not name:match("^[%w_-]+$") then
		return nil
	end
	local got = read_conf(wezterm.config_dir .. "/themes/" .. name .. ".conf")
	local out = {}
	for key in pairs(palette) do
		local color = got[key]
		if not (color and color:match("^#%x%x%x%x%x%x$")) then
			return nil
		end
		out[key] = color
	end
	return out
end

palette = themed(THEME["shell.colors"]) or palette

-- ─── Which font, where ───────────────────────────────────────────────────────
--
-- Three fonts can be on screen at once, and they arrive by two different
-- mechanisms, because two is all wezterm has: a font is a property of the
-- WINDOW or a property of the CELL, with nothing in between. The Pane object
-- exposes get_foreground_process_name, get_user_vars and get_title, so wezterm
-- can always tell WHICH pane it is looking at -- it just has no
-- set_config_overrides of its own. Whatever the window decides, every pane in
-- it wears. That asymmetry is the whole shape of what follows.
--
--   BASE    config.font, swapped per window by the update-status handler at the
--           bottom of this file. It follows the active TAB: one with an agent
--           pane gets `claude`, else one with nvim gets `ui`, else `shell`.
--           This is the lane carrying the compromise -- see the note there.
--
--   SGR 5   "slow blink", pinned to rate 0 below so it never animates, which
--           frees the attribute to mean `editor`. nvim emits it on real file
--           buffers and nowhere else (nvim/lua/external/altfont.lua), so oil,
--           telescope, the statusline and the gutter keep the base font while
--           the file you are editing does not. Per CELL, so it holds in an
--           UNFOCUSED split too -- the half the base lane cannot do.
--
--   SGR 6   "rapid blink", already spoken for: Science Gothic Mono for `make`
--           output, written only by lib/sgr.sh. Untouched by any of this.
--
-- That is the entire attribute budget, and it is why there is no fourth lane.
-- Everything else wezterm can match a font_rule on -- intensity, italic,
-- underline, reverse, strikethrough -- MEANS something on screen, so none of it
-- can be borrowed as a carrier. Blink is available only because the rate can be
-- set to zero. nvim cannot reach SGR 6 from the other side either: its `blink`
-- highlight attribute emits terminfo's blink, which is SGR 5 and nothing else.
--
-- The four names are `<lane>.font` in theme.conf, read above. Until 2026-11 they
-- had a file of their own, ~/.config/wezterm/fonts.conf, keyed by the bare lane
-- name. It is still read, underneath theme.conf, so a machine keeps its fonts
-- between pulling this and rebuilding `theme`, which moves them on its next pick.
local FONT_STATE = CONFIG_HOME .. "/wezterm/fonts.conf"

-- Bracket syntax because the nvim lanes carry a dot. The prefix is doing real
-- work: it says the two of them are the same editor seen from two sides, and
-- that neither has anything to do with `shell` or `claude`.
--
-- `nvim.ui` is NOT "oil". Oil is the most visible thing it draws, but the lane
-- is the window's base font while the tab has nvim and no agent, so it is also
-- telescope, the statusline, the gutter and every float. Naming it after oil
-- would have read as a promise that changing it leaves the statusline alone.
local DEFAULT_FONTS = {
	shell = "0xProto Nerd Font",
	["nvim.ui"] = "0xProto Nerd Font",
	["nvim.editor"] = "JetBrainsMono Nerd Font",
	claude = "0xProto Nerd Font",
}

local function read_fontset()
	local old = read_conf(FONT_STATE)
	local set = {}
	for lane, default in pairs(DEFAULT_FONTS) do
		set[lane] = THEME[lane .. ".font"] or old[lane] or default
	end
	return set
end

local FONTS = read_fontset()

-- Watched as well, for the `theme` that still writes it.
pcall(wezterm.add_to_config_reload_watch_list, FONT_STATE)

-- Changes whenever any of the four picks change, which is how the override
-- cache at the bottom knows a reload actually meant something. See apply_font.
local FONTS_SIG = table.concat({ FONTS.shell, FONTS["nvim.ui"], FONTS["nvim.editor"], FONTS.claude }, "|")

-- Material Icon Theme (roest1/fonts, mkicons.py): file icons in color, at
-- U+100000 and up, where no other font has anything. Named in every chain
-- whenever its file is there, and NOT only when theme.conf's `icons` key leaves
-- Material in force (any value but `nerd`, or none). That key decides who
-- prints those characters; the picker has to be able to show the set before it
-- is picked, and a font that answers for nothing else costs a chain nothing.
--
-- assume_emoji_presentation = false is the whole trick. wezterm takes any font
-- with color tables for an emoji font, and draws from one only for a character
-- with emoji presentation, which a private-use code point never has. Without
-- it the font is found, loaded and never used: "No fonts contain glyphs", with
-- the font right there in the chain.
--
-- Only when the file exists, because a family wezterm cannot find is a warning
-- window on every reload.
--
-- ICON_SCALE is wezterm's own knob for a fallback font that reads small beside
-- the text, and an icon does: its square is one em, 16px beside a 25px line.
-- The icons already fill their square (the median one spans 89% of it), so
-- there is nothing to gain by redrawing the font; the square has to grow.
--
-- 1.2 is also where it stops. wezterm lets a square glyph run over the cell
-- beside it when that cell is a space, and no further: two cells. A monospace
-- face advances 0.6em (JetBrains Mono) to 0.62em (0xProto), so two cells are
-- 1.2em. Past that wezterm shrinks the glyph back to fit, and a bigger number
-- here draws a smaller icon.
--
-- Scaled, an icon covers the one space eza puts after it, so whoever prints
-- these characters puts TWO spaces before the name.
local ICON_SCALE = 1.2
local ICON_FONT_FILE = wezterm.config_dir .. "/fonts/MaterialIconTheme.ttf"
local ICON_FONT = (function()
	local f = io.open(ICON_FONT_FILE, "rb")
	if not f then
		return nil
	end
	f:close()
	return { family = "Material Icon Theme", scale = ICON_SCALE, assume_emoji_presentation = false }
end)()

-- The file arriving has to reach a window that is already open, and that takes
-- two things, both of which were missing the first time the font was tried.
--
-- A reload: the font comes with a pull of the fonts submodule, which touches
-- nothing wezterm was watching.
--
-- And the signature: every window holds its font as an OVERRIDE (apply_overrides,
-- at the bottom), built from with_fallback and cached against FONTS_SIG. With the
-- font not in the signature, a reload that added it matched the cache and left
-- the window on the chain it had: every icon an empty box, until focus happened
-- to cross into another lane and rebuild it. The scale is in it for the same
-- reason: it is part of the chain a window is holding.
pcall(wezterm.add_to_config_reload_watch_list, ICON_FONT_FILE)
FONTS_SIG = FONTS_SIG .. "|" .. (ICON_FONT and ("icons@" .. ICON_SCALE) or "")

-- The tail of every chain, and the reason "keeping nerd icons" survives a pick
-- of a font that has none: Symbols Nerd Font Mono is bundled with wezterm, so
-- the glyphs resolve even when the chosen family is a bare monospace face.
-- Noto Color Emoji is named explicitly rather than left to the implicit
-- fallback, for the reason spelled out over config.font below.
local function with_fallback(head)
	local chain = {}
	for _, entry in ipairs(head) do
		chain[#chain + 1] = entry
	end
	chain[#chain + 1] = "Noto Color Emoji"
	chain[#chain + 1] = "Symbols Nerd Font Mono"
	if ICON_FONT then
		chain[#chain + 1] = ICON_FONT
	end
	return wezterm.font_with_fallback(chain)
end

local function base_face(family)
	return with_fallback({ family, "JetBrains Mono" })
end

-- weight and style are spelled out rather than left to wezterm's own bold and
-- italic synthesis, because a font_rule REPLACES the face for a matching cell:
-- match a bold-italic cell with a Regular/Normal face and the bold-italic is
-- silently gone. That is not theoretical for the editor lane -- rose-pine
-- italicises comments, so a missing italic rule would flatten every comment in
-- every file. `wezterm ls-fonts` shows the same expansion in wezterm's own
-- built-in rules (When Intensity=Bold Italic=true, ...).
local function styled_face(family, weight, style)
	return with_fallback({ { family = family, weight = weight, style = style }, "JetBrains Mono" })
end


-- ─── apply ───────────────────────────────────────────────────────────────────
--
-- Mutates the caller's config table rather than returning one to merge: a merge
-- helper would have to know which keys are tables to descend into, and getting
-- that wrong silently drops half a block.
local function apply(config)
	local p = palette

	-- The BASE lane's starting value. `shell` is what a pane that is neither Claude
	-- nor nvim gets, and it is also what every window opens with before the first
	-- update-status tick resolves the active tab. Defaults to 0xProto Nerd Font,
	-- installed by wezterm/deps.sh. On a machine without it, the fallback chain
	-- (plus wezterm's always-appended bundled fonts, including Symbols Nerd Font
	-- for glyphs) keeps the terminal working — just in JetBrains Mono instead.
	--
	-- Noto Color Emoji is listed explicitly, not relied on as an implicit
	-- fallback, because 0xProto Nerd Font also has a glyph for codepoints like
	-- U+26A1 (⚡) — checked its cmap directly, it's named `oct-zap`, an Octicons
	-- icon patched in like the rest of a Nerd Font's set: flat and single-color,
	-- meant to be tinted like any other icon rather than rendered as emoji
	-- artwork. Order among the three doesn't matter here, though: `wezterm
	-- ls-fonts --text "⚡️"` shows the main terminal's shaping is
	-- presentation-aware — it skips a font whose only match is that flat glyph
	-- when the text carries the VS16 (\u{FE0F}) presentation selector, and
	-- keeps looking until it finds one with real color tables, regardless of
	-- where in the list that font sits. Noto Color Emoji is still named
	-- explicitly so that doesn't depend on wezterm's bundled fallback shipping
	-- a copy. window_frame.font below draws from the SAME two fonts for the
	-- SAME glyph and needs the opposite treatment — its shaping isn't
	-- presentation-aware, so order there is load-bearing. See the note there.
	config.font = base_face(FONTS.shell)

	-- 🛡️, ⚠️ and 🏖️ are a one-cell symbol plus U+FE0F, which asks for the color
	-- emoji. Unicode 14 makes the pair two cells, as nvim and Claude Code count it.
	-- wezterm's default is version 9, where it stays one: the emoji shrinks to
	-- fit, and a program that counts two leaves a gap after it.
	config.unicode_version = 14

	-- ─── Science Gothic Mono, for `make` output ──────────────────────────────────
	--
	-- Read straight out of the linked config directory rather than installed into
	-- the system font path. deps.conf links wezterm/fonts → ~/.config/wezterm/fonts
	-- and config_dir follows the config file's own path -- so there is no
	-- fc-cache, no system font directory, and no chance of a stale copy elsewhere on the system shadowing these. That last one is not
	-- hypothetical: two files claiming family "Science Gothic Mono" style
	-- "Regular" resolve by first match, and the loser is silently the wrong glyphs.
	config.font_dirs = { wezterm.config_dir .. "/fonts" }

	-- SGR 6 is "rapid blink". Setting the rate to 0 stops it animating, which
	-- frees the attribute to mean "draw this in the other font" -- see lib/sgr.sh,
	-- which is the only thing that emits it. Italic would have been the obvious
	-- carrier and is wrong: rose-pine italicises nvim's comments.
	--
	-- Science Gothic Mono (roest1/fonts) is generated to 0xProto's exact
	-- 0.62em advance, so the two interleave on one grid with no drift; that is the
	-- entire reason a proportional display face can appear in a cell grid at all.
	-- 0xProto stays in the fallback for ✓/✗/box-drawing, which Science Gothic
	-- does not cover.
	--
	-- SGR 5 is "slow blink", the same trick one attribute over, and it means
	-- `editor`: the file you are editing in nvim, and nothing else on the screen.
	-- Its rate is pinned to 0 for exactly the same reason -- an attribute that
	-- animates cannot be borrowed.
	--
	-- Both halves of the guard from lib/sgr.sh apply on the nvim side too, and
	-- nvim/lua/external/altfont.lua enforces them: over ssh, in GNOME Terminal, on
	-- a machine that has not run `make link`, SGR 5 is a real blink attribute and
	-- would set an entire source file flashing. nvim checks before it emits.
	config.text_blink_rate = 0
	config.text_blink_rate_rapid = 0

	-- Underlines sit lower than the font asks, near the bottom of the cell.
	-- The font's own position (about 2px under the baseline at 25px cells)
	-- left the row lines in nvim's :Render tables touching the text, with
	-- 10px of air above the next row and none below this one. A quarter cell
	-- down splits that gap about evenly. It moves every underline in wezterm,
	-- links, spelling and diagnostics included; more negative is lower.
	config.underline_position = "-0.24cell"

	config.font_rules = {
		{
			blink = "Rapid",
			intensity = "Bold",
			font = wezterm.font_with_fallback({
				{ family = "Science Gothic Mono", weight = "Bold" },
				"0xProto Nerd Font",
			}),
		},
		{
			blink = "Rapid",
			font = wezterm.font_with_fallback({
				{ family = "Science Gothic Mono", weight = "Regular" },
				"0xProto Nerd Font",
			}),
		},

		-- Four rules for one lane, and all four are load-bearing: a font_rule
		-- replaces the face outright, so the weight/style the cell asked for has to
		-- be reconstructed here or it is lost. Bold before regular and italic
		-- before upright, because wezterm takes the FIRST match and an omitted
		-- field is a wildcard -- `{ blink = "Slow" }` alone would swallow every
		-- bold and italic cell in the buffer on its way past.
		{
			blink = "Slow",
			intensity = "Bold",
			italic = true,
			font = styled_face(FONTS["nvim.editor"], "Bold", "Italic"),
		},
		{
			blink = "Slow",
			intensity = "Bold",
			font = styled_face(FONTS["nvim.editor"], "Bold", "Normal"),
		},
		{
			blink = "Slow",
			italic = true,
			font = styled_face(FONTS["nvim.editor"], "Regular", "Italic"),
		},
		{
			blink = "Slow",
			font = styled_face(FONTS["nvim.editor"], "Regular", "Normal"),
		},
	}

	-- ─── Colors ────────────────────────────────────────────────────────────────
	--
	-- Literal hex, NOT wezterm.color.get_builtin_schemes()['rose-pine'], which is
	-- where this started. That call builds the whole 1113-entry scheme table to
	-- read one row: ~24ms per config evaluation, and this file is evaluated
	-- several times per process.
	--
	-- The ANSI 16 are DELIBERATELY not set, and that is the whole point of writing
	-- it this way instead of `config.color_scheme = 'rose-pine'`. Everything that
	-- colors its own output -- gh, git, grep, and so the whole github TUI --
	-- speaks in those 16 slots, and bash_theme/EZA_COLORS speak in 256-colour
	-- codes layered on the same palette. Remapping them would re-tint all of it:
	-- semantics would survive (green is still "added") but the hues you already
	-- read fluently would not.
	config.colors = {
		foreground = p.text,
		background = p.base,
		cursor_bg = p.text,
		cursor_fg = p.base,
		cursor_border = p.text,

		-- NOT the builtin's value. The rose-pine schemes ship selection_bg
		-- identical to their own background, which renders a selection invisible.
		-- highlight_med is what the scheme means by a selection.
		selection_fg = p.text,
		selection_bg = p.highlight_med,

		-- With a custom theme, agy draws some of a reply in fixed colors of the 256
		-- that none of its theme keys changes (agy 1.6.3, seen 2026-12-23): headings
		-- 39, body text 252, a web link's title 35 and its address 30. These make them
		-- what Claude Code draws: plain text, and links in wezterm's own bright blue.
		-- Any other program that uses one of the four changes with it; nothing in this
		-- repo does. The ANSI 16 are untouched. Remove each once agy has a key for it.
		indexed = {
			[39] = p.text,
			[252] = p.text,
			[30] = "#5555ff",
			[35] = "#5555ff",
		},

		-- ─── Tab bar ─────────────────────────────────────────────────────────
		--
		-- A SEPARATE setting from `background` above, which is the trap: theming
		-- the terminal area alone leaves the tab bar at wezterm's default grey
		-- sitting directly above the window. Both have to be stated.
		tab_bar = {
			background = p.surface,

			active_tab = { bg_color = p.tab_active, fg_color = p.text },
			inactive_tab = { bg_color = p.surface, fg_color = p.muted },
			inactive_tab_hover = { bg_color = p.overlay, fg_color = p.text },
			new_tab = { bg_color = p.surface, fg_color = p.subtle },
			new_tab_hover = { bg_color = p.overlay, fg_color = p.text },
		},
	}

	-- The fancy tab bar draws its own frame, which colors.tab_bar.background does
	-- NOT reach -- that is why the bar can stay grey even after the block above.
	-- active/inactive here is the WINDOW's focus, not the tab's.
	config.window_frame = {
		active_titlebar_bg = p.surface,
		inactive_titlebar_bg = p.base,

		-- Science Gothic -- a Google Fonts variable family (OFL), installed by
		-- wezterm/deps.sh. Where it is missing the fallback chain carries the
		-- bar; that degrades the tab bar's face, nothing else.
		--
		-- Noto Color Emoji has to be listed, and BEFORE 0xProto -- the opposite of
		-- config.font's order above. This is the font that actually draws the tab
		-- bar (format-tab-title runs against window_frame.font, not config.font),
		-- and this shaping path is not presentation-aware the way the terminal's
		-- is. `wezterm ls-fonts` has no probe for window_frame.font, so this was
		-- checked by sampling the rendered bar's pixels with 0xProto first: no
		-- orange/gold anywhere, meaning the zap had resolved to 0xProto's flat
		-- glyph regardless of the trailing \u{FE0F}. Listing the color font first
		-- sidesteps the missing presentation logic entirely.
		font = wezterm.font_with_fallback({
			{ family = "Science Gothic", weight = "Bold" },
			"Noto Color Emoji",
			"0xProto Nerd Font",
		}),
		font_size = 11.0,
	}

	-- `shell.opacity` lets the desktop show through the terminal's background;
	-- text stays opaque. Only a number from 0.3 up to 1 is taken: below that the
	-- text is unreadable over most wallpapers, and anything else is a typo. The
	-- key is left unset at 1 so "off" is wezterm's default, whatever that becomes.
	local opacity = tonumber(THEME["shell.opacity"])
	if opacity and opacity >= 0.3 and opacity < 1 then
		config.window_background_opacity = opacity
	end

	config.tab_max_width = 32
	config.use_fancy_tab_bar = true
	config.hide_tab_bar_if_only_one_tab = false
end

-- ─── Agent session state in the tab bar ──────────────────────────────────────
--
-- Claude Code's hooks (wezterm/claude-tab-state.sh) and Antigravity CLI's title command
-- (wezterm/agy-tab-state.sh) both publish the session's state as the
-- `agent_state` OSC 1337 user var, and this reads it.
--
-- Nothing here polls or shells out. Tab state comes from two independent
-- signals, both read live on every repaint:
--
--   WORKING  Claude Code animates a spinner in the pane title, so that clears
--            the moment Claude stops. Antigravity has no title spinner and
--            publishes "working" through `agent_state` instead.
--   CLAIMED  the pane's `agent_state` user var — "working", "asking",
--            "waiting", "background", or "complete". See the note at the
--            user_vars read below for why this and not has_unseen_output.
--
-- A live title spinner outranks any hook claim, because a spinner on screen is
-- the more recent evidence by definition.
--
-- The icon is recomputed from live pane state every repaint and never stored.
-- That is precisely what lets a hand-renamed tab keep its status glyph: the
-- rename binding below sets the tab's TEXT, and the glyph is re-derived
-- around it. Rename and status are orthogonal, which is what you want.
--
-- ✳ is Claude Code's SESSION marker, not a busy marker. This was originally
-- read as "Claude is working", which was wrong and showed up immediately:
-- every Claude tab wore the working glyph forever, including two that had
-- long since stopped. Claude stamps ✳ into the title for the life of the
-- session and leaves it there, so it answers "is this a Claude pane" and
-- says nothing at all about what that pane is doing.
--
-- Kept as a SECOND way to recognise a Claude pane, because it survives cases
-- the process name misses — Claude shelling out to a subprocess makes the
-- foreground process something else entirely for the duration.
--
-- CTRL+SHIFT+I toasts the raw title and process name, which is how the above
-- was diagnosed and how to check it again if the glyphs look wrong.
local CLAUDE_IDLE = "✳"

-- ...and this is the one that actually answers "is it working". Claude Code
-- animates a half-shaded circle in the title while it runs, cycling through
-- these four, and settles back on ✳ the moment it stops. So the ANIMATION is
-- the busy signal and ✳ is its absence — which is the exact inverse of how
-- this was first written, and why two long-finished sessions sat there wearing
-- a hammer.
--
-- Matched as a set rather than a single character because any one of them is
-- only on screen for a frame or two; whichever is showing at repaint time is
-- the one that has to hit.
local CLAUDE_WORKING = { "◐", "◑", "◒", "◓" }

-- Third way to recognise a Claude pane, independent of the title. Matched
-- against the foreground process name; widen it here if CTRL+SHIFT+I shows
-- something else.
local CLAUDE_PROC = "claude"

local function title_has_any(title, set)
	for _, ch in ipairs(set) do
		if title:find(ch, 1, true) then
			return true
		end
	end
	return false
end

-- One row per state: the glyph, its display WIDTH IN COLUMNS, and its colour.
-- cols is stated rather than measured because `#glyph` is bytes and every
-- emoji here is 4 bytes wide but occupies 2 columns — using the byte count to
-- budget space would truncate titles by two characters too many.
--
-- Swap any glyph freely; nothing below depends on which character it is.
-- All three Claude signals in one place, because two callers now need the same
-- answer: format-tab-title, for the status glyph, and apply_font at the bottom,
-- for the base-font pin. They must agree — a pane that reads as Claude in the
-- tab bar and not in the font resolver would wear the glyph in the wrong font.
--
-- Takes strings rather than a pane, because the two callers hold different
-- things: format-tab-title gets a PaneInformation (plain `.title` and
-- `.foreground_process_name` fields) while update-status gets a real Pane
-- object (`:get_title()`, `:get_foreground_process_name()` methods).
local function is_claude_pane(title, proc)
	return title_has_any(title, CLAUDE_WORKING)
		or title:find(CLAUDE_IDLE, 1, true) ~= nil
		or proc:find(CLAUDE_PROC, 1, true) ~= nil
end

-- Antigravity CLI (`agy`). Matched by executable basename — including
-- `agy.<timestamp>.old` while an in-place auto-update is running — so paths
-- merely containing "agy" (like `strategy`) never false-match. Because this
-- keys strictly on the foreground process, exiting `agy` back to a shell
-- immediately returns the tab to `plain` even if `agent_state` is still set.
local function is_agy_pane(proc)
	local base = proc:match("([^/]+)$") or proc
	return base == "agy" or base:match("^agy%.") ~= nil
end

local function is_agent_pane(title, proc)
	return is_claude_pane(title, proc) or is_agy_pane(proc)
end

-- Tabs are found by where they sit, not by reading them, and a full title only
-- ever showed as a cut-off prefix. So a title the pane reports is cut to its
-- first two words, skipping filler ("PDF to markdown" -> "PDF markdown"), and a
-- shell's own user@host:path title to the directory's name. A title set by hand
-- is left whole: someone chose those words.
--
-- A hook can put "<host>: " before a Claude session's title, since claude.ai lists
-- every machine's sessions together. It would be one of the two words. This machine's own name is dropped; another's
-- stays, because it says the pane is on that machine over ssh.
local HOST_PREFIX = wezterm.hostname():match("^[^.]*") .. ": "
local FILLER = {
	a = true,
	an = true,
	["and"] = true,
	["for"] = true,
	["in"] = true,
	of = true,
	on = true,
	the = true,
	to = true,
	with = true,
}
local function short_title(text)
	if text:sub(1, #HOST_PREFIX) == HOST_PREFIX then
		text = text:sub(#HOST_PREFIX + 1)
	end
	local path = text:match("^[%w._-]+@[%w._-]+:%s*(.-)%s*$")
	if path then
		path = path:gsub("/+$", "")
		return path:match("([^/]+)$") or "/"
	end
	local words = {}
	for w in text:gmatch("%S+") do
		if not FILLER[w:lower()] then
			words[#words + 1] = w
			if #words == 2 then
				break
			end
		end
	end
	if #words == 0 then
		return text
	end
	return table.concat(words, " ")
end

local STATES = {
	-- Claude is actively running — its spinner is on screen right now.
	working = { glyph = "🔨", cols = 2, color = "#f6c177" },

	-- Claude's Notification hook fired: it is waiting on you — a permission
	-- prompt, an MCP elicitation, or a subagent that needs input. NOT
	-- idle_prompt: that one fires ~60s after any finished turn, and with no
	-- matcher it repainted every finished tab from ⚡ to 💬 a minute later.
	waiting = { glyph = "💬", cols = 2, color = "#eb6f92" },

	-- Claude called AskUserQuestion (the PreToolUse hook matched on it): an
	-- interview, multiple choice, waiting on your pick. Its own state because
	-- that tool fires NO Notification and NO Stop -- the turn is still open,
	-- the spinner has stopped, and so before this row the tab fell through to
	-- whatever the LAST turn's Stop had claimed: a green bolt on a question.
	-- U+2754 has emoji presentation by default, so no VS16 is needed. The
	-- lavender is borrowed from the same place the green below was.
	asking = { glyph = "\u{2754}", cols = 2, color = "#b4befe" },

	-- Claude's Stop hook fired with work still in flight: the turn ended, but a
	-- background subagent, shell, monitor or workflow will wake it again. The
	-- hook reads Stop's own `background_tasks` array rather than counting
	-- SubagentStart/SubagentStop, so nothing here can drift out of step: an
	-- interrupted subagent that never reports back cannot leave a count stuck.
	-- Crons (`session_crons`) deliberately do NOT count -- a /loop would wear
	-- this glyph for its whole life, and that is a schedule, not work.
	-- U+23F3 has emoji presentation by default, so no VS16. Foam, rose-pine's
	-- own blue, so it reads as a calmer cousin of `working`'s gold.
	background = { glyph = "\u{23F3}", cols = 2, color = "#9ccfd8" },

	-- Claude's Stop hook fired: it finished responding. Distinct from `waiting`
	-- in both glyph and hue so the two halves of "stopped" stay tellable apart
	-- at a glance. Also the fallback for a Claude pane that has not reported
	-- anything yet, which is why it is the else branch below rather than an
	-- explicit `claimed == "complete"` test.
	-- The trailing \u{FE0F} (VS16) forces EMOJI presentation. Without it, ⚡
	-- (U+26A1) defaults to TEXT presentation — a plain glyph tinted by
	-- `color` below — unlike 🔨/💬, which have no text-presentation fallback
	-- and so always render full-color regardless of this attribute.
	-- complete = { glyph = "⚡\u{FE0F}", cols = 2, color = "#a6e3a1" },
	complete = { glyph = "⚡️", cols = 2, color = "#a6e3a1" }, -- typed with VS16 attached directly

	-- A `github` session, which announces itself over the same user-var channel
	-- (`TabMark` in roest1/github-tui's src/lib.rs, previously bash_github_tui's
	-- `_gh_tab_var` -- the writer moved from bash to Rust and the wire format
	-- did not). The var is still named `gh_tui` after the command's old name;
	-- renaming it means changing writer and reader together, which is not worth
	-- it for a name nobody types.
	--
	-- U+F408 is `oct-mark_github` — GitHub's own Octicons mark, patched into
	-- 0xProto Nerd Font. NOT an emoji: Unicode has no GitHub logo at any
	-- codepoint, so the logo is only ever available as a font-specific glyph.
	--
	-- Written as the ESCAPE and not as the literal character, which is the one
	-- place this row differs from every other in the table. U+F408 is in the
	-- Private Use Area, and PUA characters do not survive being passed through
	-- tools that sanitise text — pasting the literal glyph here produced an
	-- EMPTY string, which is a silent failure: the config still loads, the tab
	-- still draws, there is simply no icon and nothing says why. `\u{f408}`
	-- cannot be lost that way, and it also states which codepoint this is
	-- without needing a font to read the file.
	--
	-- Verified with `wezterm ls-fonts --text "$(printf '\uf408')"` — escaped
	-- there too, so the check is one you can paste out of this file without a
	-- Nerd Font installed to read it. It resolves to 0xProtoNerdFont-Regular
	-- and reports `cells=1`, which is where cols comes from rather than it
	-- being guessed.
	--
	-- Falls back to a blank box on a machine without the patched font, the same
	-- bargain the rest of the config makes for Nerd Font glyphs.
	--
	-- glyph_color exists for this row alone: a Nerd Font icon is flat and
	-- monochrome, so unlike 🔨/💬/⚡ it does NOT paint itself — left alone it
	-- would take the title's iris and the octocat's cut-outs
	-- would close up into a smudge. White is what GitHub's own mark uses on a
	-- dark ground.
	--
	-- pad likewise. Every other glyph here is an emoji occupying two columns,
	-- and the drawn artwork sits inside them with its own margin; a Nerd Font
	-- icon is drawn to fill its single cell edge to edge, so the shared
	-- one-column gap leaves the mark touching the title. Two columns puts it
	-- back to looking like the same amount of air as the emoji rows.
	github = { glyph = "\u{f408}", cols = 1, pad = 2, color = "#c4a7e7", glyph_color = "#ffffff" },

	-- A terminal with no Claude session in it.
	--
	-- White, the highest contrast available against both the active (#191724,
	-- 17.7:1) and inactive (#1f1d2e, 16.5:1) tab backgrounds — plain shells
	-- are meant to stand out, not recede.
	--
	-- bold stays set: even at full contrast, weight is what makes the shape
	-- read as a distinct tab rather than just more text in the bar.
	plain = { glyph = "●", cols = 1, color = "#ffffff", bold = true },
}

-- rose-pine ships no green — its palette runs base/surface/overlay through
-- love/gold/rose/pine/foam/iris. #a6e3a1 is an addition, picked to sit at a
-- similar lightness to the rose-pine accents so it reads as part of the set
-- rather than pasted in from another theme.

-- Registers both title handlers (event handlers, where apply() sets config keys).
local function claude_tab_titles()
	wezterm.on("format-tab-title", function(tab, _, _, _, hover, max_width)
		local pane = tab.active_pane
		local pane_title = (pane and pane.title) or ""

		-- A tab renamed by hand (or by the Jarvis sidecar's set-tab-title) wins
		-- over the pane's own title; otherwise fall back to what the pane reports.
		local text = tab.tab_title
		local by_hand = text and #text > 0
		if not by_hand then
			text = pane_title
		end
		if #text == 0 then
			text = "shell"
		end

		-- Strip Claude's own status glyph out of the TEXT so it is not rendered
		-- twice — this block re-adds one as a status column of its own. Both the
		-- idle marker and whichever spinner frame is currently showing have to go.
		-- Plain find/sub rather than a gsub pattern: these are multi-byte and Lua
		-- patterns are byte-oriented.
		for _, ch in ipairs({ CLAUDE_IDLE, "◐", "◑", "◒", "◓" }) do
			local s, e = text:find(ch, 1, true)
			if s then
				text = text:sub(1, s - 1) .. text:sub(e + 1)
			end
		end
		text = text:gsub("^%s+", "")
		if #text == 0 then
			text = "claude"
		elseif not by_hand then
			text = short_title(text)
		end

		-- Cheap reads, no I/O, evaluated fresh on every repaint.
		local proc = (pane and pane.foreground_process_name) or ""
		local busy = title_has_any(pane_title, CLAUDE_WORKING)
		local is_agent = is_agent_pane(pane_title, proc)

		-- has_unseen_output is GONE from this decision, deliberately.
		--
		-- It answers "have I looked at this tab", not "does this tab need me",
		-- and those come apart the moment you click. A tab showing 💬 would drop
		-- to ⚡ on activation even though the agent's state had not changed at all —
		-- the glyph was reporting the viewer, not the session. A status icon that
		-- changes because you looked at it is worse than no status icon.
		--
		-- What replaces it is the pane's `agent_state` user var, which only the
		-- agent's state script can set, so it moves when and only when the
		-- session's state actually moves.
		--
		-- The writers are wezterm/claude-tab-state.sh (called by hooks in Claude
		-- Code's settings) and wezterm/agy-tab-state.sh (called by agy's `title`
		-- command), both linked by [wezterm] and both emitting OSC 1337
		-- SetUserVar to the pane's own pty. That is the whole channel: no polling
		-- here, no file I/O per repaint, and nothing goes through `wezterm cli`.
		-- With neither writer wired up this is simply nil and every stopped agent
		-- session reads ⚡: degraded, but stable and honest rather than flickering
		-- and wrong.
		local uvars = (pane and pane.user_vars) or {}
		local claimed = uvars.agent_state

		local st
		if busy then
			-- Claude's spinner is on screen: outranks any stale hook claim, because
			-- the spinner is the more recent evidence by definition.
			st = STATES.working
		elseif uvars.gh_tui == "1" then
			-- Ranked under `busy` for the same reason: live evidence beats a claim.
			-- Above the agent branches because github is a foreground program you
			-- are sitting in — while it holds the pane, that is what the pane is,
			-- and its own var is cleared on the way out.
			st = STATES.github
		elseif not is_agent then
			st = STATES.plain
		elseif claimed == "working" then
			st = STATES.working
		elseif claimed == "asking" then
			st = STATES.asking
		elseif claimed == "background" then
			st = STATES.background
		elseif claimed == "waiting" then
			st = STATES.waiting
		else
			st = STATES.complete
		end

		-- Budget the lead column and status column out of max_width BEFORE truncating,
		-- so the glyph can never be the thing that gets cut off. st.cols, not
		-- #st.glyph — see the note on the STATES table.
		--
		-- pad is the gap between glyph and title, one column unless a state asks
		-- for more, and it is budgeted here rather than just appended: a space
		-- added at the print site alone would be taken back out of the title by
		-- the truncation below, which is the same trap st.cols exists to avoid.
		local pad = st.pad or 1
		-- No "N: " index: tabs are known by position, and the number cost three
		-- columns of every tab. SUPER+1..9 still switch by position.
		local room = max_width - 1 - (st.cols + pad) - 1
		if room < 4 then
			room = 4
		end

		-- Intensity is reset to Normal on the lead run and set from the state on
		-- the title run, rather than left to inherit: format-tab-title output is
		-- a stream of attribute changes, so an unset Intensity carries over from
		-- whatever the previous tab ended on.
		local out = {
			{
				Background = {
					Color = hover and palette.overlay or (tab.is_active and palette.tab_active or palette.surface),
				},
			},
			{ Attribute = { Intensity = "Normal" } },
		}

		-- The active tab trades its leading space for an accent stripe (U+258E,
		-- one column, so the width budget above is unchanged); idle tabs keep
		-- the space.
		if tab.is_active then
			out[#out + 1] = { Foreground = { Color = palette.accent } }
			out[#out + 1] = { Text = "\u{258E}" }
		else
			out[#out + 1] = { Text = " " }
		end

		-- The glyph gets a Foreground of its own so it never shares a run with the
		-- stripe. The tab bar shapes cells with equal attributes as one run, and
		-- no font in window_frame.font has both U+258E and ⚡+VS16: Science Gothic
		-- has neither, so "▎⚡️" fell back as one piece and the zap was drawn twice,
		-- once from Noto Color Emoji and once from 0xProto. That is why a STATES
		-- color must never equal palette.accent. A color emoji ignores the color;
		-- a flat glyph (●, the octocat) takes glyph_color, or its title's color.
		out[#out + 1] = { Foreground = { Color = st.glyph_color or st.color } }
		out[#out + 1] = { Text = st.glyph .. string.rep(" ", pad) }

		-- Apply text color and bolding ONLY to the title text
		out[#out + 1] = { Attribute = { Intensity = st.bold and "Bold" or "Normal" } }
		out[#out + 1] = { Foreground = { Color = st.color } }
		out[#out + 1] = { Text = wezterm.truncate_right(text, room) .. " " }

		return out
	end)

	wezterm.on("format-window-title", function(tab)
		local name = tab.tab_title
		local status = tab.active_pane and tab.active_pane.title or ""
		if name and #name > 0 then
			return status ~= "" and (name .. "  —  " .. status) or name
		end
		return status ~= "" and status or "wezterm"
	end)
end

apply(config)

-- Attach a GUI window to the Jarvis sidecar's mux server so you can watch the
-- worker + brain Claude Code panes live:  wezterm connect mux
-- socket_path points at the SAME default socket the sidecar's `wezterm cli`
-- and `wezterm-mux-server` use, so the GUI shares their panes.
local runtime = os.getenv("XDG_RUNTIME_DIR") or "/run/user/1000"
config.unix_domains = {
	{ name = "mux", socket_path = runtime .. "/wezterm/sock" },
}

-- Drops the OS title bar — the row carrying the app icon, the window title
-- and the minimise/maximise/close buttons — leaving the tab bar as the top
-- row. That row was pure duplication here: format-window-title below mirrors
-- the active tab's name into it, so it was spending a full row of screen to
-- restate what the tab bar already says.
--
-- 'RESIZE' keeps the invisible drag borders, so the window is still resizable
-- by edge. Closing/minimising becomes GNOME's job — Super+H to minimise, and
-- SUPER+w still closes a tab.
--
-- The other option is live again now that use_fancy_tab_bar is back on:
--
--   config.window_decorations = "INTEGRATED_BUTTONS|RESIZE"
--
-- which still drops the separate title row but redraws the minimise/maximise/
-- close buttons INSIDE the tab bar, so nothing is lost. It requires the fancy
-- tab bar and is ignored by the retro one — which is why it was ruled out
-- while that was false. Pick this one if losing the buttons is the part that
-- bothers you. 'TITLE|RESIZE' restores the original two-row layout.
--
-- NOTE: this setting is the one thing here a config reload cannot apply. A
-- window's decoration mode is fixed when the window is created, so changing
-- it needs every wezterm window closed and relaunched, not SUPER+r.
config.window_decorations = "RESIZE"

-- The grid runs to the window's edges, except where text would be cut or crowded. The
-- cell on the left keeps the last row's first letter (nvim's `:`) out from under the
-- window's rounded corner. The half cell on top keeps the first row off the tab bar.
-- The reader gutters at the bottom of this file replace the sides and take top and
-- bottom from here, so switching to a padded tab never moves the last row.
local PADDING = { left = "1cell", right = 0, top = "0.5cell", bottom = 0 }
config.window_padding = PADDING

-- wezterm draws whole cells only, and what is left over shows as a gap under the
-- last row and beside the last column. This snaps a window to whole cells, so a
-- floating one has no gap. A maximized window takes the size the desktop gives it
-- and keeps the remainder.
config.use_resize_increments = true

-- Registered separately from apply(): it installs event handlers rather than setting config keys.
claude_tab_titles()

-- Pane leader: Ctrl+p ("p" for pane). Double-tap Ctrl+p sends a literal
-- Ctrl+p through to the terminal (bash history, nvim completion, telescope).
config.leader = { key = "p", mods = "CTRL", timeout_milliseconds = 1000 }

local NVIM_PROC = "nvim"
local SHELL_PROCS = { bash = true, zsh = true, fish = true, sh = true }

local function is_nvim_pane(pane)
	if pane == nil then
		return false
	end
	local proc = pane:get_foreground_process_name() or ""
	local base = proc:match("([^/]+)$") or proc
	if base == NVIM_PROC then
		return true
	end
	-- Never trust a stale IS_NVIM user var (e.g. after a killed nvim) once
	-- focus is back at a local shell.
	if SHELL_PROCS[base] then
		return false
	end
	local uvars = pane.get_user_vars and pane:get_user_vars() or {}
	return uvars.IS_NVIM == "true"
end

local function is_tab_zoomed(tab)
	if tab == nil or not tab.panes_with_info then
		return false
	end
	for _, info in ipairs(tab:panes_with_info()) do
		if info.is_zoomed then
			return true
		end
	end
	return false
end

-- Focus the neighbor in `dir`. If the tab is zoomed and there is one, unzoom
-- first, so leaving a zoomed pane never feels stuck.
local function move_focus(window, pane, dir)
	local tab = window:active_tab()
	if is_tab_zoomed(tab) and (not tab.get_pane_direction or tab:get_pane_direction(dir) ~= nil) then
		tab:set_zoomed(false)
	end
	window:perform_action(act.ActivatePaneDirection(dir), pane)
end

-- Seamless Ctrl+h/j/k/l across WezTerm panes and Neovim splits:
--   - Single-pane tab: pass the key through (keeps bash Ctrl+l clear, etc.)
--   - Neovim focused:  pass the key to Neovim; at the edge of its own splits
--                      nvim/lua/external/wezterm.lua asks for the move back,
--                      through NVIM_NAV below.
--   - Any other pane:  move.
local function split_nav(key, dir)
	return {
		key = key,
		mods = "CTRL",
		action = wezterm.action_callback(function(window, pane)
			local tab = window:active_tab()
			local single = tab ~= nil and #tab:panes() <= 1
			if single or is_nvim_pane(pane) then
				window:perform_action(act.SendKey({ key = key, mods = "CTRL" }), pane)
			else
				move_focus(window, pane, dir)
			end
		end),
	}
end

-- Neovim at the edge of its splits, asking for the pane next to it. It arrives as
-- a user var because that is part of nvim's output and so crosses ssh, where
-- `wezterm cli` has no terminal to talk to. WezTerm raises this for every set,
-- the same direction twice included.
--
-- Anything a pane prints can set one, so it counts only from the pane that has
-- focus, and only for a direction.
local NAV_DIRS = { Left = true, Down = true, Up = true, Right = true }
wezterm.on("user-var-changed", function(window, pane, name, value)
	if name ~= "NVIM_NAV" or not NAV_DIRS[value] then
		return
	end
	local focused = window:active_pane()
	if focused ~= nil and focused:pane_id() == pane:pane_id() then
		move_focus(window, pane, value)
	end
end)

-- ─── A new pane opens where you are: same machine, same folder ───────────────
--
-- WezTerm starts a new tab or pane in the folder the current one last reported
-- (OSC 7, sent by the shell at every prompt). The report names the machine too,
-- and WezTerm ignores that half: split an ssh pane and you got a LOCAL shell in
-- the folder of the same name, which on two machines with the same home looks
-- exactly like the remote one.
--
-- So where ssh holds the pane, the new one runs that ssh again and goes to the
-- folder the remote shell reported. WezTerm's own answer is an ssh domain, whose
-- panes do this already, but only if you connect through WezTerm; this follows an
-- `ssh` typed at a prompt.
--
-- Ssh inside ssh reaches the first machine only: the second hop is a process over
-- there. A host that asks for a password asks once: the ssh() function in
-- bash/bash_productivity shares the first pane's connection.

-- ssh's options that take a value, and the ones that mean the pane is no login: a
-- tunnel, a control command, `ssh -T git@github.com`.
local SSH_VALUE_OPTS = "[BbcDEeFIiJLlmOoPpQRSWw]"
local SSH_NO_LOGIN_OPTS = "[fGNnOQsTVW]"

-- The options and the destination of an ssh command line, without the command it
-- ran there. nil when it is not a login.
local function ssh_login(argv)
	local opts, dest = {}, nil
	local i = 2
	while i <= #argv do
		local arg = argv[i]
		if arg == "--" then
			dest = dest or argv[i + 1]
			break
		elseif arg:match("^%-.") then
			opts[#opts + 1] = arg
			-- Letters can be joined (-vA), and a value can be too (-p22).
			for j = 2, #arg do
				local letter = arg:sub(j, j)
				if letter:match(SSH_NO_LOGIN_OPTS) then
					return nil
				end
				if letter:match(SSH_VALUE_OPTS) then
					if j == #arg then
						i = i + 1
						opts[#opts + 1] = argv[i]
					end
					break
				end
			end
		elseif dest == nil then
			-- Options may still follow the destination: ssh host -p 22.
			dest = arg
		else
			break
		end
		i = i + 1
	end
	if dest == nil then
		return nil
	end
	return opts, dest
end

local function short_host(name)
	return ((name or ""):match("^[^.]*") or ""):lower()
end

-- The folder the remote shell reported. A report naming this machine is from the
-- prompt ssh was typed at: the remote shell sends none, or has not started yet.
local function remote_dir(pane)
	local url = pane:get_current_working_dir()
	local host = url and short_host(url.host) or ""
	if host == "" or host == "localhost" or host == short_host(wezterm.hostname()) then
		return nil
	end
	local dir = url.file_path
	return dir and dir:sub(1, 1) == "/" and dir or nil
end

-- An interactive bash, so this is the ssh() function and not the bare program.
-- Leaving the remote shell closes the pane. A dropped connection (255) leaves a
-- local shell with the command in its history, for the Up arrow ssh() suggests.
local SSH_PANE = [[ssh "$@"; rc=$?
if [ "$rc" -eq 255 ]; then history -s "ssh ${*@Q}"; history -a; exec bash; fi
exit "$rc"]]

-- The ssh command holding `pane`, if one is.
local function pane_ssh(pane)
	local proc = pane and pane:get_foreground_process_name() or ""
	if proc:match("([^/]+)$") ~= "ssh" then
		return nil
	end
	return pane:get_foreground_process_info()
end

-- What to spawn for a new pane beside `pane`: nothing but the domain for a local
-- one, which is WezTerm's default.
local function spawn_here(pane)
	local spawn = { domain = "CurrentPaneDomain" }
	local ssh = pane_ssh(pane)
	local opts, dest = ssh_login(ssh and ssh.argv or {})
	if opts == nil then
		return spawn
	end
	local args = { "bash", "-ic", SSH_PANE, "bash" }
	for _, opt in ipairs(opts) do
		args[#args + 1] = opt
	end
	-- The first pane holds its forwarded ports already.
	args[#args + 1] = "-oClearAllForwardings=yes"
	local dir = remote_dir(pane)
	if dir then
		-- The folder is whatever the pane printed, so it is quoted for the remote
		-- shell. One that is gone leaves you in the home folder.
		args[#args + 1] = "-oRemoteCommand=none"
		args[#args + 1] = "-t"
		args[#args + 1] = dest
		args[#args + 1] = "cd '" .. dir:gsub("'", "'\\''") .. "' 2>/dev/null; exec \"$SHELL\" -l"
	else
		args[#args + 1] = dest
	end
	spawn.args = args
	-- Or WezTerm looks for the remote folder on this machine.
	if ssh.cwd and ssh.cwd ~= "" then
		spawn.cwd = ssh.cwd
	end
	return spawn
end

-- A key that opens something with one of WezTerm's spawn actions, where you are.
local function open_here(action)
	return wezterm.action_callback(function(window, pane)
		window:perform_action(action(spawn_here(pane)), pane)
	end)
end

-- The + button. A right click keeps WezTerm's launcher menu.
wezterm.on("new-tab-button-click", function(window, pane, button)
	if button ~= "Left" then
		return
	end
	window:perform_action(act.SpawnCommandInNewTab(spawn_here(pane)), pane)
	return false
end)

-- First resize step from leader enters `resize_pane` mode so you can keep
-- tapping H/J/K/L (with or without Ctrl/Shift held) without re-pressing Ctrl+p.
-- Exits automatically on any other key (`until_unknown`), Esc/Enter, or 1.5s idle.
local function start_resize(dir)
	return act.Multiple({
		act.AdjustPaneSize({ dir, 5 }),
		act.ActivateKeyTable({
			name = "resize_pane",
			one_shot = false,
			until_unknown = true,
			timeout_milliseconds = 1500,
		}),
	})
end

-- Rename the active tab. WezTerm has NO way to bind a double-click on a tab:
-- mouse_bindings only cover the terminal area, and the tab bar exposes exactly
-- one mouse event (new-tab-button-click). A key is the whole available API.
--
-- Submitting an EMPTY line clears the override and hands the tab back to the
-- pane's own title, so this is reversible without restarting anything.
config.keys = {
	-- New tab on Ctrl+T, as in a browser. Ctrl+T no longer reaches the shell, which
	-- is why bash_productivity moves fzf's file picker to Ctrl+F.
	{ key = "t", mods = "CTRL", action = open_here(act.SpawnCommandInNewTab) },
	-- Ctrl+Shift+T is the way out of an ssh pane: always this machine, in the folder
	-- ssh was typed in. (A browser reopens the closed tab; wezterm has no such action.)
	{
		key = "t",
		mods = "CTRL|SHIFT",
		action = wezterm.action_callback(function(window, pane)
			local ssh = pane_ssh(pane)
			window:perform_action(
				act.SpawnCommandInNewTab({
					domain = "CurrentPaneDomain",
					cwd = ssh and ssh.cwd ~= "" and ssh.cwd or nil,
				}),
				pane
			)
		end),
	},
	{ key = "n", mods = "CTRL|SHIFT", action = open_here(act.SpawnCommandInNewWindow) },
	-- WezTerm's other default keys for the two.
	{ key = "t", mods = "SUPER", action = open_here(act.SpawnCommandInNewTab) },
	{ key = "n", mods = "SUPER", action = open_here(act.SpawnCommandInNewWindow) },

	-- Seamless split/pane navigation (matches nvim's Ctrl+h/j/k/l)
	split_nav("h", "Left"),
	split_nav("j", "Down"),
	split_nav("k", "Up"),
	split_nav("l", "Right"),

	-- Pane management behind Ctrl+p (v = vertical divider / side-by-side,
	-- h = horizontal divider / top-bottom, z = zoom toggle, q = close pane)
	{ key = "v", mods = "LEADER", action = open_here(act.SplitHorizontal) },
	{ key = "h", mods = "LEADER", action = open_here(act.SplitVertical) },
	{ key = "z", mods = "LEADER", action = act.TogglePaneZoomState },
	{ key = "q", mods = "LEADER", action = act.CloseCurrentPane({ confirm = true }) },
	{ key = "p", mods = "LEADER", action = act.PaneSelect },

	-- Resizing: Ctrl+p then H/J/K/L (keeping Ctrl held also works) nudges by 5
	-- and enters repeat-resize mode so you can keep adjusting without Ctrl+p.
	{ key = "H", mods = "LEADER|SHIFT", action = start_resize("Left") },
	{ key = "J", mods = "LEADER|SHIFT", action = start_resize("Down") },
	{ key = "K", mods = "LEADER|SHIFT", action = start_resize("Up") },
	{ key = "L", mods = "LEADER|SHIFT", action = start_resize("Right") },
	{ key = "H", mods = "LEADER|CTRL|SHIFT", action = start_resize("Left") },
	{ key = "J", mods = "LEADER|CTRL|SHIFT", action = start_resize("Down") },
	{ key = "K", mods = "LEADER|CTRL|SHIFT", action = start_resize("Up") },
	{ key = "L", mods = "LEADER|CTRL|SHIFT", action = start_resize("Right") },

	-- Workspaces (mux sessions) + literal pass-throughs for split tabs
	{ key = "w", mods = "LEADER", action = act.ShowLauncherArgs({ flags = "FUZZY|WORKSPACES" }) },
	{ key = "p", mods = "LEADER|CTRL", action = act.SendKey({ key = "p", mods = "CTRL" }) },
	{ key = "l", mods = "LEADER|CTRL", action = act.SendKey({ key = "l", mods = "CTRL" }) },

	{
		key = "E",
		mods = "CTRL|SHIFT",
		action = act.PromptInputLine({
			description = "Rename tab (status glyph stays live)",
			action = wezterm.action_callback(function(window, _, line)
				if line ~= nil then
					window:active_tab():set_title(line)
				end
			end),
		}),
	},
	-- Discovery aid for CLAUDE_WORKING/CLAUDE_IDLE/CLAUDE_PROC: shows the strings
	-- the state machine actually reads, so a marker that stops matching can be
	-- diagnosed by looking rather than by guessing.
	{
		key = "I",
		mods = "CTRL|SHIFT",
		action = wezterm.action_callback(function(window, pane)
			local uvars = pane.get_user_vars and pane:get_user_vars() or {}
			local msg = ("title: %s\nproc: %s\nagent_state: %s"):format(
				pane:get_title() or "<none>",
				pane:get_foreground_process_name() or "<none>",
				uvars.agent_state or "<none>"
			)
			window:toast_notification("wezterm tab state", msg, nil, 6000)
		end),
	},
}

-- Repeat-resize mode entered by Ctrl+p + H/J/K/L. Accepts hjkl with or without
-- Shift or Ctrl held so keeping Ctrl pressed across adjustments feels natural.
config.key_tables = {
	resize_pane = {
		{ key = "h", action = act.AdjustPaneSize({ "Left", 5 }) },
		{ key = "j", action = act.AdjustPaneSize({ "Down", 5 }) },
		{ key = "k", action = act.AdjustPaneSize({ "Up", 5 }) },
		{ key = "l", action = act.AdjustPaneSize({ "Right", 5 }) },
		{ key = "H", mods = "SHIFT", action = act.AdjustPaneSize({ "Left", 5 }) },
		{ key = "J", mods = "SHIFT", action = act.AdjustPaneSize({ "Down", 5 }) },
		{ key = "K", mods = "SHIFT", action = act.AdjustPaneSize({ "Up", 5 }) },
		{ key = "L", mods = "SHIFT", action = act.AdjustPaneSize({ "Right", 5 }) },
		{ key = "h", mods = "CTRL", action = act.AdjustPaneSize({ "Left", 5 }) },
		{ key = "j", mods = "CTRL", action = act.AdjustPaneSize({ "Down", 5 }) },
		{ key = "k", mods = "CTRL", action = act.AdjustPaneSize({ "Up", 5 }) },
		{ key = "l", mods = "CTRL", action = act.AdjustPaneSize({ "Right", 5 }) },
		{ key = "H", mods = "CTRL|SHIFT", action = act.AdjustPaneSize({ "Left", 5 }) },
		{ key = "J", mods = "CTRL|SHIFT", action = act.AdjustPaneSize({ "Down", 5 }) },
		{ key = "K", mods = "CTRL|SHIFT", action = act.AdjustPaneSize({ "Up", 5 }) },
		{ key = "L", mods = "CTRL|SHIFT", action = act.AdjustPaneSize({ "Right", 5 }) },
		{ key = "Escape", action = act.PopKeyTable },
		{ key = "Enter", action = act.PopKeyTable },
	},
}

-- What the last mouse selection copied or Ctrl+V sent, by window id, while its notice shows.
local copied = {}
-- The same for a notice shown inside agy, by pane id.
local copied_in_agy = {}
-- Seconds the notice stays: long enough to look away from the selection and read it.
local COPIED_SECONDS = 3

-- Status pill in the right corner of the tab bar when a pane mode or zoom is active,
-- after the notice that a selection was copied.
local function draw_right_status(window)
	if window == nil or not window.set_right_status then
		return
	end
	local cells = {}
	local notice = copied[window:window_id()]
	if notice then
		cells = {
			{ Foreground = { Color = palette.accent } },
			{ Text = " " .. notice.text .. " " },
			"ResetAttributes",
		}
	end
	local label, bg
	local key_table = window.active_key_table and window:active_key_table()
	if key_table == "resize_pane" then
		label, bg = " RESIZE ", "#9ccfd8"
	elseif window.leader_is_active and window:leader_is_active() then
		label, bg = " PANE ", palette.accent
	elseif window.active_tab and is_tab_zoomed(window:active_tab()) then
		label, bg = " ZOOM ", "#f6c177"
	end
	if label then
		cells[#cells + 1] = { Background = { Color = bg } }
		cells[#cells + 1] = { Foreground = { Color = palette.tab_active } }
		cells[#cells + 1] = { Attribute = { Intensity = "Bold" } }
		cells[#cells + 1] = { Text = label }
	end
	window:set_right_status(#cells > 0 and wezterm.format(cells) or "")
end
wezterm.on("update-right-status", draw_right_status)

-- The rows on the pane's screen, top first, and how many columns it has. Row by row,
-- because get_lines_as_text leaves out empty rows, and with them the row numbers.
local function screen_rows(pane)
	local size = pane:get_dimensions()
	local rows = {}
	for row = 1, size.viewport_rows do
		local y = size.physical_top + row - 1
		rows[row] = pane:get_text_from_region(0, y, size.cols, y):gsub("%s+$", "")
	end
	return rows, size.cols
end

-- Where Claude Code says it copied something: the empty row over the input box, ending two
-- columns short of the edge. agy keeps that row empty too. Returns the row (1 is the top of
-- the screen), or nil when agy shows anything else there: a menu, a question, text.
local function row_over_agy_input(pane, width)
	local lines, cols = screen_rows(pane)
	local rule = ("─"):rep(cols)
	for row = #lines - 1, 2, -1 do
		if lines[row] == rule and lines[row + 1]:sub(1, 1) == ">" then
			local free = lines[row - 1] == "" and width + 2 <= cols
			return free and row - 1 or nil, cols - 1 - width
		end
	end
end

-- Write over a pane's screen from `column` of `row`, and put the cursor back. The program in
-- the pane is not told: it never sees this text, and draws over it like any other cell.
local function write_over(window, pane, row, column, text)
	pane:inject_output(("\x1b7\x1b[%d;%dH%s\x1b[0m\x1b8"):format(row, column, text))
	-- inject_output changes the cells without repainting the window, so with agy idle a
	-- blanked notice stayed in view until the next key. Scrolling by nothing repaints.
	window:perform_action(act.ScrollByLine(0), pane)
end

-- Blank a notice written over agy's screen, wherever agy has scrolled it to since. A row that
-- now holds anything else is agy's again and is left alone.
local function blank_notice(window, pane, text, column)
	for row, line in ipairs((screen_rows(pane))) do
		if line:match("^%s*(.*)$") == text then
			write_over(window, pane, row, column, (" "):rep(#text))
		end
	end
end

-- The color Claude Code's own notice has.
local NOTICE_SGR = "\x1b[38;2;177;185;249m"

-- Show `text` over agy's input box for COPIED_SECONDS. False when there is no room for it.
local function say_in_agy(window, pane, text)
	if not is_agy_pane(pane:get_foreground_process_name() or "") then
		return false
	end
	local id = pane:pane_id()
	local last = copied_in_agy[id]
	if last then
		last.clear()
	end
	local row, column = row_over_agy_input(pane, #text)
	if not row then
		return false
	end
	write_over(window, pane, row, column, NOTICE_SGR .. text)
	local notice = {}
	-- Runs once: from the timer, or from a newer copy before it.
	function notice.clear()
		if copied_in_agy[id] == notice then
			copied_in_agy[id] = nil
			-- The window or the pane may be closed by now.
			pcall(blank_notice, window, pane, text, column)
		end
	end
	copied_in_agy[id] = notice
	wezterm.time.call_after(COPIED_SECONDS, notice.clear)
	return true
end

-- Shows `said` in the right corner of the tab bar for a few seconds.
local function say_in_tab_bar(window, said)
	local id = window:window_id()
	local notice = { text = said }
	copied[id] = notice
	draw_right_status(window)
	wezterm.time.call_after(COPIED_SECONDS, function()
		-- A newer notice has its own timer.
		if copied[id] == notice then
			copied[id] = nil
			draw_right_status(window)
		end
	end)
end

-- Say when a mouse selection was copied, as Claude Code does for its own. WezTerm copies
-- on release without a word, and agy and the shell leave the mouse to WezTerm. A program
-- that takes the mouse (Claude Code, nvim) never reaches these bindings, so nothing is
-- announced twice; holding Shift gives WezTerm the mouse there too.
--
-- In agy it shows where Claude Code shows its own. Its status line cannot do it: agy reruns
-- that only when something in agy changes, and a selection is not agy's. Anywhere else, or
-- with no room in agy, it goes in the tab bar, which covers nothing.
--
-- The count is of the text handed to the clipboard. WezTerm does not report whether the
-- desktop took it, so there is no "copy failed".
local function copy_and_say(complete)
	return wezterm.action_callback(function(window, pane)
		local text = window:get_selection_text_for_pane(pane)
		window:perform_action(complete, pane)
		-- A plain click ends here too, with nothing selected.
		if text == "" then
			return
		end
		local count = utf8.len(text) or #text
		local said = ("copied %d %s to clipboard"):format(count, count == 1 and "char" or "chars")
		if say_in_agy(window, pane, said) then
			return
		end
		say_in_tab_bar(window, said)
	end)
end

-- WezTerm's own actions for letting go of a selection: one click also opens a link.
config.mouse_bindings = {}
for streak, complete in ipairs({
	act.CompleteSelectionOrOpenLinkAtMouseCursor("ClipboardAndPrimarySelection"),
	act.CompleteSelection("ClipboardAndPrimarySelection"),
	act.CompleteSelection("ClipboardAndPrimarySelection"),
}) do
	for _, mods in ipairs({ "NONE", "SHIFT" }) do
		table.insert(config.mouse_bindings, {
			event = { Up = { streak = streak, button = "Left" } },
			mods = mods,
			action = copy_and_say(complete),
		})
	end
end

-- ─── Ctrl+V with a picture on the clipboard, in a pane on another machine ─────
--
-- Claude Code reads the clipboard of the machine it runs on, and ssh carries none. So
-- the picture is copied to that machine and the path of the copy is pasted, which Claude
-- Code attaches. Nothing is installed there. The alternative, a stand-in `xclip` on each
-- host with a tunnel back, lets any of them read this clipboard at any time.
--
-- Every other Ctrl+V goes to the program as before: a local pane, a clipboard with no
-- picture, and nvim, where it selects a block.

-- Where the copies go, under the home folder of both machines. The same place on both is
-- what makes `ssh b`, then `ssh a` back to here, work: this machine has the file already.
local IMAGE_DIR = ".cache/pasted-images"

-- Run in both places, by sh. The pictures are private and deleted once 7 days old.
local IMAGE_DIR_READY = ([[umask 077; d=$HOME/%s; mkdir -p "$d" || exit 1
find "$d" -name "*.png" -mtime +6 -delete; ]]):format(IMAGE_DIR)

-- Saves the picture and prints the file's name. Fails when there is none. The timeout
-- is for a program that owns the clipboard and has stopped answering.
local SAVE_IMAGE = IMAGE_DIR_READY
	.. [[
if [ -n "$WAYLAND_DISPLAY" ] && command -v wl-paste >/dev/null; then
	types() { timeout 5 wl-paste --list-types; }
	image() { timeout 5 wl-paste --type image/png; }
else
	types() { timeout 5 xclip -selection clipboard -t TARGETS -o; }
	image() { timeout 5 xclip -selection clipboard -t image/png -o; }
fi
types 2>/dev/null | grep -qx image/png || exit 1
name=$(date +%Y%m%d-%H%M%S-%N).png
image >"$d/$name" && [ -s "$d/$name" ] && printf %s "$name"]]

-- Takes the picture on stdin and prints the full path, or ELSEWHERE when ssh went on from
-- there to another machine: $2 is the one the shell in the pane last reported.
local ELSEWHERE = "elsewhere"
local TAKE_IMAGE = [[h=$(uname -n | cut -d. -f1 | tr A-Z a-z)
[ -z "$2" ] || [ "$2" = "$h" ] || { printf %s ]] .. ELSEWHERE .. [[; exit 1; }
]] .. IMAGE_DIR_READY .. [[cat >"$d/$1" && printf %s "$d/$1"]]

-- The hosts you said yes to, one a line. Machine-local, because it names them.
local IMAGE_HOSTS = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/dotfiles/image-hosts"

local function image_host_allowed(host)
	local file = io.open(IMAGE_HOSTS)
	if file == nil then
		return false
	end
	for line in file:lines() do
		if line == host then
			file:close()
			return true
		end
	end
	file:close()
	return false
end

-- Asks before the first picture goes to a host: it is written to a disk that other
-- people may be able to read. The warning comes first because a narrow pane cuts the end off.
local function with_image_host(window, pane, host, send)
	if image_host_allowed(host) then
		return send()
	end
	window:perform_action(
		act.InputSelector({
			title = "Paste a picture over ssh",
			description = ("Its admins can read what is saved there. Send pictures to %s?"):format(host),
			choices = { { id = "yes", label = "Yes, and do not ask again for " .. host }, { id = "no", label = "No" } },
			action = wezterm.action_callback(function(_, _, id)
				if id ~= "yes" then
					return
				end
				local file = io.open(IMAGE_HOSTS, "a")
				if file ~= nil then
					file:write(host, "\n")
					file:close()
				end
				send()
			end),
		}),
		pane
	)
end

-- `opts` and `dest` are those of the ssh in the pane, so the copy goes over its shared
-- connection and a host with a password does not ask for it again.
local function send_image(name, opts, dest, expected)
	local args = { "sh", "-c", 'image=$1; shift; exec ssh "$@" <"$image"', "sh" }
	args[#args + 1] = os.getenv("HOME") .. "/" .. IMAGE_DIR .. "/" .. name
	for _, opt in ipairs(opts) do
		args[#args + 1] = opt
	end
	for _, opt in ipairs({
		-- There is no terminal here to answer a question on.
		"-oBatchMode=yes",
		"-oConnectTimeout=5",
		"-oClearAllForwardings=yes",
		"-oRemoteCommand=none",
		"-T",
		dest,
		-- sh by name, because the login shell there may be another.
		("sh -c '%s' sh '%s' '%s'"):format(TAKE_IMAGE:gsub("'", "'\\''"), name, expected or ""),
	}) do
		args[#args + 1] = opt
	end
	return wezterm.run_child_process(args)
end

-- The host and options of the machine `pane` is on. nil when it is this one.
local function image_target(pane)
	-- A pane of a mux server on another machine has no ssh in it to look at. Whoever
	-- declares such a domain names its host here: { [domain name] = host }.
	local hosts = wezterm.GLOBAL.image_hosts
	local host = hosts and hosts[pane:get_domain_name()]
	if host then
		return {}, host, true
	end
	local ssh = pane_ssh(pane)
	return ssh_login(ssh and ssh.argv or {})
end

-- What is printed in a pane can name any machine, so only a plain name is ever handed to
-- ssh: one that starts with a dash would be read as an option.
local function reported_host(pane)
	local url = remote_dir(pane) and pane:get_current_working_dir()
	local host = url and short_host(url.host) or ""
	return host:match("^%w[%w-]*$")
end

local function paste(window, pane)
	local opts, dest, own = image_target(pane)
	local saved, name
	if opts ~= nil and not is_nvim_pane(pane) then
		saved, name = wezterm.run_child_process({ "sh", "-c", SAVE_IMAGE })
	end
	if not saved then
		return window:perform_action(act.SendKey({ key = "v", mods = "CTRL" }), pane)
	end

	local function failed(host, err)
		wezterm.log_error("paste image:", host, err)
		say_in_tab_bar(window, "picture not sent to " .. host)
	end
	local function done(path)
		say_in_tab_bar(window, "picture sent")
		pane:send_paste(path)
	end
	local function send()
		say_in_tab_bar(window, "sending picture to " .. dest)
		local expected = not own and reported_host(pane) or nil
		local ok, path, err = send_image(name, opts, dest, expected)
		if ok then
			return done(path)
		end
		if expected == nil or path ~= ELSEWHERE then
			return failed(dest, err)
		end
		-- A second ssh, typed inside the first. That machine may be reachable from here too.
		with_image_host(window, pane, expected, function()
			local there, its_path, why = send_image(name, {}, expected, expected)
			if there then
				return done(its_path)
			end
			failed(expected, why)
		end)
	end
	if own then
		return send()
	end
	with_image_host(window, pane, dest, send)
end
table.insert(config.keys, { key = "v", mods = "CTRL", action = wezterm.action_callback(paste) })

-- The sidecar names each session's TAB ("WORKER · <repo>", "BRAIN · <date>")
-- via `set-tab-title`. Claude Code emits OSC title sequences that overwrite the
-- OS window title, so mirror the stable tab name into the window title here
-- (with the live status appended) — that's what shows in the GNOME window
-- switcher, keeping multiple Jarvis terminals tellable apart.

-- ─── The BASE lane: follow the active tab ────────────────────────────────────
--
-- wezterm has no per-pane font. The Pane object can IDENTIFY a pane perfectly
-- well — get_foreground_process_name, get_user_vars, get_title are all there and
-- all cheap — but the only thing that can carry a font is the window, via
-- set_config_overrides. So one font has to do for every pane on screen, and the
-- only question is what picks it.
--
-- The TAB picks it, never the focused pane. Two fonts rarely share a cell size
-- (Liberation Mono fits 66 rows where 0xProto fits 50), so a swap re-grids the
-- window and every program in it gets a SIGWINCH. Until 2026-12-15 the focused
-- pane picked, and each Ctrl+hjkl between a Claude pane and a shell resized all
-- of them. What a tab contains does not change when focus moves inside it.
--
--   One pane in the tab   gets its own lane's font.
--
--   A split               shares one: `claude` if any pane is an agent, else
--                         `nvim.ui` if any is nvim, else `shell`. So a shell
--                         beside Claude wears the claude font. Starting or
--                         quitting the program that decides it still re-grids.
--
--   nvim's file text      is per cell (the SGR 5 lane), so it stays in `editor`
--                         whatever shares the tab. Only nvim's CHROME rides here.
--
-- Agents are tested first because a Claude pane that has shelled out to nvim
-- reports nvim as its foreground process — the ✳ in its title is what still
-- gives it away, and the pin has to win.

-- ─── Reader mode: side gutters ───────────────────────────────────────────────
--
-- The complaint this answers: on a wide display a full-width terminal puts
-- agent prose (Claude Code, Antigravity `agy`) on one very long line, and the
-- eye loses the return sweep back to the start of the next one.
--
-- CTRL+SHIFT+G answers it in two ways, by the focused pane. In Claude Code it
-- runs `/gutters`, from the `rich-markdown` mod, which draws the margin inside
-- that one pane, so it works in a split. `agy` has no margin setting and reads
-- its width straight off the pty's winsize, so for it the only lever is to make
-- the pty NARROWER, and window_padding is the one setting that does that without
-- surrendering half the window to an empty split. The rest of this block is
-- about that padding.
--
-- PERCENTAGES, not a target column count. wezterm sizes the grid as
-- (pixel width − padding) ÷ cell width, so a percentage narrows proportionally
-- and never has to know the cell size — which wezterm does not expose, and which
-- would otherwise have to be back-derived from get_dimensions() and a font size
-- on every apply. If one percentage stops being right across two displays, THAT
-- derivation is the fallback, not more levels.
--
-- The padding is applied only while the active tab holds Antigravity
-- (`is_agy_pane`), so a shell or an nvim tab keeps the full width it wants — a
-- wide `git log`, a side-by-side diff and oil's column are all worse narrowed,
-- and only chat prose is hurt by the long line. A tab that also holds Claude
-- Code gets none, or the padding and `/gutters` would add up in Claude's pane;
-- an `agy` beside Claude goes without.
--
-- The tab decides, not the focused pane, for the reason in the block above:
-- padding resizes the PTY just as a font swap does. set_config_overrides is a
-- window-level API and wezterm has no per-pane padding, so in an agent/shell
-- split the gutters sit at the window's edges whichever pane has focus. Reader
-- mode is for a full-window agent tab; in a split it works, and holds still.
--
-- Switching between an `agy` tab and a shell tab is still a resize each way.
-- That is the price of the follow, and it is why the gutters go no wider than
-- they have to.
local PAD_LEVELS = { 0, 15, 25 }

local function pad_index(window)
	return tonumber(wezterm.GLOBAL["pad_" .. tostring(window:window_id())]) or 1
end

-- What the active tab holds: any agent, nvim, and Claude Code in particular.
-- `pane`, the one the event came with, stands in when the window has no tab to ask.
local function tab_contents(window, pane)
	local tab = window:active_tab()
	local agent, nvim, claude = false, false, false
	for _, p in ipairs(tab and tab:panes() or { pane }) do
		local title = p:get_title() or ""
		local proc = p:get_foreground_process_name() or ""
		if is_agent_pane(title, proc) then
			agent = true
			claude = claude or is_claude_pane(title, proc)
		elseif proc:find(NVIM_PROC, 1, true) ~= nil then
			nvim = true
		end
	end
	return agent, nvim, claude
end

local function apply_overrides(window, pane)
	if window == nil then
		return
	end

	-- Resolved ONCE and reused for both overrides, rather than asked again down
	-- in the padding block, so the font and the padding answer to the same panes.
	local reader, nvim, claude = tab_contents(window, pane)
	local padded = reader and not claude

	local want
	if reader then
		want = FONTS.claude
	elseif nvim then
		want = FONTS["nvim.ui"]
	else
		want = FONTS.shell
	end

	local pad = pad_index(window)

	-- update-status fires about once a second per window, so the cache is what
	-- keeps this from rebuilding a font and reflowing the window on every tick.
	--
	-- GLOBAL rather than a file-local table, because wezterm evaluates this
	-- file per window and dispatches events from a pool of lua contexts: a
	-- local would be a different table depending on which context ran the
	-- callback, so the cache would miss at random and re-apply for no reason.
	--
	-- GLOBAL also SURVIVES a config reload, which is the thing that makes a
	-- stale entry possible — hence FONTS_SIG in the value. Pick a new font, the
	-- reload re-runs this file, the signature changes, and every window
	-- re-applies on its next tick instead of matching its own old cache entry.
	--
	-- The pad index is in the value for a second reason: it is what makes the
	-- CTRL+SHIFT+G toggle work at all. The toggle writes the new index and calls
	-- straight into here, and without the index in the signature this would match
	-- its own cache entry and return before setting a single override.
	--
	-- `padded` is in the value SEPARATELY from `want`, because `want` does not
	-- say it: Claude Code and `agy` wear the same font and only one is padded,
	-- and `theme` lets two lanes share a font. Without it, switching between two
	-- such tabs would match the cache and return: the font would be right (it
	-- already was) and the gutters would silently never appear, or never leave.
	--
	-- Flat string keys, not a nested table: GLOBAL proxies mutation of the
	-- top-level value only.
	local key = "overrides_" .. tostring(window:window_id())
	local val = want .. "@" .. FONTS_SIG .. "@" .. tostring(pad) .. "@" .. tostring(padded)
	if wezterm.GLOBAL[key] == val then
		return
	end
	wezterm.GLOBAL[key] = val

	-- Built from scratch on every apply rather than merged into whatever is
	-- already there. set_config_overrides replaces the whole table, so the
	-- alternative is a read-modify-write of get_config_overrides() — and that
	-- carries a stale key forward forever the first time one is retired. Every
	-- override this config sets is decided here, in this function; if a third
	-- one appears it goes in this table too, not in a second call somewhere else.
	--
	-- Level 0 and a tab that is not padded both set no window_padding key AT ALL rather
	-- than restating config.window_padding, so "off" means whatever that is.
	local overrides = { font = base_face(want) }
	local pct = PAD_LEVELS[pad]
	if padded and pct > 0 then
		overrides.window_padding = {
			left = pct .. "%",
			right = pct .. "%",
			top = PADDING.top,
			bottom = PADDING.bottom,
		}
	end
	window:set_config_overrides(overrides)
end

wezterm.on("update-status", apply_overrides)

-- update-status alone would already cover this, but only on its next tick.
-- Focusing a window and watching the font change a beat later reads as a bug,
-- so take the event that fires immediately as well.
wezterm.on("window-focus-changed", apply_overrides)

-- Appended rather than written into the config.keys literal above, because the
-- callback closes over apply_overrides and pad_index, both declared below that
-- point — a forward local would work but would put half this feature 100 lines
-- from the other half.
--
-- CTRL+SHIFT+G ("gutters") is free in wezterm's default key table; the obvious
-- R and M are not (ReloadConfiguration and Hide).
--
-- In Claude Code the key is passed on, where a keybinding can run
-- `/gutters`, a mod's command. Sent as the bytes of the kitty keyboard protocol (103 is g, 6 is
-- Ctrl+Shift) and not with SendKey: outside that protocol SendKey sends plain
-- Ctrl+G, which opens Claude Code's external editor. A Claude Code without the
-- mod ignores it.
--
-- CYCLE rather than an on/off toggle, so the level that suits a given display
-- is found by pressing the key rather than by editing this file and reloading.
table.insert(config.keys, {
	key = "G",
	mods = "CTRL|SHIFT",
	action = wezterm.action_callback(function(window, pane)
		if is_claude_pane(pane:get_title() or "", pane:get_foreground_process_name() or "") then
			window:perform_action(wezterm.action.SendString("\x1b[103;6u"), pane)
			return
		end

		local next_index = pad_index(window) % #PAD_LEVELS + 1
		wezterm.GLOBAL["pad_" .. tostring(window:window_id())] = next_index
		apply_overrides(window, pane)

		-- The level is set whether or not THIS tab has `agy`: refusing without
		-- it would leave you unable to arm it from the shell tab you
		-- happen to be in. No toast says which level you landed on. It used to,
		-- but GNOME keeps a notification up until it is dismissed (the timeout is
		-- a hint it ignores), and the window resizing is answer enough. From a
		-- shell tab nothing moves until a tab with `agy` is active.
	end),
})

return config
