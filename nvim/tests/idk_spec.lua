-- Unit test for lua/external/idk.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/idk_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; `make test` greps for it. The `idk` command is a stand-in
-- that records what it was sent, so nothing is asked of Claude.

local ok = true
local function check(name, cond, detail)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
    print('        ' .. vim.inspect(detail, { newline = ' ', indent = '' }))
  end
end

print 'idk'
vim.o.swapfile = false
vim.g.mapleader = ' '
local idk = require 'external.idk'
idk.setup()

local notes = {}
vim.notify = function(msg)
  table.insert(notes, msg)
end

local tmp = vim.fs.joinpath(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())), 'idk')
vim.fn.delete(tmp, 'rf')
vim.fn.mkdir(tmp .. '/bin', 'p')
vim.fn.mkdir(tmp .. '/project/.git', 'p')
local path = vim.env.PATH
vim.env.IDK_TEST = tmp

local function stub(body)
  vim.fn.writefile(vim.list_extend({ '#!/usr/bin/env bash', 'cd "$IDK_TEST"', 'echo "$*" >args', 'cat >sent' }, body), tmp .. '/bin/idk')
  vim.uv.fs_chmod(tmp .. '/bin/idk', tonumber('755', 8))
end
local function read(name)
  return table.concat(vim.fn.readfile(tmp .. '/' .. name), '\n')
end
local function wait(cond)
  return vim.wait(3000, cond, 10)
end
local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mtx', false)
end

local code = { 'local a = 1', 'local function add(x)', '  return x + a', 'end', 'return add' }
local file = tmp .. '/project/add.lua'
vim.fn.writefile(code, file)

vim.env.PATH = '/nonexistent'
idk.run 'why?'
check('without the command it says so', (notes[1] or ''):find 'not installed' ~= nil, notes)
vim.env.PATH = tmp .. '/bin:' .. path

-- What is sent.
vim.cmd.edit(file)
vim.treesitter.start(0, 'lua')
vim.treesitter.get_parser(0):parse()
vim.api.nvim_win_set_cursor(0, { 3, 0 })
local prompt, cwd = idk.compose 'why?'
check('the function around the cursor', prompt:find('lines 2-4:\n\n```lua\nlocal function add(x)\n  return x + a\nend\n```', 1, true) ~= nil, prompt)
check('the question first, then the file and line', prompt:find('why?\n\nI am in ' .. file .. ', line 3.', 1, true) == 1, prompt)
check('it runs in the project', cwd == tmp .. '/project', cwd)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
check('outside a function, no code', idk.compose('why?'):find '```' == nil, idk.compose 'why?')
prompt = idk.compose('why?', { 1, 1 })
check('a selection wins', prompt:find('Selected lines 1-1:\n\n```lua\nlocal a = 1\n```', 1, true) ~= nil, prompt)
vim.api.nvim_buf_set_lines(0, 0, 1, false, { 'x = "````"' })
prompt = idk.compose('why?', { 1, 1 })
check('backticks in the code cannot end the fence', prompt:find('`````lua', 1, true) ~= nil, prompt)
check('unsaved changes are mentioned', prompt:find 'not saved' ~= nil, prompt)
vim.cmd 'edit!'

-- What comes back.
stub {
  'printf "# Answer\\n" >answer.md',
  -- Split mid-line, as a pipe may deliver it.
  [[printf '{"type":"answer","file":"%s/answer.md",' "$IDK_TEST"; sleep 0.05; echo '"session":"s1"}']],
}
local code_win = vim.api.nvim_get_current_win()
idk.run('why?', { 1, 1 })
check(
  'the answer opens in a second window',
  wait(function()
    return #vim.api.nvim_list_wins() == 2
  end),
  notes
)
check('the cursor stays in the code', vim.api.nvim_get_current_win() == code_win)
check('no session to resume', read 'args' == '--editor', read 'args')

vim.cmd.wincmd 'w'
check('it holds the answer', vim.api.nvim_get_current_line() == '# Answer', vim.api.nvim_buf_get_name(0))
vim.fn.delete(tmp .. '/sent')
idk.run 'and then?'
wait(function()
  return vim.fn.filereadable(tmp .. '/sent') == 1 and read 'sent' ~= ''
end)
check('a question in the answer is a follow-up', read 'args' == '--editor --resume s1' and read 'sent' == 'and then?', { read 'args', read 'sent' })
vim.wait(300)
check('and reuses the window', #vim.api.nvim_list_wins() == 2, vim.api.nvim_list_wins())
press 'q'
check('q closes it', #vim.api.nvim_list_wins() == 1)

-- Keys: the visual mapping passes the selection on.
local asked
local real_run = idk.run
idk.run = function(_, range)
  asked = range
end
vim.ui.input = function(_, done)
  done 'why?'
end
vim.api.nvim_win_set_cursor(0, { 4, 0 })
press 'Vkk a'
check('V then <leader>a passes the lines, selected upward too', vim.deep_equal(asked, { 2, 4 }), asked)
asked = 'untouched'
press ' a'
check('<leader>a alone passes none', asked == nil, asked)
idk.run = real_run

-- Permission.
stub {
  'rm -f reply decision; mkfifo reply; exec 3<>reply',
  [[echo '{"type":"ask","what":"ls -la","outside":true,"reply":"'"$IDK_TEST"'/reply"}']],
  'read -r -t 3 answer <&3; echo "$answer" >decision',
  'echo refused >&2; exit 1',
}
local function float()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      return win
    end
  end
end
local function decide(act)
  vim.fn.delete(tmp .. '/decision')
  notes = {}
  idk.run('why?', { 1, 1 })
  if not wait(float) then
    return 'no window'
  end
  act()
  wait(function()
    return vim.fn.filereadable(tmp .. '/decision') == 1 and read 'decision' ~= '' and #notes == 2
  end)
  return read 'decision'
end
idk.guard = 0
local title
check('y allows', decide(function()
  title = vim.inspect(vim.api.nvim_win_get_config(float()).title)
  press 'y'
end) == 'y')
check('the window says it leaves the sandbox', title:find 'outside the sandbox' ~= nil, title)
check('n refuses', decide(function()
  press 'n'
end) == 'n')
check('a failure is reported with its reason', notes[2] == 'idk: refused', notes)
check('leaving the window refuses', decide(function()
  vim.api.nvim_set_current_win(code_win)
end) == 'n')
idk.guard = 60000
check('a y already being typed does not allow', decide(function()
  press 'y'
  press 'n'
end) == 'n')
idk.guard = 0
local get_mode = vim.api.nvim_get_mode
vim.api.nvim_get_mode = function()
  return { mode = 'r', blocking = true }
end
local hidden
vim.defer_fn(function()
  hidden = float() == nil
  vim.api.nvim_get_mode = get_mode
end, 400)
local decision = decide(function()
  press 'n'
end)
check('it waits while "Press ENTER" would hide it', hidden and decision == 'n', { hidden, decision })
check('no window is left', float() == nil)

vim.cmd 'silent! %bwipeout!'
vim.fn.delete(tmp, 'rf')
print(ok and 'ALL PASS' or 'FAILURES')
