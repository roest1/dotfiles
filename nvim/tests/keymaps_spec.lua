-- Unit test for lua/keymaps.lua: what <Esc> clears.
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/keymaps_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; `make test` and CI grep for it.
--
-- What this guards: nvim 0.13 made `Q` place a multicursor and clears them with
-- <C-L>, which this config maps to split navigation. Without <Esc> doing it, no
-- key clears a cursor placed by accident.

local ok = true
local function check(name, cond)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
  end
end

require 'keymaps'

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mtx', false)
end

vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one', 'two', 'three' })

vim.o.hlsearch = true
press '/two<CR>'
check('a search is highlighted', vim.v.hlsearch == 1)
press '<Esc>'
check('<Esc> clears the search highlight', vim.v.hlsearch == 0)

-- A multicursor is an extmark in this namespace, so this half runs on 0.12 too.
local ns = vim.api.nvim_create_namespace 'nvim.multicursor'
local function cursors()
  return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
end

vim.api.nvim_buf_set_extmark(0, ns, 0, 0, {})
check('a cursor is placed', cursors() == 1)
press '<Esc>'
check('<Esc> clears it', cursors() == 0)

if vim.fn.has 'nvim-0.13' == 1 then
  press 'gg'
  press 'Q'
  press 'jQ'
  check('Q places cursors', cursors() == 2)
  press '<Esc>'
  check('<Esc> clears cursors placed with Q', cursors() == 0)
  press 'gQ'
  check('gQ still restores them', cursors() == 2)
else
  print '  skip  Q places cursors only from nvim 0.13'
end

print(ok and 'ALL PASS' or 'FAILURES')
