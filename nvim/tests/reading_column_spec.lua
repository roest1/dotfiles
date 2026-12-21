-- Unit test for lua/external/reading_column.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/reading_column_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it.
--
-- What this guards: the side windows are real windows, so a mistake leaves
-- empty windows on screen that the user cannot get rid of, or a column that
-- never comes back. Each case is a way the layout changes under them.

local ok = true
local function check(name, got, want)
  local good = vim.deep_equal(got, want)
  print((good and '  pass  ' or '  FAIL  ') .. name)
  if not good then
    ok = false
    print('        got  ' .. vim.inspect(got, { newline = ' ', indent = '' }))
    print('        want ' .. vim.inspect(want, { newline = ' ', indent = '' }))
  end
end

print 'reading_column'
vim.o.swapfile = false
vim.o.number = true
vim.o.columns = 200
local column = require 'external.reading_column'
column.setup()

--- Let the scheduled sync run.
local function settle()
  vim.wait(30, function()
    return false
  end)
end

local function wins()
  return #vim.api.nvim_tabpage_list_wins(0)
end

--- The text area of `win`: its width, and the blank columns left and right of
--- it on the screen.
local function text(win)
  local info = vim.fn.getwininfo(win)[1]
  local width = info.width - info.textoff
  local left = info.wincol - 1 + info.textoff
  return { width = width, left = left, right = vim.o.columns - left - width }
end

local main = vim.api.nvim_get_current_win()
local doc = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(doc, 0, -1, false, { string.rep('word ', 60) })

column.set(doc, 90)
settle()
check('a wide window gets two side windows', wins(), 3)
local t = text(main)
check('its text is 90 columns', t.width, 90)
check('and centered', math.abs(t.left - t.right) <= 1, true)

vim.o.columns = 150
settle()
t = text(main)
check('a narrower screen keeps 90 columns', t.width, 90)
check('still centered', math.abs(t.left - t.right) <= 1, true)

vim.o.columns = 95
settle()
check('no room to spare: no side windows', wins(), 1)
vim.o.columns = 200
settle()
check('room again: they come back', wins(), 3)

vim.cmd 'wincmd h'
settle()
check('<C-w>h into a side window lands back in the text', vim.api.nvim_get_current_win(), main)

vim.cmd 'vsplit'
settle()
check('a vertical split takes the column away', wins(), 2)
vim.cmd 'close'
settle()
check('closing it brings the column back', wins(), 3)
check('in the window that had it', text(main).width, 90)

vim.cmd 'split'
settle()
check('a horizontal split keeps it', wins(), 4)
vim.cmd 'close'
settle()

vim.cmd 'enew'
settle()
check('another buffer in the window: no column', wins(), 1)
vim.cmd('buffer ' .. doc)
settle()
check('the buffer back: the column back', wins(), 3)

vim.cmd 'only'
settle()
check(':only does not leave it half-built', wins(), 3)

vim.bo[doc].modified = true
local quit = pcall(vim.cmd, 'quit')
settle()
check(':q refused for an unsaved change', quit, false)
check('and the column is back after it', wins(), 3)
vim.bo[doc].modified = false

vim.cmd 'tabnew'
local other_tab = vim.api.nvim_get_current_tabpage()
vim.cmd('buffer ' .. doc)
settle()
check('a second tab gets its own column', wins(), 3)
vim.cmd 'close'
settle()
check('closing its window closes the tab, side windows and all', vim.api.nvim_tabpage_is_valid(other_tab), false)

-- nvim cannot close its last window; with side windows it can, and would
-- leave only them. The buffer stays instead, as it would without a column.
vim.cmd 'close'
settle()
main = vim.api.nvim_get_current_win()
check('closing the last window with a column keeps the buffer', vim.api.nvim_get_current_buf(), doc)
check('in an ordinary window', vim.wo.number, true)
check('with its column', { wins(), text(main).width }, { 3, 90 })
column.set(doc, nil)
settle()
check('set(buf, nil) takes it away', wins(), 1)
check('and the window is the whole width again', text(main).width, 200 - vim.fn.getwininfo(main)[1].textoff)

print(ok and 'ALL PASS' or 'SOME FAILED')
