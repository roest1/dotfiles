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
local ran = {}
W._run = function(cmd)
  ran[#ran + 1] = cmd
end

print 'wezterm navigation'

-- Create two side-by-side nvim splits: left and right.
vim.cmd 'vsplit'
vim.cmd.wincmd 'h'
local left = vim.api.nvim_get_current_win()
vim.cmd.wincmd 'l'
local right = vim.api.nvim_get_current_win()
check('setup produced two distinct splits', left ~= right)

vim.env.WEZTERM_PANE = '42'

-- Moving left from the right split stays inside nvim and does not call wezterm.
ran = {}
W.navigate 'h'
check('moving between internal splits stays in nvim', vim.api.nvim_get_current_win() == left and #ran == 0)

-- Moving left again hits nvim's left edge and hands off to WezTerm.
ran = {}
W.navigate 'h'
check(
  'hitting the left edge calls wezterm cli activate-pane-direction Left',
  #ran == 1 and ran[1][1] == 'wezterm' and ran[1][2] == 'cli' and ran[1][3] == 'activate-pane-direction' and ran[1][4] == 'Left'
)

-- Moving right crosses back to the right split inside nvim, then hands off at the right edge.
ran = {}
W.navigate 'l'
check('moving right into the other nvim split does not call wezterm', vim.api.nvim_get_current_win() == right and #ran == 0)
W.navigate 'l'
check('hitting the right edge calls wezterm cli activate-pane-direction Right', #ran == 1 and ran[1][4] == 'Right')

-- Outside WezTerm (WEZTERM_PANE unset), hitting the edge is a quiet no-op.
vim.env.WEZTERM_PANE = nil
ran = {}
W.navigate 'l'
check('outside WezTerm, hitting an edge does not invoke wezterm cli', #ran == 0)

-- Floating windows never leap out into a neighboring WezTerm pane.
vim.env.WEZTERM_PANE = '42'
local fbuf = vim.api.nvim_create_buf(false, true)
local fwin = vim.api.nvim_open_win(fbuf, true, { relative = 'editor', width = 10, height = 3, row = 1, col = 1 })
ran = {}
W.navigate 'h'
check('floating window does not trigger wezterm cli handoff', #ran == 0)
if vim.api.nvim_win_is_valid(fwin) then
  vim.api.nvim_win_close(fwin, true)
end

print ''
print(ok and 'ALL PASS' or 'FAILURES')
