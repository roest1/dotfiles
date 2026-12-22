-- Oil's right edge
-- Floats each file's git diff (+added / -deleted lines) at the window's right
-- edge while browsing a repo in oil, mirroring the git section of the bash PS1,
-- and after it the stat columns `setup { columns = ... }` names ('size',
-- 'mtime'). Oil draws its own columns only left of the name, in the buffer's
-- text; these are virtual text, so they sit at the edge and oil never parses
-- them. Each stat column is padded to its widest entry so it lines up, and the
-- sparse diffstat goes left of it so the dense column keeps the edge.
--
-- Counts are the total change vs the last commit (`git diff HEAD`, i.e. staged
-- + unstaged combined). Untracked files show `+N` for their line count.
-- Palette matches PS1 (Ayu xterm-256: +green 150, -red 203).
--
-- `:OilGit` toggles the diffstat; the stat columns stay. See `:help :OilGit`.

local M = {}

local ns = vim.api.nvim_create_namespace 'oil_git_diffstat'
local enabled = true -- the diffstat (`:OilGit`)
local stat_columns = {} -- from setup()

-- Something to draw at all: the diffstat, or a stat column.
local function active()
  return enabled or #stat_columns > 0
end

-- Highlight groups matching the PS1 Ayu palette (xterm-256 150/203 -> hex).
-- default = true so a colorscheme/user can override; re-applied on ColorScheme.
local function set_highlights()
  vim.api.nvim_set_hl(0, 'OilGitAdded', { fg = '#afd787', ctermfg = 150, default = true })
  vim.api.nvim_set_hl(0, 'OilGitDeleted', { fg = '#ff5f5f', ctermfg = 203, default = true })
  vim.api.nvim_set_hl(0, 'OilStatColumn', { link = 'Comment', default = true })
end

