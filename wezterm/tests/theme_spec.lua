-- Unit test for the theme.conf reader in wezterm/wezterm.lua.
--
--   nvim --clean --headless -c "luafile wezterm/tests/theme_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; `make test` and CI grep for it. nvim is only the Lua
-- interpreter here: wezterm cannot be asked what a config evaluated to, so the
-- config is run against a stand-in for the `wezterm` module that records what
-- it was handed.
--
-- What this guards: the file is written by one program and read by two, and a
-- reader that trips on what the writer left behind takes the terminal's whole
-- config down with it. Every case below is a file some machine can really
-- have: none at all, the one from before the fonts moved in, a pick naming a
-- theme a later pull removed, a line cut short by a write in progress.

local ok = true
local function check(name, cond)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
  end
end

local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
local config_lua = here .. '/wezterm.lua'

-- Anything the config touches that this test has no opinion about.
local function blank()
  return setmetatable({}, {
    __index = function()
      return blank()
    end,
    __call = function()
      return blank()
    end,
  })
end

-- Evaluate the config with `files` in a scratch XDG_CONFIG_HOME. `config_dir`
-- is where the themes directory is looked for; the repo's own by default.
-- `global` stands in for wezterm.GLOBAL, which outlives a reload: hand two
-- loads the same table and the second is a reload of the first. The fourth
-- thing returned is the event handlers the config registered, by name, and the
-- fifth the functions it asked wezterm to call later.
local function load(files, config_dir, global)
  local home = vim.fn.tempname()
  vim.fn.mkdir(home .. '/dotfiles', 'p')
  vim.fn.mkdir(home .. '/wezterm', 'p')
  for path, lines in pairs(files or {}) do
    vim.fn.writefile(lines, home .. '/' .. path)
  end
  vim.env.XDG_CONFIG_HOME = home

  local watched, events, timers = {}, {}, {}
  package.loaded.wezterm = nil
  package.preload.wezterm = function()
    return {
      config_builder = function()
        return {}
      end,
      config_dir = config_dir or here,
      font_with_fallback = function(chain)
        return chain
      end,
      add_to_config_reload_watch_list = function(path)
        watched[#watched + 1] = path
      end,
      on = function(name, handler)
        events[name] = handler
      end,
      action = setmetatable({
        SendKey = function(arg)
          return { kind = 'SendKey', arg = arg }
        end,
        SendString = function(text)
          return { kind = 'SendString', text = text }
        end,
        ActivatePaneDirection = function(dir)
          return { kind = 'ActivatePaneDirection', dir = dir }
        end,
        SplitHorizontal = function(arg)
          return { kind = 'SplitHorizontal', arg = arg }
        end,
        SplitVertical = function(arg)
          return { kind = 'SplitVertical', arg = arg }
        end,
        SpawnCommandInNewTab = function(arg)
          return { kind = 'SpawnCommandInNewTab', arg = arg }
        end,
        SpawnCommandInNewWindow = function(arg)
          return { kind = 'SpawnCommandInNewWindow', arg = arg }
        end,
        AdjustPaneSize = function(arg)
          return { kind = 'AdjustPaneSize', arg = arg }
        end,
        ActivateKeyTable = function(arg)
          return { kind = 'ActivateKeyTable', arg = arg }
        end,
        Multiple = function(actions)
          return { kind = 'Multiple', actions = actions }
        end,
      }, {
        __index = function()
          return blank()
        end,
      }),
      format = function(items)
        local out = ''
        for _, cell in ipairs(items) do
          if cell.Text then
            out = out .. cell.Text
          end
        end
        return out
      end,
      action_callback = function(fn)
        return fn
      end,
      hostname = function()
        return 'Laptop.lan'
      end,
      GLOBAL = global or {},
      time = {
        call_after = function(_, fn)
          timers[#timers + 1] = fn
        end,
      },
      color = blank(),
      truncate_right = function(s)
        return s
      end,
    }
  end
  local config = dofile(config_lua)
  return config, watched, home, events, timers
end

-- A face is the chain handed to font_with_fallback; its head is the family,
-- as a string or as { family = ... }.
local function family(face)
  local head = face[1]
  return type(head) == 'table' and head.family or head
end

local function editor_family(config)
  for _, rule in ipairs(config.font_rules) do
    if rule.blink == 'Slow' then
      return family(rule.font)
    end
  end
end

local function read_theme(path)
  local set, n = {}, 0
  for _, line in ipairs(vim.fn.readfile(path)) do
    local k, v = line:match '^%s*([%a_][%w_.]*)%s*=%s*(.-)%s*$'
    if k then
      set[k] = v
      n = n + 1
    end
  end
  return set, n
end

print 'no file'
local plain, watched, home = load()
check('the terminal is the default palette', plain.colors.background == '#191724')
check(
  'agy headings and text are plain, its web links blue, and no ANSI color moves',
  vim.deep_equal(plain.colors.indexed, { [30] = '#5555ff', [35] = '#5555ff', [39] = '#e0def4', [252] = '#e0def4' })
    and not plain.colors.ansi
    and not plain.colors.brights
)
check('the shell lane is the default font', family(plain.font) == '0xProto Nerd Font')
check('the editor lane is the default font', editor_family(plain) == 'JetBrainsMono Nerd Font')
check('no opacity is set at all', plain.window_background_opacity == nil)
check('theme.conf is watched, so the first pick repaints', vim.tbl_contains(watched, home .. '/dotfiles/theme.conf'))

print 'a file the picker wrote'
local picked = load {
  ['dotfiles/theme.conf'] = {
    '# Written by `theme`.',
    'shell.font = Fira Code',
    'shell.colors = dracula',
    'shell.opacity = 0.9',
    'nvim.editor.font = Iosevka',
    'nvim.ui.colors = rose-pine-moon',
    'nvim.ui.transparent = true',
  },
}
check('shell.font is the base font', family(picked.font) == 'Fira Code')
check('nvim.editor.font is the SGR 5 font', editor_family(picked) == 'Iosevka')
check('shell.colors is the background', picked.colors.background == '#282a36')
check('shell.colors is the tab bar too', picked.colors.tab_bar.background == '#21222c')
check('and the frame the fancy tab bar draws', picked.window_frame.active_titlebar_bg == '#21222c')
check('shell.opacity is the background opacity', picked.window_background_opacity == 0.9)

print 'the file from before the fonts moved in'
local old = load { ['wezterm/fonts.conf'] = { 'shell = Fira Code', 'nvim.editor = Iosevka' } }
check('fonts.conf still sets the shell lane', family(old.font) == 'Fira Code')
check('fonts.conf still sets the editor lane', editor_family(old) == 'Iosevka')
local both = load {
  ['wezterm/fonts.conf'] = { 'shell = Fira Code' },
  ['dotfiles/theme.conf'] = { 'shell.font = Hack' },
}
check('theme.conf wins where both name a lane', family(both.font) == 'Hack')
-- theme.conf used to be nvim's alone, with the bare lane as the colorscheme.
local bare = load { ['dotfiles/theme.conf'] = { 'nvim.editor = onedark' } }
check('a bare lane in theme.conf is a colorscheme, not a font', editor_family(bare) == 'JetBrainsMono Nerd Font')

print 'a file that is wrong'
for name, lines in pairs {
  ['a theme no file is named for'] = { 'shell.colors = solarized' },
  ['a theme name that is a path'] = { 'shell.colors = ../themes/dracula' },
  ['an empty value'] = { 'shell.colors =' },
  ['a line cut short'] = { 'shell.col' },
} do
  local c = load { ['dotfiles/theme.conf'] = lines }
  check(name .. ' leaves the default palette', c.colors.background == '#191724')
end
for _, value in ipairs { '1', '1.5', '0', '0.1', '-0.5', 'ninety', '' } do
  local c = load { ['dotfiles/theme.conf'] = { 'shell.opacity = ' .. value } }
  check(('opacity %q sets nothing'):format(value), c.window_background_opacity == nil)
end
local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch .. '/themes', 'p')
vim.fn.writefile({ 'base = #000000', 'text = #ffffff' }, scratch .. '/themes/half.conf')
vim.fn.writefile({
  'base = black',
  'tab_active = #000000',
  'accent = #000000',
  'surface = #000000',
  'overlay = #000000',
  'highlight_med = #000000',
  'text = #ffffff',
  'muted = #000000',
  'subtle = #000000',
}, scratch .. '/themes/named.conf')
local half = load({ ['dotfiles/theme.conf'] = { 'shell.colors = half' } }, scratch)
check('a theme missing colors is not half applied', half.colors.background == '#191724' and half.colors.foreground == '#e0def4')
local named = load({ ['dotfiles/theme.conf'] = { 'shell.colors = named' } }, scratch)
check('a color that is not #rrggbb refuses the whole theme', named.colors.foreground == '#e0def4')

print 'the icon font'
-- Its entry in a chain, if it has one.
local function icon_font(face)
  for _, entry in ipairs(face) do
    if type(entry) == 'table' and entry.family == 'Material Icon Theme' then
      return entry
    end
  end
end
local function editor_face(config)
  for _, rule in ipairs(config.font_rules) do
    if rule.blink == 'Slow' then
      return rule.font
    end
  end
end
local has_font = vim.fn.tempname()
vim.fn.mkdir(has_font .. '/fonts', 'p')
vim.fn.writefile({}, has_font .. '/fonts/MaterialIconTheme.ttf')
local with_font = load({}, has_font)
check('it is in the base chain when its file is there', icon_font(with_font.font) ~= nil)
check('and in the editor lane, which replaces the base chain', icon_font(editor_face(with_font)) ~= nil)
-- Left to its default, wezterm keeps a color font for emoji and never draws a
-- private-use character from it.
check('it is told it is not an emoji font', (icon_font(with_font.font) or {}).assume_emoji_presentation == false)
-- Two cells is as far as wezterm lets a glyph run, and two cells of a 0.6em
-- face are 1.2em: past that it is shrunk to fit, and drawn smaller.
local scale = (icon_font(with_font.font) or {}).scale
check('it is scaled up, and by no more than two cells hold', scale ~= nil and scale > 1 and scale <= 1.2)
check('the base font is still the head of the chain', family(with_font.font) == '0xProto Nerd Font')
local no_font = vim.fn.tempname()
vim.fn.mkdir(no_font, 'p')
check('with no file it is not named: a missing family is a warning on every reload', icon_font(load({}, no_font).font) == nil)
local asked = load({ ['dotfiles/theme.conf'] = { 'icons = material' } }, no_font)
check('and the pick does not name it either', icon_font(asked.font) == nil)
local _, icon_watch = load({}, no_font)
check('where the file will be is watched, so its arrival is a reload', vim.tbl_contains(icon_watch, no_font .. '/fonts/MaterialIconTheme.ttf'))

-- A window holds its font as an override, set by the update-status handler
-- and cached in wezterm.GLOBAL so that it is set once and not every second.
-- One tick of that handler, for a shell pane in window 1: what it set, or nil.
local function tick(config_dir, global)
  local _, _, _, events = load({}, config_dir, global)
  local set
  local window = {
    window_id = function()
      return 1
    end,
    active_tab = function() end,
    set_config_overrides = function(_, overrides)
      set = overrides
    end,
  }
  local pane = {
    get_title = function()
      return 'bash'
    end,
    get_foreground_process_name = function()
      return '/usr/bin/bash'
    end,
  }
  events['update-status'](window, pane)
  return set
end
local survives = {}
local first = tick(no_font, survives)
check('a window is given its font as an override', first ~= nil and family(first.font) == '0xProto Nerd Font')
check('once, and not again on the next tick', tick(no_font, survives) == nil)
-- The reload after the font arrived. The window has an override already, and
-- it is the override that draws: left alone, every icon is an empty box.
local arrived = tick(has_font, survives)
check('the font arriving rebuilds the override of a window that had one', arrived ~= nil and icon_font(arrived.font) ~= nil)

print 'the themes that ship'
local KEYS = { 'base', 'tab_active', 'accent', 'surface', 'overlay', 'highlight_med', 'text', 'muted', 'subtle' }
local names = {}
for _, path in ipairs(vim.fn.glob(here .. '/themes/*.conf', false, true)) do
  local name = vim.fn.fnamemodify(path, ':t:r')
  names[#names + 1] = name
  local theme, n = read_theme(path)
  local whole = n == #KEYS
  for _, key in ipairs(KEYS) do
    whole = whole and theme[key] ~= nil and theme[key]:match '^#%x%x%x%x%x%x$' ~= nil
  end
  check(name .. ' is the nine colors and nothing else', whole)
  local c = load { ['dotfiles/theme.conf'] = { 'shell.colors = ' .. name } }
  check(name .. ' is what the terminal gets', c.colors.background == theme.base and c.colors.foreground == theme.text)
end
check('rose-pine, dracula and onedark are there', vim.tbl_contains(names, 'rose-pine') and vim.tbl_contains(names, 'dracula') and vim.tbl_contains(names, 'onedark'))

-- The default is a table in wezterm.lua, so the terminal has its colors before
-- the themes directory is linked. themes/rose-pine.conf is the same nine, for
-- the picker to list and preview. Nothing but this holds them together.
local literal, inside = {}, false
for _, line in ipairs(vim.fn.readfile(config_lua)) do
  if line:match '^local palette = {' then
    inside = true
  elseif inside and line:match '^}' then
    break
  elseif inside then
    local k, v = line:match '^%s*([%a_]+) = "(#%x+)"'
    if k then
      literal[k] = v
    end
  end
end
local file = read_theme(here .. '/themes/rose-pine.conf')
local same = true
for _, key in ipairs(KEYS) do
  same = same and literal[key] ~= nil and literal[key] == file[key]
end
check('themes/rose-pine.conf is the default palette in wezterm.lua', same)

print 'reader mode (Claude Code + agy)'
local function reader_tick(proc, title, global, pad_level)
  if pad_level then
    global['pad_1'] = pad_level
  end
  local _, _, _, events = load({ ['dotfiles/theme.conf'] = { 'claude.font = Fira Code' } }, nil, global)
  local set
  local window = {
    window_id = function()
      return 1
    end,
    active_tab = function() end,
    set_config_overrides = function(_, overrides)
      set = overrides
    end,
  }
  local pane = {
    get_title = function()
      return title or ''
    end,
    get_foreground_process_name = function()
      return proc
    end,
  }
  events['update-status'](window, pane)
  return set
end

local agy_gutters = reader_tick('/usr/local/bin/agy', 'agy', {}, 2)
check('agy gets reader-mode gutters when armed', agy_gutters ~= nil and agy_gutters.window_padding ~= nil and agy_gutters.window_padding.left == '15%')
check('and keeps the window\'s own top and bottom padding', agy_gutters ~= nil and agy_gutters.window_padding.top == '0.5cell' and agy_gutters.window_padding.bottom == 0)
check('agy uses the prose font lane', agy_gutters ~= nil and family(agy_gutters.font) == 'Fira Code')

local agy_old = reader_tick('/usr/local/bin/agy.1797095461026755699.old', 'agy', {}, 3)
check('auto-updated agy.*.old still gets reader-mode gutters', agy_old ~= nil and agy_old.window_padding ~= nil and agy_old.window_padding.left == '25%')

local not_agy = reader_tick('/usr/bin/strategy', 'strategy', {}, 2)
check('a process merely containing "agy" does not trigger gutters', not_agy ~= nil and not_agy.window_padding == nil)

local claude_gutters = reader_tick('/usr/bin/claude', '✳ claude', {}, 2)
check('claude code is not padded: /gutters draws its margin', claude_gutters ~= nil and claude_gutters.window_padding == nil)

-- Ctrl+Shift+G in a pane: what was sent to it, and the window's level after.
local function press_gutters(proc, title)
  local global = { pad_1 = 1 }
  local config = load(nil, nil, global)
  local sent
  local window = {
    window_id = function()
      return 1
    end,
    active_tab = function() end,
    set_config_overrides = function() end,
    perform_action = function(_, act)
      sent = act
    end,
  }
  local pane = {
    get_title = function()
      return title
    end,
    get_foreground_process_name = function()
      return proc
    end,
  }
  for _, key in ipairs(config.keys) do
    if key.key == 'G' and key.mods == 'CTRL|SHIFT' then
      key.action(window, pane)
    end
  end
  return sent, global.pad_1
end
local sent, level = press_gutters('/usr/bin/node', '✳ demo')
check('Ctrl+Shift+G is passed on to claude code', sent ~= nil and sent.kind == 'SendString' and sent.text == '\27[103;6u')
check('and leaves the window padding alone', level == 1)
sent, level = press_gutters('/usr/local/bin/agy', 'agy')
check('Ctrl+Shift+G in agy steps the window padding', sent == nil and level == 2)

-- The font and the gutters are the window's, and changing either resizes every
-- pane in it. So the tab picks them, and focus moving inside a split must not.
print 'moving focus inside a split'
local CLAUDE, SHELL, NVIM = { '/usr/bin/node', '✳ demo' }, { '/usr/bin/bash', 'bash' }, { '/usr/bin/nvim', 'nvim' }
local AGY = { '/usr/local/bin/agy', 'agy' }
-- Focus each of `kinds` in turn, in one tab that holds them all: the overrides
-- set on the first tick, and how many times they were set in total.
local function walk_split(kinds)
  local _, _, _, events = load({
    ['dotfiles/theme.conf'] = { 'shell.font = Hack', 'nvim.ui.font = Iosevka', 'claude.font = Fira Code' },
  }, nil, { pad_1 = 2 })
  local first_set, times = nil, 0
  local panes = {}
  for i, kind in ipairs(kinds) do
    panes[i] = {
      get_title = function()
        return kind[2]
      end,
      get_foreground_process_name = function()
        return kind[1]
      end,
    }
  end
  local window = {
    window_id = function()
      return 1
    end,
    active_tab = function()
      return {
        panes = function()
          return panes
        end,
      }
    end,
    set_config_overrides = function(_, overrides)
      first_set = first_set or overrides
      times = times + 1
    end,
  }
  for _, pane in ipairs(panes) do
    events['update-status'](window, pane)
  end
  return first_set, times
end
for _, row in ipairs {
  { 'a shell beside two Claudes', { SHELL, CLAUDE, CLAUDE }, 'Fira Code', false },
  { 'nvim beside Claude', { NVIM, CLAUDE }, 'Fira Code', false },
  { 'a shell beside agy', { SHELL, AGY }, 'Fira Code', true },
  { 'agy beside Claude', { AGY, CLAUDE }, 'Fira Code', false },
  { 'a shell beside nvim', { SHELL, NVIM }, 'Iosevka', false },
  { 'two shells', { SHELL, SHELL }, 'Hack', false },
} do
  local set, times = walk_split(row[2])
  check(row[1] .. ': focus changes nothing', times == 1)
  check(row[1] .. ': the font is ' .. row[3], set ~= nil and family(set.font) == row[3])
  check(row[1] .. ': gutters ' .. (row[4] and 'on' or 'off'), set ~= nil and (set.window_padding ~= nil) == row[4])
end

print 'agent tab states (Claude Code + agy)'
local _, _, _, tab_events = load()
local function format_tab(pane, tab_title)
  local out = tab_events['format-tab-title']({
    tab_title = tab_title or '',
    is_active = false,
    active_pane = pane,
  }, nil, nil, nil, false, 32)
  -- For an inactive tab: [1]=Bg, [2]=Intensity, [3]=lead space, [4]=glyph Fg,
  -- [5]=glyph Text, [6]=title Intensity, [7]=title Fg, [8]=title Text.
  return out[5].Text, out[7].Foreground.Color, out[8].Text
end

local g, c
g, c = format_tab { title = 'bash', foreground_process_name = '/usr/bin/bash', user_vars = {} }
check('plain shell gets plain glyph', g == '● ' and c == '#ffffff')

g, c = format_tab { title = 'strategy', foreground_process_name = '/usr/bin/strategy', user_vars = { agent_state = 'working' } }
check('a binary merely containing "agy" stays plain', g == '● ' and c == '#ffffff')

for _, row in ipairs {
  { state = 'working', glyph = '🔨 ', color = '#f6c177' },
  { state = 'waiting', glyph = '💬 ', color = '#eb6f92' },
  { state = 'asking', glyph = '\u{2754} ', color = '#b4befe' },
  { state = 'background', glyph = '\u{23F3} ', color = '#9ccfd8' },
  { state = 'complete', glyph = '⚡️ ', color = '#a6e3a1' },
  { state = nil, glyph = '⚡️ ', color = '#a6e3a1' },
} do
  g, c = format_tab {
    title = 'dotfiles',
    foreground_process_name = '/usr/local/bin/agy',
    user_vars = { agent_state = row.state },
  }
  check('agy state ' .. tostring(row.state) .. ' paints its glyph and color', g == row.glyph and c == row.color)
end

g, c = format_tab {
  title = 'dotfiles',
  foreground_process_name = '/usr/local/bin/agy.1797095461026755699.old',
  user_vars = { agent_state = 'working' },
}
check('auto-updating agy.<ts>.old still matches agy tab states', g == '🔨 ' and c == '#f6c177')

g, c = format_tab {
  title = 'bash',
  foreground_process_name = '/usr/bin/bash',
  user_vars = { agent_state = 'working' },
}
check('exiting agy to bash drops stale agent_state back to plain', g == '● ' and c == '#ffffff')

g, c = format_tab {
  title = '✳ dotfiles',
  foreground_process_name = '/usr/bin/node',
  user_vars = { agent_state = 'waiting' },
}
check('Claude pane reads agent_state', g == '💬 ' and c == '#eb6f92')

g, c = format_tab {
  title = '◐ dotfiles',
  foreground_process_name = '/usr/bin/node',
  user_vars = { agent_state = 'waiting' },
}
check('Claude title spinner still outranks agent_state', g == '🔨 ' and c == '#f6c177')

g, c = format_tab {
  title = '✳ dotfiles',
  foreground_process_name = '/usr/bin/node',
  user_vars = { claude_state = 'waiting' },
}
check('retired claude_state user var is ignored', g == '⚡️ ' and c == '#a6e3a1')

print 'pane leader and seamless navigation'
local nav_cfg, _, _, nav_events = load()
check('leader is Ctrl+p', nav_cfg.leader ~= nil and nav_cfg.leader.key == 'p' and nav_cfg.leader.mods == 'CTRL')

local function find_key(cfg, key, mods)
  for _, entry in ipairs(cfg.keys or {}) do
    if entry.key == key and entry.mods == mods then
      return entry
    end
  end
end

-- A pane running `argv` (a local shell when nil) whose last OSC 7 report was `url`.
local function here_pane(argv, url)
  return {
    get_foreground_process_name = function()
      return argv and '/usr/bin/' .. argv[1] or '/usr/bin/bash'
    end,
    get_foreground_process_info = function()
      return { argv = argv or { 'bash' }, cwd = '/home/me/notes' }
    end,
    get_current_working_dir = function()
      return url
    end,
  }
end
local function at(host, path)
  return { host = host, file_path = path }
end
local function open_with(action, pane)
  local performed
  action({
    perform_action = function(_, act_val)
      performed = act_val
    end,
  }, pane)
  return performed
end

local here = here_pane(nil, at('laptop', '/home/me/code'))
for _, want in ipairs {
  { 'Ctrl+p v splits side-by-side (vertical divider)', 'v', 'LEADER', 'SplitHorizontal' },
  { 'Ctrl+p h splits top/bottom (horizontal divider)', 'h', 'LEADER', 'SplitVertical' },
  { 'Ctrl+T opens a tab', 't', 'CTRL', 'SpawnCommandInNewTab' },
  { 'Ctrl+Shift+N opens a window', 'n', 'CTRL|SHIFT', 'SpawnCommandInNewWindow' },
} do
  local did = open_with(find_key(nav_cfg, want[2], want[3]).action, here)
  check(want[1], did.kind == want[4])
  check('  and a local pane is left to WezTerm', vim.deep_equal(did.arg, { domain = 'CurrentPaneDomain' }))
end

print 'a new pane beside ssh'
local split = find_key(nav_cfg, 'v', 'LEADER').action
-- What ssh is handed, after the bash that runs it.
local function ssh_args(argv, url)
  local arg = open_with(split, here_pane(argv, url)).arg
  return arg.args and vim.list_slice(arg.args, 5), arg
end
local function same(name, argv, url, want)
  local got = ssh_args(argv, url)
  check(name, vim.deep_equal(got, want))
end
local CLEAR = '-oClearAllForwardings=yes'
local function cd(dir)
  return "cd '" .. dir .. "' 2>/dev/null; exec \"$SHELL\" -l"
end
local remote = at('server', '/srv/app')

same('it goes to the same machine and folder', { 'ssh', 'server' }, remote, { CLEAR, '-oRemoteCommand=none', '-t', 'server', cd '/srv/app' })
local _, spawn = ssh_args({ 'ssh', 'server' }, remote)
check('the remote folder is never looked for on this machine', spawn.cwd == '/home/me/notes')
same('options stay, on either side of the host', { 'ssh', '-vAp22', '-i', 'key', 'me@server', '-l', 'root' }, remote, { '-vAp22', '-i', 'key', '-l', 'root', CLEAR, '-oRemoteCommand=none', '-t', 'me@server', cd '/srv/app' })
same('the command it ran there does not', { 'ssh', '-t', 'server', 'htop', '-d', '5' }, remote, { '-t', CLEAR, '-oRemoteCommand=none', '-t', 'server', cd '/srv/app' })
same('a quote in a folder name stays in the name', { 'ssh', 'server' }, at('server', "/srv/it's; reboot"), { CLEAR, '-oRemoteCommand=none', '-t', 'server', cd [[/srv/it'\''s; reboot]] })
-- Before the remote prompt, or from a shell that reports nothing, the last report
-- is this machine's own.
same('a folder of this machine is not used over there', { 'ssh', 'server' }, at('laptop', '/home/me/notes'), { CLEAR, 'server' })
same('nor is no report at all', { 'ssh', 'server' }, nil, { CLEAR, 'server' })
for name, argv in pairs {
  ['a tunnel'] = { 'ssh', '-N', '-L', '8080:localhost:80', 'server' },
  ['a tunnel with joined options'] = { 'ssh', '-vNL', '8080:localhost:80', 'server' },
  ['a control command'] = { 'ssh', '-O', 'exit', 'server' },
  ['ssh with no host'] = { 'ssh', '-v' },
  ['another program with an ssh of its own'] = { 'git', 'fetch', 'server' },
} do
  local args = ssh_args(argv, at('laptop', '/home/me/notes'))
  check(name .. ' opens a local pane', args == nil)
end

local local_tab = open_with(find_key(nav_cfg, 't', 'CTRL|SHIFT').action, here_pane({ 'ssh', 'server' }, remote))
check('Ctrl+Shift+T stays on this machine, where ssh was typed', local_tab.arg.args == nil and local_tab.arg.cwd == '/home/me/notes')

local pressed
local button = nav_events['new-tab-button-click']
local button_window = {
  perform_action = function(_, act_val)
    pressed = act_val
  end,
}
check('the + button follows ssh, in place of the default', button(button_window, here_pane({ 'ssh', 'server' }, remote), 'Left') == false and pressed.arg.args ~= nil)
pressed = nil
check('a right click on it keeps the launcher', button(button_window, here, 'Right') == nil and pressed == nil)

print 'pane resizing and navigation'
local resize_l = find_key(nav_cfg, 'L', 'LEADER|SHIFT')
local resize_ctrl_l = find_key(nav_cfg, 'L', 'LEADER|CTRL|SHIFT')
check('Ctrl+p L resizes and enters resize_pane mode', resize_l ~= nil and resize_l.action.kind == 'Multiple' and resize_l.action.actions[2].kind == 'ActivateKeyTable' and resize_l.action.actions[2].arg.name == 'resize_pane')
check('holding Ctrl (Ctrl+p Ctrl+Shift+L) also enters resize_pane mode', resize_ctrl_l ~= nil and resize_ctrl_l.action.kind == 'Multiple')
check('resize_pane key table is defined', nav_cfg.key_tables ~= nil and nav_cfg.key_tables.resize_pane ~= nil and #nav_cfg.key_tables.resize_pane >= 16)

local ctrl_l = find_key(nav_cfg, 'l', 'CTRL')
check('Ctrl+l navigation binding exists', ctrl_l ~= nil and type(ctrl_l.action) == 'function')

local function run_nav(binding, pane_count, proc, user_vars, opts)
  opts = opts or {}
  local performed, unzoomed
  local window = {
    active_tab = function()
      local panes = {}
      for i = 1, pane_count do
        panes[i] = i
      end
      return {
        panes = function()
          return panes
        end,
        panes_with_info = function()
          return { { is_zoomed = opts.zoomed or false } }
        end,
        get_pane_direction = function(_, dir)
          return opts.neighbor == dir and {} or nil
        end,
        set_zoomed = function(_, val)
          unzoomed = (val == false)
        end,
      }
    end,
    perform_action = function(_, act_val)
      performed = act_val
    end,
  }
  local pane = {
    get_foreground_process_name = function()
      return proc or '/usr/bin/bash'
    end,
    get_user_vars = function()
      return user_vars or {}
    end,
  }
  binding.action(window, pane)
  return performed, unzoomed
end

local single_res = run_nav(ctrl_l, 1, '/usr/bin/bash', {})
check('single-pane tab passes Ctrl+l through to shell', single_res ~= nil and single_res.kind == 'SendKey')

local split_shell = run_nav(ctrl_l, 2, '/usr/bin/bash', {})
check('split tab in bash moves directly to right pane', split_shell ~= nil and split_shell.kind == 'ActivatePaneDirection' and split_shell.dir == 'Right')

local split_stale = run_nav(ctrl_l, 2, '/usr/bin/bash', { IS_NVIM = 'true' })
check('stale IS_NVIM in bash does not hijack Ctrl+l', split_stale ~= nil and split_stale.kind == 'ActivatePaneDirection' and split_stale.dir == 'Right')

local zoomed_shell, did_unzoom = run_nav(ctrl_l, 2, '/usr/bin/bash', {}, { zoomed = true, neighbor = 'Right' })
check('moving out of a zoomed shell pane unzooms cleanly first', did_unzoom == true and zoomed_shell ~= nil and zoomed_shell.kind == 'ActivatePaneDirection' and zoomed_shell.dir == 'Right')

local split_nvim_proc = run_nav(ctrl_l, 2, '/usr/bin/nvim', {})
check('split tab in nvim (by process) passes Ctrl+l to nvim', split_nvim_proc ~= nil and split_nvim_proc.kind == 'SendKey')

local split_nvim_var = run_nav(ctrl_l, 2, '/usr/bin/ssh', { IS_NVIM = 'true' })
check('split tab in nvim (by IS_NVIM user var, e.g. over ssh) passes Ctrl+l to nvim', split_nvim_var ~= nil and split_nvim_var.kind == 'SendKey')

-- Neovim at the edge of its splits asks for the move through a user var.
local function ask(name, value, opts)
  opts = opts or {}
  local performed, unzoomed
  local function pane_with(id)
    return {
      pane_id = function()
        return id
      end,
    }
  end
  nav_events['user-var-changed']({
    active_pane = function()
      return pane_with(opts.focused or 1)
    end,
    active_tab = function()
      return {
        panes_with_info = function()
          return { { is_zoomed = opts.zoomed or false } }
        end,
        get_pane_direction = function()
          return {}
        end,
        set_zoomed = function(_, val)
          unzoomed = (val == false)
        end,
      }
    end,
    perform_action = function(_, act_val)
      performed = act_val
    end,
  }, pane_with(1), name, value)
  return performed, unzoomed
end
for _, dir in ipairs { 'Left', 'Down', 'Up', 'Right' } do
  local moved = ask('NVIM_NAV', dir)
  check('nvim asking for ' .. dir .. ' moves the focus', moved ~= nil and moved.kind == 'ActivatePaneDirection' and moved.dir == dir)
end
local _, asked_unzoom = ask('NVIM_NAV', 'Down', { zoomed = true })
check('nvim asking from a zoomed pane unzooms first', asked_unzoom == true)
check('a pane without focus cannot move it', ask('NVIM_NAV', 'Down', { focused = 2 }) == nil)
check('a value that is not a direction is ignored', ask('NVIM_NAV', 'Sideways') == nil)
check('another user var is ignored', ask('agent_state', 'Left') == nil)

local function status_for(state)
  local shown
  nav_events['update-right-status']({
    window_id = function()
      return 1
    end,
    active_key_table = function()
      return state.table
    end,
    leader_is_active = function()
      return state.leader or false
    end,
    active_tab = function()
      return {
        panes_with_info = function()
          return { { is_zoomed = state.zoomed or false } }
        end,
      }
    end,
    set_right_status = function(_, text)
      shown = text
    end,
  })
  return shown
end

check('right status shows RESIZE in resize_pane mode', status_for { table = 'resize_pane' } == ' RESIZE ')
check('right status shows PANE when leader is armed', status_for { leader = true } == ' PANE ')
check('right status shows ZOOM when a pane is zoomed', status_for { zoomed = true } == ' ZOOM ')
check('right status is empty otherwise', status_for {} == '')

-- wezterm's Lua has utf8 and nvim's LuaJIT does not.
_G.utf8 = _G.utf8 or { len = vim.fn.strchars }
local copy_config, _, _, _, copy_timers = load()
local corner, completed = '', 0
local shell = {
  get_foreground_process_name = function()
    return '/usr/bin/bash'
  end,
}
local function let_go(selected, streak, pane)
  for _, binding in ipairs(copy_config.mouse_bindings) do
    if binding.event.Up.streak == (streak or 1) and binding.mods == 'NONE' then
      binding.action({
        window_id = function()
          return 1
        end,
        get_selection_text_for_pane = function()
          return selected
        end,
        perform_action = function()
          completed = completed + 1
        end,
        set_right_status = function(_, text)
          corner = text
        end,
      }, pane or shell)
    end
  end
end

let_go ''
check('a click that selects nothing still opens links, and says nothing', completed == 1 and corner == '')
let_go 'héllo'
check('a selection is copied and counted in characters', completed == 2 and corner == ' copied 5 chars to clipboard ')
let_go('x', 2)
check('a double click says so too', completed == 3 and corner == ' copied 1 char to clipboard ')
copy_timers[1]()
check('the first notice running out leaves the newer one', corner == ' copied 1 char to clipboard ')
copy_timers[2]()
check('the notice goes away', corner == '')

-- agy's screen, 40 columns wide: its reply, the row over the input box, the box.
local rule = ('─'):rep(40)
local function agy_pane(rows)
  local pane = { wrote = {} }
  function pane.get_foreground_process_name()
    return '/home/me/.local/bin/agy'
  end
  function pane.pane_id()
    return 7
  end
  function pane.get_dimensions()
    return { cols = 40, viewport_rows = 24, physical_top = 100 }
  end
  function pane.get_text_from_region(_, _, y)
    return rows[y - 99] or ''
  end
  function pane.inject_output(_, text)
    local row, column, body = text:match '^\0277\027%[(%d+);(%d+)H(.-)\027%[0m\0278$'
    pane.wrote[#pane.wrote + 1] = { row = tonumber(row), column = tonumber(column), text = body }
  end
  return pane
end
local NOTICE = 'copied 5 chars to clipboard'

local rows = { 'a reply', '', rule, '> ', rule, 'status' }
local agy = agy_pane(rows)
let_go('héllo', 1, agy)
check('in agy it goes on the empty row over the input box', #agy.wrote == 1 and agy.wrote[1].row == 2)
check('ending two columns short of the edge', agy.wrote[1].column + #NOTICE - 1 == 38 and agy.wrote[1].text:find(NOTICE, 1, true) ~= nil)
check('and not in the tab bar as well', corner == '')
-- agy printed two more rows, which moved the notice up one and the input box down one.
rows[1], rows[2], rows[3], rows[4] = (' '):rep(11) .. NOTICE, 'more', '', rule
local before = completed
copy_timers[#copy_timers]()
check('blanking it repaints the window, which inject_output does not', completed == before + 1)
check('it is blanked where agy has scrolled it to', #agy.wrote == 2 and agy.wrote[2].row == 1 and agy.wrote[2].text == (' '):rep(#NOTICE))

agy = agy_pane { 'a reply', '', rule, '> ', rule }
let_go('héllo', 1, agy)
copy_timers[#copy_timers]()
check('a row agy has drawn over is left alone', #agy.wrote == 1)

agy = agy_pane { 'Allow this command?', '  1. Yes', '  2. No' }
let_go('héllo', 1, agy)
check('with no input box on screen it goes in the tab bar', #agy.wrote == 0 and corner == ' ' .. NOTICE .. ' ')
copy_timers[#copy_timers]()
agy = agy_pane { 'a reply', rule, '> ', rule }
let_go('héllo', 1, agy)
check('nor does it cover text over the box', #agy.wrote == 0 and corner == ' ' .. NOTICE .. ' ')
copy_timers[#copy_timers]()

print 'Ctrl+V with a picture'
-- Presses Ctrl+V in `pane` and returns what each command was handed, what was pasted, and
-- the last thing the window was asked to do. `replies` answers the ssh commands in order.
local function press_paste(pane, o)
  local config, _, home = load({ ['dotfiles/image-hosts'] = o.hosts or {} }, nil, { image_hosts = o.domains })
  local out = { ssh = {}, home = home }
  local wez = require 'wezterm'
  wez.log_error = function() end
  wez.run_child_process = function(args)
    if args[4] == nil then
      out.looked = true
      return o.picture ~= false, 'shot.png', ''
    end
    out.ssh[#out.ssh + 1] = vim.list_slice(args, 6)
    return unpack((o.replies or {})[#out.ssh] or { true, '/home/me/.cache/pasted-images/shot.png', '' })
  end
  wez.action.InputSelector = function(arg)
    return { kind = 'InputSelector', arg = arg }
  end
  pane.get_domain_name = function()
    return o.domain or 'local'
  end
  pane.send_paste = function(_, text)
    out.pasted = text
  end
  local window = {
    window_id = function()
      return 1
    end,
    set_right_status = function(_, text)
      out.said = text ~= '' and text or out.said
    end,
    perform_action = function(self, act_val, on)
      out.did = act_val
      if act_val.kind == 'InputSelector' and o.answer then
        act_val.arg.action(self, on, o.answer)
      end
    end,
  }
  find_key(config, 'v', 'CTRL').action(window, pane)
  return out
end
local function passed_on(out)
  return out.did ~= nil and out.did.kind == 'SendKey' and out.did.arg.key == 'v' and #out.ssh == 0 and out.pasted == nil
end
-- The host is the last word before the command.
local function sent_to(out, n)
  return out.ssh[n] and out.ssh[n][#out.ssh[n] - 1]
end
local on_server = { 'ssh', '-p22', 'me@server' }
local known = { 'me@server' }

local out = press_paste(here_pane(nil, at('laptop', '/home/me')), {})
check('a local pane gets the key, and the clipboard is not looked at', passed_on(out) and not out.looked)
check('so does an ssh pane when there is no picture', passed_on(press_paste(here_pane(on_server, remote), { hosts = known, picture = false })))
local over_there = here_pane(on_server, remote)
over_there.get_user_vars = function()
  return { IS_NVIM = 'true' }
end
check('and nvim over ssh', passed_on(press_paste(over_there, { hosts = known })))

out = press_paste(here_pane(on_server, remote), { hosts = known })
check('a picture goes to the host in the pane, with its options', sent_to(out, 1) == 'me@server' and out.ssh[1][1] == '-p22' and #out.ssh == 1)
check('and the path there is pasted', out.pasted == '/home/me/.cache/pasted-images/shot.png' and out.did == nil)

out = press_paste(here_pane(on_server, remote), {})
check('a new host is asked about, and nothing is sent yet', out.did.kind == 'InputSelector' and #out.ssh == 0)
check('no sends nothing', #press_paste(here_pane(on_server, remote), { answer = 'no' }).ssh == 0)
out = press_paste(here_pane(on_server, remote), { answer = 'yes' })
check('yes sends it and is remembered', #out.ssh == 1 and vim.deep_equal(vim.fn.readfile(out.home .. '/dotfiles/image-hosts'), known))

local hop = { { false, 'elsewhere', '' } }
out = press_paste(here_pane(on_server, at('inner', '/srv')), { hosts = { 'me@server', 'inner' }, replies = hop })
check('ssh inside ssh goes to the second machine', sent_to(out, 2) == 'inner' and out.pasted ~= nil)
out = press_paste(here_pane(on_server, at('inner', '/srv')), { hosts = known, replies = hop })
check('which is asked about too', out.did.kind == 'InputSelector' and #out.ssh == 1)
out = press_paste(here_pane(on_server, at('-oProxyCommand=id', '/srv')), { hosts = known, replies = hop })
check('a reported name that is an ssh option is never used', #out.ssh == 1 and out.pasted == nil)

out = press_paste(here_pane(on_server, remote), { hosts = known, replies = { { false, '', 'refused' } } })
check('a failure pastes nothing and says so', out.pasted == nil and out.said:find 'not sent to me@server' ~= nil)

-- A pane of a remote mux server: no ssh to see, and no question.
out = press_paste(here_pane(nil, nil), { domain = 'far', domains = { far = 'server' } })
check('a mux domain with a host goes there unasked', sent_to(out, 1) == 'server' and out.pasted ~= nil and out.did == nil)

print ''
print(ok and 'ALL PASS' or 'FAILURES')
