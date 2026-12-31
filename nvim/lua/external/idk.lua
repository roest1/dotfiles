-- idk -- how do I ask about the code I am looking at without leaving it?
--
--   <leader>a             ask about the function under the cursor, or the file
--   V then <leader>a      ask about the selection
--   <leader>a in an answer   a follow-up to it
--   :Idk {question}       the same, with the question on the command line
--
-- The answer opens beside the code as rendered markdown. Focus stays where it
-- is: an answer that took the cursor would land in the middle of typing.
--
-- The work is done by a command named `idk`, which is not in this repo: a
-- machine gets it from a plugin (lib/plugins.sh). `idk --editor` takes the
-- question on stdin and prints one JSON object a line, an `ask` for each
-- permission it needs and the `answer` last. Without the command, asking says
-- so and nothing else changes.
--
-- Rejected: claudecode.nvim. It connects the editor to a running session, for
-- conversations; this is one question and one reply.

local M = {}

local TITLE = 'idk'

-- From this many columns the answer goes on the right, below it underneath.
-- Two windows of 80 columns, so neither code nor prose is squeezed.
local SIDE_BY_SIDE = 160

--- Milliseconds a permission request ignores `y`. It opens on its own, so a `y`
--- already on its way (a yank) would otherwise allow it unread.
M.guard = 500

--- The answer shown in each tab, and the number of the question it answers.
---@type table<integer, { win: integer, number: integer }>
local shown = {}

--- Questions asked so far. A higher number was asked later, whichever answer comes first.
local count = 0

local function notify(msg, level)
  vim.notify(TITLE .. ': ' .. msg, level or vim.log.levels.INFO, { title = TITLE })
end

-- ─── What is sent ─────────────────────────────────────────────────────────────

--- The lines of the function around the cursor, 1-based and inclusive, or nil.
--- Node types differ by language, but most grammars name them function or
--- method. Where one does not, the file and the line are sent instead.
local function function_range(buf)
  local ok, node = pcall(vim.treesitter.get_node, { bufnr = buf })
  while ok and node do
    local kind = node:type()
    if (kind:find 'function' or kind:find 'method') and not kind:find 'call' and not kind:find 'name' then
      local first, _, last, last_col = node:range()
      -- A node that ends at column 0 ends on the line before.
      last = last_col == 0 and last - 1 or last
      if last > first then
        return first + 1, last + 1
      end
    end
    node = node:parent()
  end
end

--- `lines` in a fence longer than any run of backticks in them.
local function fenced(lines, lang)
  local fence = '```'
  for _, line in ipairs(lines) do
    for run in line:gmatch '`+' do
      if #run >= #fence then
        fence = run .. '`'
      end
    end
  end
  return fence .. lang .. '\n' .. table.concat(lines, '\n') .. '\n' .. fence
end

---@class idk.Place
---@field parts string[] what the question is about, for Claude
---@field cwd string where Claude runs, so the project's own rules load
---@field session string? the answer I am in, which makes the question a follow-up
---@field win integer
---@field tab integer

--- Where I am. Taken when I start asking: an answer that arrives while I type
--- can replace the one I am asking about.
---@param range { [1]: integer, [2]: integer }? selected lines, 1-based, inclusive
---@return idk.Place
local function here(range)
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local place = {
    parts = {},
    cwd = vim.fn.getcwd(),
    session = vim.b[buf].idk_session,
    win = vim.api.nvim_get_current_win(),
    tab = vim.api.nvim_get_current_tabpage(),
  }
  local oil_dir = name:match '^oil://(.*)'
  if oil_dir then
    place.cwd = oil_dir
    table.insert(place.parts, 'I am in a file browser, in ' .. oil_dir)
    if range then
      local oil = require 'oil'
      local names = {}
      for line = range[1], range[2] do
        local entry = oil.get_entry_on_line(buf, line)
        table.insert(names, entry and entry.name)
      end
      table.insert(place.parts, 'Selected entries:\n\n' .. fenced(names, ''))
    end
    return place
  end

  local is_file = vim.bo[buf].buftype == '' and name ~= ''
  if place.session then
    -- A session belongs to the folder it started in.
    place.cwd = vim.b[buf].idk_cwd
    if not range then
      return place
    end
    table.insert(place.parts, 'This is about part of your answer.')
  elseif is_file then
    local root = vim.fs.root(buf, '.git') or vim.fs.dirname(name)
    if vim.fn.isdirectory(root) == 1 then
      place.cwd = root
    end
    table.insert(place.parts, ('I am in %s, line %d.'):format(name, vim.api.nvim_win_get_cursor(0)[1]))
    if vim.bo[buf].modified then
      table.insert(place.parts, 'It has changes that are not saved to disk yet.')
    end
  end

  local what = 'Selected lines'
  if not range and is_file then
    what = 'The function I am in, lines'
    local first, last = function_range(buf)
    range = first and { first, last } or nil
  end
  if range then
    local lines = vim.api.nvim_buf_get_lines(buf, range[1] - 1, range[2], false)
    table.insert(place.parts, ('%s %d-%d:\n\n%s'):format(what, range[1], range[2], fenced(lines, vim.bo[buf].filetype)))
  end
  return place