-- The stat columns, formatted as oil formats its own (adapters/files.lua), so
-- moving one between oil's `columns` and here changes where it sits, not what
-- it says. A directory has no size worth showing (it is the inode's, 4.0k).
local current_year = os.date '%Y'
local formatters = {
  size = function(stat, type)
    if type == 'directory' then
      return ''
    end
    local n = stat.size
    if n >= 1e9 then
      return string.format('%.1fG', n / 1e9)
    elseif n >= 1e6 then
      return string.format('%.1fM', n / 1e6)
    elseif n >= 1e3 then
      return string.format('%.1fk', n / 1e3)
    end
    return tostring(n)
  end,
  mtime = function(stat)
    local sec = stat.mtime.sec
    return os.date(os.date('%Y', sec) == current_year and '%b %d %H:%M' or '%b %d %Y', sec)
  end,
}

-- Stat follows a link to what it names; a broken link falls back to the link.
local function stat_of(path)
  return vim.uv.fs_stat(path) or vim.uv.fs_lstat(path)
end

-- Each column's text for every entry, right-aligned within the column's
-- widest value: `rows[lnum][i]` for `stat_columns[i]`.
function M.stat_texts(dir, entries)
  local rows, widths = {}, {}
  for lnum, entry in pairs(entries) do
    local stat = stat_of(dir .. entry.name)
    local row = {}
    for i, name in ipairs(stat_columns) do
      local text = stat and formatters[name](stat, entry.type) or ''
      row[i] = text
      widths[i] = math.max(widths[i] or 0, vim.api.nvim_strwidth(text))
    end
    rows[lnum] = row
  end
  for _, row in pairs(rows) do
    for i, text in ipairs(row) do
      row[i] = string.rep(' ', widths[i] - vim.api.nvim_strwidth(text)) .. text
    end
  end
  return rows
end

-- Count lines in an untracked file (for its `+N`). Synchronous libuv reads,
-- safe in a vim.system callback. Skips empty/oversized files.
local function count_lines(path)
  local fd = vim.uv.fs_open(path, 'r', 438)
  if not fd then
    return nil
  end
  local stat = vim.uv.fs_fstat(fd)
  if not stat or stat.size == 0 or stat.size > 1024 * 1024 then
    vim.uv.fs_close(fd)
    return nil
  end
  local data = vim.uv.fs_read(fd, stat.size, 0)
  vim.uv.fs_close(fd)
  if not data then
    return nil
  end
  local n = 0
  for _ in data:gmatch '\n' do
    n = n + 1
  end
  if #data > 0 and data:sub(-1) ~= '\n' then
    n = n + 1
  end
  return n
end

-- Overlay `map` (entry name -> {added, deleted}) and the stat columns onto
-- the oil buffer for `dir`. Setting extmarks does not re-render the buffer, so
-- this can't loop OilEnter.
local function apply(bufnr, dir, map)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  if not active() then
    return
  end
  local ok, oil = pcall(require, 'oil')
  if not ok then
    return
  end
  local entries = {}
  for lnum = 1, vim.api.nvim_buf_line_count(bufnr) do
    local entry = oil.get_entry_on_line(bufnr, lnum)
    if entry and entry.name then
      entries[lnum] = entry
    end
  end
  local stats = #stat_columns > 0 and M.stat_texts(dir, entries) or {}
  for lnum, entry in pairs(entries) do
    local chunks = {}
    local info = enabled and entry.type ~= 'directory' and map[entry.name]
    if info then
      if info.added and info.added > 0 then
        chunks[#chunks + 1] = { '+' .. info.added, 'OilGitAdded' }
      end
      if info.deleted and info.deleted > 0 then
        if #chunks > 0 then
          chunks[#chunks + 1] = { ' ', 'OilGitDeleted' }
        end
        chunks[#chunks + 1] = { '-' .. info.deleted, 'OilGitDeleted' }
      end
    end
    for _, text in ipairs(stats[lnum] or {}) do
      if #chunks > 0 then
        chunks[#chunks + 1] = { '  ' }
      end
      chunks[#chunks + 1] = { text, 'OilStatColumn' }
    end
    if #chunks > 0 then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, lnum - 1, 0, {
        virt_text = chunks,
        virt_text_pos = 'right_align',
        hl_mode = 'combine',
        priority = 20,
      })
    end
  end
end

-- Fetch tracked changes (vs HEAD) and untracked files concurrently, then call
-- `on_done` with entry name -> {added, deleted}. `dir` ends in a slash.
-- `--relative` scopes output to `dir` and makes direct children path-free of '/'.
function M.counts(dir, on_done)
  local map = {}
  local pending = 2
  local function done()
    pending = pending - 1
    if pending == 0 then
      vim.schedule(function()
        on_done(map)
      end)
    end
  end

  -- Tracked changes vs HEAD (staged + unstaged combined).
  vim.system({ 'git', '-C', dir, 'diff', 'HEAD', '--numstat', '--no-renames', '--relative', '-z' }, { text = true }, function(res)
    if res.code == 0 and res.stdout then
      for _, rec in ipairs(vim.split(res.stdout, '\0', { plain = true, trimempty = true })) do
        local a, d, p = rec:match '^([%-%d]+)\t([%-%d]+)\t(.+)$'
        -- direct children only; skip binary files (numstat reports '-')
        if p and a ~= '-' and not p:find '/' then
          map[p] = { added = tonumber(a) or 0, deleted = tonumber(d) or 0 }
        end
      end
    end
    done()
  end)

  -- Untracked direct children -> +N line count.
  vim.system({ 'git', '-C', dir, 'ls-files', '--others', '--exclude-standard', '-z' }, { text = true }, function(res)
    if res.code == 0 and res.stdout then
      for _, p in ipairs(vim.split(res.stdout, '\0', { plain = true, trimempty = true })) do
        if not p:find '/' then
          local n = count_lines(dir .. p)
          if n and n > 0 then
            map[p] = { added = n }
          end
        end
      end
    end
    done()
  end)
end

-- Refresh a single oil buffer: resolve its directory, and if the diffstat is
-- on and it's a git repo, fetch the counts; then overlay. Outside a repo only
-- the stat columns are drawn. No-ops cleanly for non-file adapters.
local function refresh(bufnr)
  if not active() or not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].filetype ~= 'oil' then
    return
  end
  local ok, oil = pcall(require, 'oil')
  if not ok then
    return
  end
  local dir = oil.get_current_dir(bufnr)
  if not dir then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    return
  end
  dir = dir:gsub('/+$', '') .. '/'

  if not enabled then
    apply(bufnr, dir, {})
    return
  end
  vim.system({ 'git', '-C', dir, 'rev-parse', '--is-inside-work-tree' }, { text = true }, function(res)
    if res.code ~= 0 or vim.trim(res.stdout or '') ~= 'true' then
      vim.schedule(function()
        apply(bufnr, dir, {})
      end)
      return
    end
    M.counts(dir, function(map)
      apply(bufnr, dir, map)
    end)
  end)
end

-- Re-apply after oil re-renders. A render replaces every line
-- (`nvim_buf_set_lines(0, -1)`), which does not delete our extmarks but
-- collapses them onto a single position, so the counts disappear from the
-- display. oil announces only the *first* render (`OilEnter`); the re-render
-- after `:w`, the one its fs_event watcher fires on an external change, and the
-- deferred one a hidden buffer gets on `BufEnter` all arrive silently.
--
-- Hooking `OilActionsPost` is not enough and is why this looked intermittent:
-- it fires *before* `rerender_all_oil_buffers`, so a fast `git` landed its
-- extmarks just in time for the render to collapse them, while a slow one
-- happened to apply afterwards and survived. Watching the lines themselves is
-- the invariant — the marks are stale exactly when the buffer is rewritten.
--
-- Debounced, since a rename typed into the buffer fires on_lines per keystroke
-- and each refresh costs two git invocations. Setting extmarks does not fire
-- on_lines, so this cannot feed itself.
local pending = {}

local function schedule_refresh(bufnr)
  if not active() then
    return
  end
  local token = (pending[bufnr] or 0) + 1
  pending[bufnr] = token
  vim.defer_fn(function()
    if pending[bufnr] == token then
      pending[bufnr] = nil
      refresh(bufnr)
    end
  end, 50)
end

-- Attaches once per buffer: `vim.b` and the attachment both survive the
-- `:edit!` that oil's refresh action uses, which fires OilEnter a second time.
local function watch(bufnr)
  if vim.b[bufnr].oil_git_watching then
    return
  end
  vim.b[bufnr].oil_git_watching = true
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function(_, buf)
      schedule_refresh(buf)
    end,
    on_detach = function(_, buf)
      pending[buf] = nil
    end,
  })
end

local function each_oil_buf(fn)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].filetype == 'oil' then
      fn(bufnr)
    end
  end
