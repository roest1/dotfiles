-- Unit test for lua/external/findreplace.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/findreplace_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it. Needs rg and fd, which [bash] installs.
--
-- :FindReplace writes across a project, so this covers the input space instead of
-- sampling it. The code only cares what KIND of character it sees: every pair of
-- single characters shows which kinds exist, every short string over those kinds
-- covers the quote parser, and random longer text goes through the whole command.

local ok = true
local function check(name, cond, detail)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
    if detail ~= nil then
      print('        ' .. (type(detail) == 'string' and detail or vim.inspect(detail)))
    end
  end
end

for _, tool in ipairs { 'rg', 'fd' } do
  if vim.fn.executable(tool) ~= 1 then
    check(tool .. ' is installed', false)
  end
end

vim.o.swapfile = false -- the sandbox and CI may have nowhere to put one

local F = require 'external.findreplace'
F.setup()

local notes = {}
vim.notify = function(msg)
  table.insert(notes, msg)
end

local root = vim.fs.joinpath(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())), 'findreplace')

--- An empty project holding `files` (name -> lines), as the current directory.
local function project(files)
  vim.cmd 'silent! %bwipeout!'
  vim.cmd.cd(vim.fs.dirname(root))
  vim.fn.delete(root, 'rf')
  vim.fn.mkdir(root, 'p')
  vim.cmd.cd(root)
  for name, lines in pairs(files) do
    vim.fn.mkdir(vim.fs.dirname(vim.fs.joinpath(root, name)), 'p')
    vim.fn.writefile(lines, name)
  end
  notes = {}
end

--- Type `keys` at the prompts `command` is about to show.
local function run(command, keys)
  vim.api.nvim_feedkeys(keys or '', 't', false)
  vim.cmd('silent ' .. command)
  -- What a wrong match count left unread would be typed into the next case.
  while vim.fn.getchar(0) ~= 0 do
  end
end

--- The oracle: a plain literal replace, with no pattern in it anywhere.
local function literal(text, old, new)
  local out, from = {}, 1
  while true do
    local s, e = text:find(old, from, true)
    if not s then
      return table.concat(out) .. text:sub(from)
    end
    table.insert(out, text:sub(from, s - 1) .. new)
    from = e + 1
  end
end

-- ── every character, replaced by every character ───────────────────────────
print 'findreplace: single characters'
local printable = {}
for byte = 32, 126 do
  table.insert(printable, string.char(byte))
end
-- Each character alone, at both ends of a line, doubled, and beside a letter.
local every = {}
for _, c in ipairs(printable) do
  vim.list_extend(every, { c, c .. 'x' .. c .. c .. 'X' .. c })
end
local text = table.concat(every, '\n')
local wrong, cases = {}, 0
for _, old in ipairs(printable) do
  for _, new in ipairs(printable) do
    vim.api.nvim_buf_set_lines(0, 0, -1, false, every)
    -- Without the c flag: what it asks is the same, only here nobody answers.
    vim.cmd('silent ' .. F.substitution(old, new):gsub('gce$', 'ge'))
    cases = cases + 1
    if table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n') ~= literal(text, old, new) then
      table.insert(wrong, old .. new)
    end
  end
