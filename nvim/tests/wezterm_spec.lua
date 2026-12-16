-- Unit test for lua/external/wezterm.lua (seamless <C-h/j/k/l> pane navigation).
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/wezterm_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; `make test` and CI grep for it.

local ok = true
local function check(name, cond)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
  end
end

local W = require 'external.wezterm'
-- What was sent to the terminal, with the value decoded: { 'NVIM_NAV=Left' }.
local sent = {}
W._send = function(seq)
  local name, value = seq:match '^\027%]1337;SetUserVar=([%w_]+)=([%w+/=]*)\007$'
  sent[#sent + 1] = name and (name .. '=' .. vim.base64.decode(value)) or seq
end

print 'wezterm navigation'

-- Create two side-by-side nvim splits: left and right.
vim.cmd 'vsplit'
vim.cmd.wincmd 'h'
local left = vim.api.nvim_get_current_win()
vim.cmd.wincmd 'l'
local right = vim.api.nvim_get_current_win()
check('setup produced two distinct splits', left ~= right)

-- As over ssh: the terminal is known, its pane and socket are not.
vim.env.TERM_PROGRAM = 'WezTerm'
vim.env.WEZTERM_PANE = nil

-- Moving left from the right split stays inside nvim and does not call wezterm.
sent = {}
W.navigate 'h'
check('moving between internal splits stays in nvim', vim.api.nvim_get_current_win() == left and #sent == 0)

-- Moving left again hits nvim's left edge and hands off to WezTerm.
sent = {}
W.navigate 'h'
check('hitting the left edge asks WezTerm for the pane to the left', #sent == 1 and sent[1] == 'NVIM_NAV=Left')

-- Moving right crosses back to the right split inside nvim, then hands off at the right edge.
sent = {}
W.navigate 'l'
check('moving right into the other nvim split asks for nothing', vim.api.nvim_get_current_win() == right and #sent == 0)
W.navigate 'l'
check('hitting the right edge asks for the pane to the right', #sent == 1 and sent[1] == 'NVIM_NAV=Right')
sent = {}
W.navigate 'j'
W.navigate 'k'
check('the top and bottom edges ask for the panes below and above', vim.deep_equal(sent, { 'NVIM_NAV=Down', 'NVIM_NAV=Up' }))

-- In any other terminal, hitting the edge is a quiet no-op.
vim.env.TERM_PROGRAM = 'other'
sent = {}
W.navigate 'l'
check('outside WezTerm, hitting an edge sends nothing', #sent == 0)

-- Floating windows never leap out into a neighboring WezTerm pane.
vim.env.TERM_PROGRAM = 'WezTerm'
local fbuf = vim.api.nvim_create_buf(false, true)
local fwin = vim.api.nvim_open_win(fbuf, true, { relative = 'editor', width = 10, height = 3, row = 1, col = 1 })
sent = {}
W.navigate 'h'
check('floating window does not hand off to WezTerm', #sent == 0)
if vim.api.nvim_win_is_valid(fwin) then
  vim.api.nvim_win_close(fwin, true)
end

-- setup() announces nvim, and takes it back on the way out.
sent = {}
W.setup()
vim.api.nvim_exec_autocmds('VimLeavePre', { group = 'external.wezterm' })
check('nvim announces itself, and clears it on exit', vim.deep_equal(sent, { 'IS_NVIM=true', 'IS_NVIM=' }))

-- A new pane opens in the folder last reported, so a :cd is reported.
local dir = vim.fn.tempname() .. '/50% done'
vim.fn.mkdir(dir, 'p')
sent = {}
vim.cmd.cd(vim.fn.fnameescape(dir))
local want = ('\027]7;file://%s%s/50%%25%%20done\027\\'):format(vim.uv.os_gethostname(), vim.uv.fs_realpath(vim.fs.dirname(dir)))
check('a :cd tells the terminal the machine and the folder', vim.deep_equal(sent, { want }))

print ''
print(ok and 'ALL PASS' or 'FAILURES')
