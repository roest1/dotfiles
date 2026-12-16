-- Unit test for lua/external/copy.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/copy_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it. The clipboard is a variable here, never the real one.
--
-- What this guards: a file :Copy leaves out is silent. The text is pasted into a chat and
-- nobody notices that one was missing.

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

print 'copy'
vim.o.swapfile = false
local clipboard
local function set(lines)
  clipboard = table.concat(lines, '\n')
end
local function get()
  return vim.split(clipboard or '', '\n')
end
vim.g.clipboard = { name = 'test', copy = { ['+'] = set, ['*'] = set }, paste = { ['+'] = get, ['*'] = get } }
require('external.copy').setup()

local notes = {}
vim.notify = function(msg)
  table.insert(notes, msg)
end

local tmp = vim.fs.joinpath(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())), 'copy')
local root = tmp .. '/repo'
vim.fn.delete(tmp, 'rf')
local function write(name, text)
  vim.fn.mkdir(vim.fs.dirname(root .. '/' .. name), 'p')
  local f = assert(io.open(root .. '/' .. name, 'wb'))
  f:write(text)
  f:close()
end
--- The files :Copy put on the clipboard, named from `dir`.
local function copied(command, dir)
  clipboard, notes = nil, {}
  vim.cmd(command)
  local prefix, files = (dir or root) .. '/', {}
  for name in (clipboard or ''):gmatch '%-%-%- Start of ([^\n]+) %-%-%-' do
    table.insert(files, vim.startswith(name, prefix) and name:sub(#prefix + 1) or name)
  end
  return files
end

write('a.lua', 'return 1\n')
write('b.py', 'x = 1\n')
write('c.txt', 'text\n')
write('ünï code.txt', 'text\n')
write('image.png', 'a\0b')
write('ignored.txt', 'no\n')
write('.gitignore', 'ignored.txt\n')
write('sub/d.lua', 'return 2\n')
write('sub/deep/e.LUA', 'return 3\n')
assert(vim.system({ 'git', '-C', root, 'init', '-q' }):wait().code == 0)
vim.cmd.cd(root)

check('this directory, without ignored or binary files', copied 'Copy', { '.gitignore', 'a.lua', 'b.py', 'c.txt', 'ünï code.txt' })
local block = ('--- Start of %s/a.lua ---\nreturn 1\n--- End of %s/a.lua ---\n'):format(root, root)
check('each file between its markers', (clipboard or ''):find(block, 1, true) ~= nil, true)
check('-r adds the subdirectories', copied 'Copy -r', { '.gitignore', 'a.lua', 'b.py', 'c.txt', 'sub/d.lua', 'sub/deep/e.LUA', 'ünï code.txt' })
check('--ext=lua', copied 'Copy --ext=lua', { 'a.lua' })
check('--ext=.lua', copied 'Copy --ext=.lua', { 'a.lua' })
check('--ext={lua,py}', copied 'Copy --ext={lua,py}', { 'a.lua', 'b.py' })
check('--ext ignores case', copied 'Copy -r --ext=lua', { 'a.lua', 'sub/d.lua', 'sub/deep/e.LUA' })
check('an extension nothing has copies nothing', copied 'Copy --ext=rs', {})
check('and leaves the clipboard alone', { clipboard == nil, notes[1] }, { true, 'No files found' })
copied 'Copy --nope'
check('an unknown argument is reported', notes[1], 'Copy: unknown argument --nope')

vim.cmd('edit ' .. root .. '/sub/d.lua')
check("from an open file, that file's directory", copied('Copy', root .. '/sub'), { 'd.lua' })

vim.cmd('edit ' .. root .. '/a.lua')
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one', 'two', 'three' })
vim.cmd '2,3Copy'
check(
  'a range is those lines, as they are in the buffer',
  clipboard,
  ('--- Start of %s/a.lua (lines 2-3) ---\ntwo\nthree\n--- End of %s/a.lua ---\n'):format(root, root)
)
vim.cmd 'silent! %bwipeout!'

-- ~/.config/nvim is a link into the dotfiles clone, and files get opened through it.
vim.uv.fs_symlink(root .. '/sub', tmp .. '/link')
vim.cmd('edit ' .. tmp .. '/link/d.lua')
check('a directory reached through a link', copied('Copy', tmp .. '/link'), { 'd.lua' })
vim.cmd 'silent! %bwipeout!'

-- Outside a repo fd lists the files.
vim.fn.delete(root .. '/.git', 'rf')
check('outside a repo', copied 'Copy --ext={lua,py}', { 'a.lua', 'b.py' })

for i = 1, 105 do
  write(('many/%03d.txt'):format(i), 'x\n')
end
vim.cmd.cd(root .. '/many')
local many = copied 'Copy'
check('a directory stops at 100 files', { #many, notes[1] }, { 100, 'Found 105 files, copying the first 100.' })

vim.cmd.cd(vim.fs.dirname(tmp))
vim.fn.delete(tmp, 'rf')
print(ok and 'ALL PASS' or 'FAILURES')