end
check('all ' .. cases .. ' pairs are a literal replace', cases == 9025 and #wrong == 0, vim.list_slice(wrong, 1, 10))

-- ── the quote parser, on every string up to six characters ─────────────────
print 'findreplace: quotes'
-- A second parser, from the help text: whole-word quotes go, any other quote stays.
local function reference(s)
  local args = {}
  while true do
    s = s:gsub('^%s+', '')
    if s == '' then
      return args
    end
    local q = s:sub(1, 1)
    if q == '"' or q == "'" then
      local found
      for i = 2, #s do
        if s:sub(i, i) == q and (i == #s or s:sub(i + 1, i + 1):match '%s') then
          found = i
          break
        end
      end
      if not found then
        return nil
      end
      table.insert(args, s:sub(2, found - 1))
      s = s:sub(found + 1)
    else
      local word = s:match '^%S+'
      table.insert(args, word)
      s = s:sub(#word + 1)
    end
  end
end
local disagree, strings = {}, 0
local function each(prefix, left)
  strings = strings + 1
  if not vim.deep_equal(F.split_quoted(prefix), reference(prefix)) then
    table.insert(disagree, prefix)
  end
  if left > 0 then
    for _, c in ipairs { 'a', ' ', '\t', '"', "'" } do
      each(prefix .. c, left - 1)
    end
  end
end
each('', 6)
check('all ' .. strings .. ' strings split as the help says', strings == 19531 and #disagree == 0, vim.list_slice(disagree, 1, 10))

-- ── random text through the whole command ──────────────────────────────────
print 'findreplace: the command'
local seed = tonumber(vim.env.FINDREPLACE_SEED) or os.time()
math.randomseed(seed)
local special = vim.split([[~&\/.*^$[]"'|%#-<>{}()+?= ]], '')
local function random_text(min, max)
  local out = {}
  for _ = 1, math.random(min, max) do
    local pool = math.random() < 0.6 and special or printable
    table.insert(out, pool[math.random(#pool)])
  end
  return table.concat(out)
end
--- As someone would have to type it, or nil when no quoting can say it.
local function typed(old, new)
  for _, a in ipairs { old, '"' .. old .. '"', "'" .. old .. "'" } do
    for _, b in ipairs { new, '"' .. new .. '"', "'" .. new .. "'" } do
      if vim.deep_equal(F.split_quoted(a .. ' ' .. b), { old, new }) then
        return a .. ' ' .. b
      end
    end
  end
end
--- nil when the files end up right, else what went wrong.
local function attempt(old, new)
  local args = typed(old, new)
  if not args then
    return nil, true
  end
  local hit = { old, 'x' .. old .. old .. 'y', 'nothing here' }
  project { ['a file.txt'] = hit, ['.hidden/b#%.txt'] = hit, ['c.txt'] = { 'zzz' } }
  local all = table.concat(hit, '\n')
  local in_c = ('zzz'):find(old, 1, true) ~= nil
  local done, message = pcall(run, 'FindReplace ' .. args, in_c and 'aaa' or 'aa')
  if not done then
    return message
  end
  for name, before in pairs { ['a file.txt'] = all, ['.hidden/b#%.txt'] = all, ['c.txt'] = 'zzz' } do
    local after = table.concat(vim.fn.readfile(name), '\n')
    if after ~= literal(before, old, new) then
      return name .. ' holds ' .. vim.inspect(after)
    end
  end
end
local smallest, tried = nil, 0
for _ = 1, 400 do
  local old, new = random_text(1, 5), random_text(0, 5)
  local problem, unsayable = attempt(old, new)
  if not unsayable then
    tried = tried + 1
  end
  if problem and (not smallest or #old + #new < #smallest.old + #smallest.new) then
    smallest = { old = old, new = new, problem = problem, seed = seed }
  end
end
check('random text is a literal replace in every file, and only there', tried > 200 and not smallest, smallest or tried)

-- ── what the property cannot see ───────────────────────────────────────────
project { ['a.txt'] = { 'old' }, ['b.txt'] = { 'old' } }
vim.cmd 'edit a.txt'
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'old, and unsaved' })
run 'FindReplace old new'
check('unsaved edits in a matching file stop it', vim.fn.readfile('a.txt')[1] == 'old' and vim.fn.readfile('b.txt')[1] == 'old')
check('naming the file', (notes[1] or ''):find('Save or undo these first: a.txt', 1, true), notes)

project { ['real.txt'] = { 'old' } }
vim.uv.fs_symlink('real.txt', 'link.txt')
vim.cmd 'edit link.txt'
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'old, and unsaved' })
run 'FindReplace old new'
check('also when the buffer was opened through a symlink', vim.fn.readfile('real.txt')[1] == 'old', notes)

if vim.uv.getuid() ~= 0 then -- root reads everything
  project { ['a.txt'] = { 'old' }, ['secret.txt'] = { 'old' } }
  vim.uv.fs_chmod('secret.txt', 0)
  run('FindReplace old new', 'a')
  check('an unreadable file does not hide the others', vim.fn.readfile('a.txt')[1] == 'new')
  check('and is reported', (notes[1] or ''):find 'rg skipped some files', notes)
end

for _, args in ipairs { '', 'one', 'one two three', '"" new', '"open new' } do
  project { ['a.txt'] = { 'one' } }
  run('FindReplace ' .. args)
  check('usage: ' .. vim.inspect(args), vim.startswith(notes[1] or '', 'Usage') and vim.fn.readfile('a.txt')[1] == 'one', notes)
end

project { ['a.txt'] = { 'old old', 'old' }, ['b.txt'] = { 'old' } }
run('FindReplace old new', 'yqy')
check(
  'q keeps what was answered and goes to the next file',
  vim.deep_equal(vim.fn.readfile 'a.txt', { 'new old', 'old' }) and vim.fn.readfile('b.txt')[1] == 'new',
  vim.fn.readfile 'a.txt'
)

-- CTRL-C is an interrupt, not a key, so it has to come from outside: a second nvim.
project { ['a.txt'] = { 'old' }, ['b.txt'] = { 'old' } }
local rtp = vim.fs.dirname(vim.fs.dirname(vim.api.nvim_get_runtime_file('lua/external/findreplace.lua', false)[1]))
local child = vim.fn.jobstart(
  { vim.v.progpath, '--clean', '-n', '--embed', '--headless', '--cmd', 'set runtimepath+=' .. vim.fs.dirname(rtp) },
  { rpc = true, cwd = root }
)
vim.rpcrequest(child, 'nvim_exec_lua', 'require("external.findreplace").setup()', {})
vim.rpcnotify(child, 'nvim_input', ':FindReplace old new<CR>')
local function at_prompt()
  return vim.rpcrequest(child, 'nvim_get_mode').mode == 'r?'
end
local asking = vim.wait(5000, at_prompt, 20)
vim.rpcrequest(child, 'nvim_input', '<C-c>')
local stopped = vim.wait(5000, function()
  return not at_prompt()
end, 20)
check('CTRL-C stops the whole run', asking and stopped and vim.fn.readfile('a.txt')[1] == 'old' and vim.fn.readfile('b.txt')[1] == 'old', { asking, stopped })
vim.fn.jobstop(child)

-- ── :Find ──────────────────────────────────────────────────────────────────
print 'find'
local function found()
  local list = vim.fn.argv()
  table.sort(list)
  return list
end
project { ['in.txt'] = { 'the word' }, ['word.txt'] = { '' }, ['word.d/inside.txt'] = { '' }, ['other.txt'] = { '' } }
run 'Find word'
check('finds by content, by name and by directory', vim.deep_equal(found(), { 'in.txt', 'word.d/inside.txt', 'word.txt' }), found())
project { ['in.txt'] = { 'a -foo flag' }, ['x-foo.txt'] = { '' }, ['other.txt'] = { '' } }
run 'Find -foo'
check('a word that starts with a dash is a word', vim.deep_equal(found(), { 'in.txt', 'x-foo.txt' }), { found(), notes })

vim.cmd.cd(vim.fs.dirname(root))
vim.fn.delete(root, 'rf')
print(ok and 'ALL PASS' or 'FAILURES')
