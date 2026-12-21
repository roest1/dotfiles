-- Unit test for lua/external/oilgit.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/oilgit_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it. Counts come from a real git in a scratch repo, so
-- this covers the flags oilgit passes as well as how it reads what they print.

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

print 'oilgit'
local M = require 'external.oilgit'

local root = vim.fs.joinpath(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())), 'oilgit')
vim.fn.delete(root, 'rf')
vim.fn.mkdir(root .. '/sub/deep', 'p')

local function git(...)
  local res = vim.system({ 'git', '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-C', root, ... }, { text = true }):wait()
  assert(res.code == 0, res.stderr)
end
local function write(name, text)
  local f = assert(io.open(root .. '/' .. name, 'wb'))
  f:write(text)
  f:close()
end
local function counts(dir)
  local map
  M.counts(dir, function(result)
    map = result
  end)
  vim.wait(5000, function()
    return map ~= nil
  end, 10)
  return map
end

git('init', '-q')
write('.gitignore', 'ignored.txt\n')
for _, name in ipairs { 'same.txt', 'edited.txt', 'staged.txt', 'gone.txt', 'moved.txt', 'with space.txt', 'new\nline.txt', 'ünï.txt', 'sub/inner.txt' } do
  write(name, 'one\ntwo\nthree\n')
end
write('image.bin', 'a\0b')
git('add', '-A')
git('commit', '-qm', 'base')

write('edited.txt', 'one\n2\nthree\nfour\n')
write('staged.txt', 'one\ntwo\nthree\nfour\n')
git('add', 'staged.txt')
write('staged.txt', 'one\ntwo\nthree\nfour\nfive\n')
vim.uv.fs_unlink(root .. '/gone.txt')
git('mv', 'moved.txt', 'arrived.txt')
for _, name in ipairs { 'with space.txt', 'new\nline.txt', 'ünï.txt', 'sub/inner.txt' } do
  write(name, 'one\ntwo\n')
end
write('image.bin', 'a\0c')
write('untracked.txt', 'one\ntwo')
write('untracked\nnew line.txt', 'one\n')
write('empty.txt', '')
write('ignored.txt', 'one\n')
write('sub/deep/new.txt', 'one\n')

check('the top directory', counts(root .. '/'), {
  ['edited.txt'] = { added = 2, deleted = 1 },
  ['staged.txt'] = { added = 2, deleted = 0 }, -- staged and unstaged together
  ['gone.txt'] = { added = 0, deleted = 3 },
  ['moved.txt'] = { added = 0, deleted = 3 }, -- a rename is its two halves
  ['arrived.txt'] = { added = 3, deleted = 0 },
  ['with space.txt'] = { added = 0, deleted = 1 },
  ['new\nline.txt'] = { added = 0, deleted = 1 },
  ['ünï.txt'] = { added = 0, deleted = 1 },
  ['untracked.txt'] = { added = 2 }, -- no newline at the end
  ['untracked\nnew line.txt'] = { added = 1 },
  -- and not image.bin, empty.txt, ignored.txt, same.txt, or anything under sub/
})
check('a subdirectory names its files from itself', counts(root .. '/sub/'), { ['inner.txt'] = { added = 0, deleted = 1 } })
check('outside a repo there is nothing', counts(vim.fs.dirname(root) .. '/'), {})

-- The stat columns: right-aligned within the widest value, nothing for a directory.
write('k.txt', string.rep('x', 1500))
M.setup { columns = { 'size' } }
check(
  'size pads to the widest and skips directories',
  M.stat_texts(root .. '/', {
    [1] = { name = 'sub', type = 'directory' },
    [2] = { name = 'k.txt', type = 'file' },
    [3] = { name = 'empty.txt', type = 'file' },
  }),
  { { '    ' }, { '1.5k' }, { '   0' } }
)
check('a name that is gone is blank', M.stat_texts(root .. '/', { [1] = { name = 'nope', type = 'file' } }), { { '' } })

vim.fn.delete(root, 'rf')
print(ok and 'ALL PASS' or 'FAILURES')