end

--- The question with where I am.
---@param question string
---@param range { [1]: integer, [2]: integer }? selected lines, 1-based, inclusive
---@param place idk.Place? where the question was asked from, if not from here
---@return string prompt
---@return string cwd
function M.compose(question, range, place)
  place = place or here(range)
  return table.concat({ question, unpack(place.parts) }, '\n\n'), place.cwd
end

-- ─── What comes back ──────────────────────────────────────────────────────────

--- A window an answer can open beside. A permission request may have the cursor,
--- and nvim cannot split a float.
local function beside(tab, asked_from)
  for _, win in ipairs { vim.api.nvim_tabpage_get_win(tab), asked_from, unpack(vim.api.nvim_tabpage_list_wins(tab)) } do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) == tab and vim.api.nvim_win_get_config(win).relative == '' then
      return win
    end
  end
end

--- Opens the answer in the tab's answer window, without moving the cursor. A
--- newer question's answer stays, and this one is only named.
---@param answer { file: string, session: string }
---@param place idk.Place
---@param question string
---@param number integer
local function show(answer, place, question, number)
  local tab = place.tab
  if not vim.api.nvim_tabpage_is_valid(tab) then
    tab = vim.api.nvim_get_current_tabpage()
  end
  local buf = vim.fn.bufadd(answer.file)
  vim.fn.bufload(buf)
  vim.bo[buf].buflisted = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = 'markdown'
  vim.b[buf].idk_session = answer.session
  vim.b[buf].idk_cwd = place.cwd
  vim.keymap.set('n', 'q', '<cmd>close<CR>', { buffer = buf, desc = 'Close the answer' })

  local last = shown[tab]
  if last and vim.api.nvim_win_is_valid(last.win) and vim.api.nvim_win_get_tabpage(last.win) == tab then
    if last.number > number then
      notify(('"%s" is answered, after a newer question. To read it: :split %s'):format(question, answer.file))
      return
    end
    vim.api.nvim_win_set_buf(last.win, buf)
  else
    local right = vim.o.columns >= SIDE_BY_SIDE
    last = { win = vim.api.nvim_open_win(buf, false, {
      split = right and 'right' or 'below',
      win = beside(tab, place.win),
    }) }
  end
  shown[tab] = { win = last.win, number = number }
  vim.api.nvim_win_call(last.win, function()
    vim.cmd 'normal! gg'
    if vim.fn.exists ':Render' == 2 then
      vim.cmd 'Render'
    end
  end)
end

--- Answers a waiting permission request. The other end may be gone, and a plain
--- open would then hang nvim, hence NONBLOCK.
local function reply(fifo, text)
  local flags = vim.uv.constants.O_WRONLY + vim.uv.constants.O_NONBLOCK
  local fd = vim.uv.fs_open(fifo, flags, 0)
  if fd then
    vim.uv.fs_write(fd, text .. '\n')
    vim.uv.fs_close(fd)
  end
end

--- Two answers can each need permission: one request shows at a time.
local asking, queue = false, {}

