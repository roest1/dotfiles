-- Unit test for lua/external/filebuf.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/filebuf_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it. altfont and theme both ask this predicate which
-- windows are "the editor", so a wrong answer puts a plugin's window in the wrong font
-- and the wrong colors.

local ok = true
local function check(name, cond)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
  end
end

print 'filebuf'
vim.o.swapfile = false
local is_file_buf = require 'external.filebuf'

for _, case in ipairs {
  -- buffer name, buftype, is it a file you write?
  { '/tmp/a.lua', '', true },
  { '/tmp/not there yet.txt', '', true },
  { '/tmp/a:b//c', '', true },
  { '', '', false },
  { 'oil:///home/me/', 'acwrite', false },
  { 'oil-ssh://host/dir/', '', false },
  { 'fugitive:///repo/.git//0/a.lua', '', false },
  { '/tmp/scratch', 'nofile', false },
  { '/tmp/prompt', 'prompt', false },
  { '/tmp/nowrite', 'nowrite', false },
  { '/tmp/help.txt', 'help', false },
  { '/tmp/list', 'quickfix', false },
} do
  local name, buftype, want = unpack(case)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, name)
  vim.bo[buf].buftype = buftype
  check(("%s, buftype '%s': %s"):format(name == '' and 'no name' or name, buftype, want), is_file_buf(buf) == want)
  vim.api.nvim_buf_delete(buf, { force = true })
  if want then
    check('  and not once it is gone', is_file_buf(buf) == false)
  end
end

-- 'terminal' cannot be set by hand, only by opening one.
local term = vim.api.nvim_create_buf(true, false)
vim.api.nvim_open_term(term, {})
check("a terminal, buftype 'terminal': false", vim.bo[term].buftype == 'terminal' and not is_file_buf(term))

print(ok and 'ALL PASS' or 'FAILURES')
