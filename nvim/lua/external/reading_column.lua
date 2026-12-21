-- Reading column: how a buffer is held to a reading width in a window wider
-- than that, the way GitHub holds a README to one column in the middle.
--
-- nvim wraps a line at the window's edge and nowhere else: no option sets a
-- wrap column narrower than the window. So in a wide terminal a paragraph
-- written as one long line ran the whole width, while scaled_markdown's
-- max_width held tables, headings and code blocks to 90 columns. The only way
-- to wrap at a column is to make the window that wide. This puts an empty
-- window on each side of it, sized so the text is centered.
--
-- A window gets the column while it spans the screen's width. Beside a
-- vertical split there is no room to spare, so the column steps aside, and it
-- comes back when the split closes. A horizontal split (help, a quickfix
-- list) leaves the width alone and keeps it.
--
-- Rejected:
-- - Hard-wrapping the file on save (prettier's proseWrap): it changes what is
--   stored to fix how it reads, and does nothing for a file never saved here,
--   such as someone else's or a read-only clone.
-- - A plugin (no-neck-pain.nvim): its commands, scratch pads and integrations
--   are each more code to review on every update, for the hundred lines here.

local M = {}

--- Text width wanted per buffer, in columns. A buffer not listed has no column.
---@type table<integer, integer>
local widths = {}

--- Per window that has a column: its two side windows and the buffer it showed.
---@type table<integer, { left: integer, right: integer, buf: integer }>
local columns = {}

--- Side window -> the window it pads.
---@type table<integer, integer>
local pad_of = {}

local function valid(win)
  return win and vim.api.nvim_win_is_valid(win)
end

local function floating(win)
  return vim.api.nvim_win_get_config(win).relative ~= ''
end

--- The windows in `win`'s tab that are neither side windows nor floating.
local function real_windows(win)
  local found = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
    if not pad_of[w] and not floating(w) then
      table.insert(found, w)
    end
  end
  return found
end

local function close_pads(win)
  local column = columns[win]
  if not column then
    return
  end
  columns[win] = nil
  for _, pad in ipairs { column.left, column.right } do
    pad_of[pad] = nil
    if valid(pad) then
      pcall(vim.api.nvim_win_close, pad, true)
    end
  end
  if valid(win) then
    -- Back to the separator every other window has.
    vim.api.nvim_win_call(win, function()
      vim.cmd 'setlocal fillchars<'
    end)
  end
end

local function open_pad(win, side, width)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  local pad = vim.api.nvim_open_win(buf, false, { split = side, win = win, width = width })
  local wo = vim.wo[pad][0]
  wo.number, wo.relativenumber, wo.cursorline, wo.list = false, false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.colorcolumn = 'no', '0', '', ''
  wo.winfixwidth, wo.winfixbuf = true, true
  -- Blank: no ~ past the end, no separator line, and the status line drawn
  -- in the page's colors, so only the text's own window shows one.
  wo.fillchars = 'eob: ,vert: '
  wo.statusline = ' '
  wo.winhighlight = 'StatusLine:Normal,StatusLineNC:Normal'
  pad_of[pad] = win
  return pad
end

--- Give `win` its column, resize it, or take it away, as its buffer and the
--- layout now call for.
local function sync(win)
  if not valid(win) or pad_of[win] or floating(win) then
    return
  end
  local width = widths[vim.api.nvim_win_get_buf(win)]
  local column = columns[win]
  -- :only, or anything else that closed a side window, takes the column apart.
  if column and not (valid(column.left) and valid(column.right)) then
    close_pads(win)
    column = nil
  end
  if not width then
    close_pads(win)
    return
  end
  local span = vim.api.nvim_win_get_width(win)
  if column then
    span = span + vim.api.nvim_win_get_width(column.left) + vim.api.nvim_win_get_width(column.right) + 2
  end
  -- Center the text, not the window: the gutter (line numbers, signs) is on
  -- the left, so the left side window is that much narrower. The 2 is the
  -- separator column beside each side window.
  local textoff = vim.fn.getwininfo(win)[1].textoff
  local right = math.floor((span - width - 2) / 2)
  local left = span - width - 2 - right - textoff
  if span < vim.o.columns or left < 1 or right < 1 then
    close_pads(win)
    return
  end
  if not column then
    column = { left = open_pad(win, 'left', left), right = open_pad(win, 'right', right) }
    columns[win] = column
    -- No separator line on the right either: that column belongs to `win`.
    local fillchars = vim.o.fillchars == '' and 'vert: ' or vim.o.fillchars .. ',vert: '
    vim.api.nvim_set_option_value('fillchars', fillchars, { scope = 'local', win = win })
  end
  column.buf = vim.api.nvim_win_get_buf(win)
  vim.api.nvim_win_set_width(column.left, left)
  vim.api.nvim_win_set_width(column.right, right)
end

--- Side windows whose window is gone. In the last tab, with nothing else
--- left, one of them takes the buffer back instead: nvim cannot close its
--- last window, and showing nothing would be worse than not closing.
local function drop_orphans()
  for win, column in pairs(columns) do
    if not valid(win) then
      local left, right = column.left, column.right
      columns[win], pad_of[left], pad_of[right] = nil, nil, nil
      for _, pad in ipairs { right, left } do
        if valid(pad) and not pcall(vim.api.nvim_win_close, pad, true) then
          vim.wo[pad][0].winfixbuf = false
          vim.api.nvim_win_set_buf(pad, vim.api.nvim_buf_is_valid(column.buf) and column.buf or vim.api.nvim_create_buf(true, false))
          vim.api.nvim_win_call(pad, function()
            vim.cmd 'setlocal number< relativenumber< cursorline< list< signcolumn< foldcolumn< statuscolumn< colorcolumn< winfixwidth< fillchars< statusline< winhighlight<'
          end)
        end
      end
    end
  end
end

local busy, pending = false, false

--- Every window in the current tab, once, after the event that asked has
--- finished. Resizing fires the events this listens to, hence `busy`.
local function sync_all()
  if pending then
    return
  end
  pending = true
  vim.schedule(function()
    pending = false
    if busy then
      return
    end
    busy = true
    pcall(drop_orphans)
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      pcall(sync, win)
    end
    busy = false
  end)
end

--- Hold `buf` to `width` text columns in every window that shows it, or with
--- `width` nil, let it have the whole window again.
---@param buf integer
---@param width integer?
function M.set(buf, width)
  widths[buf] = width
  sync_all()
end

---@param buf integer
---@return integer? width
function M.get(buf)
  return widths[buf]
end

function M.setup()
  local group = vim.api.nvim_create_augroup('reading_column', { clear = true })
  vim.api.nvim_create_autocmd({ 'BufWinEnter', 'WinNew', 'WinClosed', 'WinResized', 'VimResized', 'TabEnter' }, {
    group = group,
    callback = sync_all,
  })
  vim.api.nvim_create_autocmd({ 'BufWipeout', 'BufUnload' }, {
    group = group,
    callback = function(event)
      widths[event.buf] = nil
    end,
  })
  -- A side window holds nothing to read or edit: a click or <C-w>h into it
  -- lands back in the text. `focusable = false` does not stop that for a
  -- split, only for a float (nvim 0.13).
  vim.api.nvim_create_autocmd('WinEnter', {
    group = group,
    callback = function()
      local win = pad_of[vim.api.nvim_get_current_win()]
      if valid(win) then
        vim.schedule(function()
          if valid(win) then
            vim.api.nvim_set_current_win(win)
          end
        end)
      end
    end,
  })
  -- :q in the last window with a column would close only it and leave the two
  -- side windows on screen. So they go first. If the quit then fails (a
  -- change not written), nvim is still running and the column comes back.
  vim.api.nvim_create_autocmd('QuitPre', {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if columns[win] and #real_windows(win) == 1 then
        close_pads(win)
        sync_all()
      end
    end,
  })
end

return M
