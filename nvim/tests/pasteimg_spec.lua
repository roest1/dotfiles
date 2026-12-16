-- Unit test for lua/external/pasteimg.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/pasteimg_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it. wl-paste and xclip are stand-ins that print a fixed
-- "image", so this needs no display and never reads the real clipboard.

local ok = true
local function check(name, cond, detail)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
    print('        ' .. vim.inspect(detail, { newline = ' ', indent = '' }))
  end
end

print 'pasteimg'
vim.o.swapfile = false
require('external.pasteimg').setup()

local notes = {}
vim.notify = function(msg)
  table.insert(notes, msg)
end
local function said(text)
  return (notes[1] or ''):find(text, 1, true) ~= nil
end

local tmp = vim.fs.joinpath(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())), 'pasteimg')
local root = tmp .. '/project'
vim.fn.delete(tmp, 'rf')
vim.fn.mkdir(tmp .. '/bin', 'p')
local function stub(name, body)
  vim.fn.writefile({ '#!/bin/sh', body }, tmp .. '/bin/' .. name)
  vim.uv.fs_chmod(tmp .. '/bin/' .. name, tonumber('755', 8))
end
stub('wl-paste', 'case "$*" in *--list-types*) echo "$TYPES" ;; *) printf "wayland image" ;; esac')
stub('xclip', 'case "$*" in *TARGETS*) echo "$TYPES" ;; *) printf "x11 image" ;; esac')
vim.env.PATH = tmp .. '/bin:' .. vim.env.PATH

local function read(name)
  local f = io.open(root .. '/' .. name, 'rb')
  if not f then
    return nil
  end
  local data = f:read '*a'
  f:close()
  return data
end
local function listing()
  local names = {}
  for name in vim.fs.dir(root) do
    table.insert(names, name)
  end
  table.sort(names)
  return names
end
--- A fresh project with an image on the clipboard; `prepare` runs inside it.
local function paste(args, prepare)
  vim.cmd 'silent! %bwipeout!'
  vim.cmd.cd(tmp)
  vim.fn.delete(root, 'rf')
  vim.fn.mkdir(root .. '/sub', 'p')
  vim.cmd.cd(root)
  vim.env.WAYLAND_DISPLAY, vim.env.DISPLAY, vim.env.TYPES = 'wayland-0', nil, 'image/png'
  if prepare then
    prepare()
  end
  notes = {}
  vim.cmd('PasteImage ' .. args)
end

paste ''
local names = listing()
check('named after the time', #names == 2 and names[1]:match '^Screenshot%-%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%.png$' ~= nil, names)
check('with what the clipboard holds', read(names[1]) == 'wayland image', notes)

for _, case in ipairs {
  { '--rename diagram.png', 'diagram.png' },
  { '--rename diagram', 'diagram.png' },
  { '--rename=diagram', 'diagram.png' },
  { '--name diagram', 'diagram.png' },
  { '--rename sub/diagram', 'sub/diagram.png' },
  { [[--rename my\ diagram]], 'my diagram.png' },
  { "--rename it's$(x)", "it's$(x).png" },
} do
  paste(case[1])
  check(case[1] .. ' makes ' .. case[2], read(case[2]) == 'wayland image', { listing(), notes })
end

paste '--rename nowhere/diagram'
check('a directory that is not there is an error', vim.deep_equal(listing(), { 'sub' }) and #notes == 1 and not said 'Pasted', { listing(), notes })

paste('--rename taken', function()
  vim.fn.writefile({ 'precious' }, 'taken.png')
end)
check('an existing file is never overwritten', read 'taken.png' == 'precious\n' and said 'already exists', notes)
paste('--rename taken', function()
  vim.fn.writefile({ 'precious' }, 'taken.png')
  vim.uv.fs_chmod('taken.png', tonumber('200', 8))
end)
vim.uv.fs_chmod(root .. '/taken.png', tonumber('600', 8))
check('nor one that can be written but not read', read 'taken.png' == 'precious\n', { read 'taken.png', notes })
paste('--rename taken', function()
  vim.uv.fs_symlink('sub/elsewhere.png', 'taken.png')
end)
check('nor is a dangling link written through', read 'sub/elsewhere.png' == nil, notes)

paste('', function()
  vim.env.TYPES = 'text/plain'
end)
check('no image leaves no file', vim.deep_equal(listing(), { 'sub' }) and said 'no image on the clipboard', { listing(), notes })

paste('--rename x', function()
  vim.env.WAYLAND_DISPLAY, vim.env.DISPLAY = nil, ':0'
end)
check('X11 uses xclip', read 'x.png' == 'x11 image', notes)
paste('--rename x', function()
  vim.env.WAYLAND_DISPLAY = nil
end)
check('with no display it says so', vim.deep_equal(listing(), { 'sub' }) and said 'no clipboard-image backend', notes)

paste('--rename beside', function()
  vim.fn.writefile({ '' }, 'sub/open.txt')
  vim.cmd 'edit sub/open.txt'
end)
check('goes beside the file that is open', read 'sub/beside.png' == 'wayland image', { listing(), notes })

vim.cmd 'silent! %bwipeout!'
vim.cmd.cd(vim.fs.dirname(tmp))
vim.fn.delete(tmp, 'rf')
print(ok and 'ALL PASS' or 'FAILURES')