--- Shows a permission request in a float. `y` allows it; `n`, `q`, <Esc> or
--- leaving the window refuses. Claude is waiting on this one, so unlike an
--- answer it does take focus.
local function ask(request)
  if asking then
    table.insert(queue, request)
    return
  end
  -- At "Press ENTER", or while a command is being typed, the window would open
  -- unseen, and the key that ends that would then answer it. Wait it out.
  if vim.api.nvim_get_mode().mode:find '^[cr]' then
    vim.defer_fn(function()
      ask(request)
    end, 100)
    return
  end
  asking = true
  local lines = vim.split(request.what, '\n')
  local width = 40
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(width, vim.o.columns - 6)
  local height = 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / width))
  end
  height = math.min(height, math.max(1, vim.o.lines - 8))

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.cmd.stopinsert()
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = 'minimal',
    border = 'rounded',
    title = request.outside and ' Allow this outside the sandbox? ' or ' Allow this? ',
    footer = ' y allow   n refuse ',
  })
  vim.wo[win].wrap = true

  local opened, done = vim.uv.now(), false
  local function finish(text)
    if done then
      return
    end
    done = true
    reply(request.reply, text)
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    asking = false
    local waiting = table.remove(queue, 1)
    if waiting then
      vim.schedule(function()
        ask(waiting)
      end)
    end
  end
  vim.keymap.set('n', 'y', function()
    vim.uv.update_time()
    if vim.uv.now() - opened >= M.guard then
      finish 'y'
    end
  end, { buffer = buf, nowait = true, desc = 'Allow' })
  for _, key in ipairs { 'n', 'q', '<Esc>' } do
    vim.keymap.set('n', key, function()
      finish 'n'
    end, { buffer = buf, nowait = true, desc = 'Refuse' })
  end
  vim.api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        finish 'n'
      end)
    end,
  })
end

-- ─── Asking ───────────────────────────────────────────────────────────────────

---@param question string
---@param range { [1]: integer, [2]: integer }? selected lines, 1-based, inclusive
---@param place idk.Place? where the question was asked from, if not from here
function M.run(question, range, place)
  if vim.trim(question) == '' then
    return
  end
  if vim.fn.executable 'idk' == 0 then
    notify('the idk command is not installed on this machine', vim.log.levels.ERROR)
    return
  end
  place = place or here(range)
  local prompt, cwd = M.compose(question, range, place)
  local cmd = { 'idk', '--editor' }
  if place.session then
    vim.list_extend(cmd, { '--resume', place.session })
  end

  count = count + 1
  local number = count
  local answered, unfinished, errors = false, '', {}
  local job = vim.fn.jobstart(cmd, {
    cwd = cwd,
    on_stdout = function(_, data)
      -- The first piece continues the last one; the last is an unfinished line.
      data[1] = unfinished .. data[1]
      unfinished = table.remove(data)
      for _, line in ipairs(data) do
        local ok, event = pcall(vim.json.decode, line)
        if ok and event.type == 'ask' then
          ask(event)
        elseif ok and event.type == 'answer' then
          answered = true
          local opened, err = pcall(show, event, place, question, number)
          if not opened then
            notify(('could not open the answer, %s: %s'):format(event.file, err), vim.log.levels.ERROR)
          end
        end
      end
    end,
    stderr_buffered = true,
    on_stderr = function(_, data)
      errors = data
    end,
    on_exit = function()
      if not answered then
        notify(vim.trim(table.concat(errors, '\n')), vim.log.levels.ERROR)
      end
    end,
  })
  if job <= 0 then
    notify('could not start the idk command', vim.log.levels.ERROR)
    return
  end
  vim.fn.chansend(job, prompt)
  vim.fn.chanclose(job, 'stdin')
  notify 'asking…'
end

--- Asks me for the question, then asks it.
---@param range { [1]: integer, [2]: integer }?
function M.prompt(range)
  local place = here(range)
  vim.ui.input({ prompt = place.session and 'idk, and ' or 'idk ' }, function(question)
    if question then
      M.run(question, range, place)
    end
  end)
end

function M.setup()
  vim.keymap.set('n', '<leader>a', function()
    M.prompt()
  end, { desc = 'Ask about the function or file' })
  vim.keymap.set('x', '<leader>a', function()
    local first, last = vim.fn.line 'v', vim.fn.line '.'
    -- Out of Visual mode first, or the prompt opens with the selection live.
    vim.api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
    M.prompt { math.min(first, last), math.max(first, last) }
  end, { desc = 'Ask about the selection' })
  vim.api.nvim_create_user_command('Idk', function(opts)
    local range = opts.range > 0 and { opts.line1, opts.line2 } or nil
    if opts.args == '' then
      M.prompt(range)
    else
      M.run(opts.args, range)
    end
  end, { nargs = '*', range = true, desc = 'Ask about the selection, function or file' })
end

return M