end

-- `opts.columns`: the stat columns to draw at the right edge, in order, out of
-- 'size' and 'mtime'. Leave them out of oil's own `columns`, or they show twice.
function M.setup(opts)
  stat_columns = {}
  for _, name in ipairs(opts and opts.columns or {}) do
    if formatters[name] then
      stat_columns[#stat_columns + 1] = name
    else
      vim.notify('oilgit: no stat column ' .. vim.inspect(name), vim.log.levels.WARN, { title = 'oil' })
    end
  end
  set_highlights()
  local group = vim.api.nvim_create_augroup('OilGitDiffstat', { clear = true })

  vim.api.nvim_create_autocmd('ColorScheme', { group = group, callback = set_highlights })

  -- Fires once per buffer, after its first render (covers floats too). Every
  -- later render is picked up by the on_lines watch instead — including the
  -- ones after `:w` and after a create/delete/move, which change the counts.
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'OilEnter',
    callback = function(ev)
      local bufnr = ev.data and ev.data.buf
      if bufnr then
        watch(bufnr)
        refresh(bufnr)
      end
    end,
  })

  vim.api.nvim_create_user_command('OilGit', function()
    enabled = not enabled
    if active() then
      each_oil_buf(refresh)
    else
      each_oil_buf(function(bufnr)
        vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
      end)
    end
    vim.notify('oil git diffstat ' .. (enabled and 'enabled' or 'disabled'), vim.log.levels.INFO, { title = 'oil' })
  end, { desc = 'Toggle oil git diffstat overlay' })
end

return M
