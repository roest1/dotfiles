-- lua/external/findreplace.lua
--
-- :Find <keyword>          Find files by content, filename, or directory name
-- :FindReplace <old> <new> Replace literal text across project, with confirmation
--
-- :Find searches three ways and combines results:
--   1. File contents  — files containing the keyword (via rg)
--   2. Filenames      — files whose name matches the keyword (via fd)
--   3. Directory names — all files inside directories matching the keyword (via fd)
--
-- All results are deduplicated and loaded into the args list.

local M = {}

--- Get files whose CONTENTS match the keyword (rg -l)
local function files_by_content(keyword)
  local output = vim.fn.systemlist { 'rg', '-l', '--hidden', '--glob', '!.git', '--', keyword }
  if vim.v.shell_error ~= 0 then
    return {}
  end
  return vim.tbl_filter(function(line)
    return line ~= ''
  end, output)
end

--- Get files whose NAME matches the keyword (fd --type f)
local function files_by_name(keyword)
  if vim.fn.executable 'fd' ~= 1 then
    return {}
  end
  local output = vim.fn.systemlist { 'fd', '--type', 'f', '--hidden', '--exclude', '.git', '--', keyword }
  if vim.v.shell_error ~= 0 then
    return {}
  end
  return vim.tbl_filter(function(line)
    return line ~= ''
  end, output)
end

--- Get all files inside DIRECTORIES whose name matches the keyword
local function files_by_dir_name(keyword)
  if vim.fn.executable 'fd' ~= 1 then
    return {}
  end

  -- First find matching directories
  local dirs = vim.fn.systemlist { 'fd', '--type', 'd', '--hidden', '--exclude', '.git', '--', keyword }
  if vim.v.shell_error ~= 0 or #dirs == 0 then
    return {}
  end

  -- Then collect all files inside those directories
  local all_files = {}
  for _, dir in ipairs(dirs) do
    if dir ~= '' then
      local files = vim.fn.systemlist { 'fd', '--type', 'f', '--hidden', '--exclude', '.git', '.', dir }
      if vim.v.shell_error == 0 then
        for _, f in ipairs(files) do
          if f ~= '' then
            table.insert(all_files, f)
          end
        end
      end
    end
  end

  return all_files
end

--- Combine, deduplicate, and sort file lists
local function merge_file_lists(...)
  local seen = {}
  local result = {}

  for _, list in ipairs { ... } do
    for _, file in ipairs(list) do
      -- Normalize to absolute path for deduplication
      local abs = vim.fn.fnamemodify(file, ':p')
      if not seen[abs] then
        seen[abs] = true
        table.insert(result, file)
      end
    end
  end

  table.sort(result)
  return result
end

--- Split on whitespace. A word wrapped whole in "double" or 'single' quotes
--- keeps its spaces and loses the quotes; a quote anywhere else is literal,
--- so don't and it's need none. nil when a quote is never closed.
function M.split_quoted(s)
  local args, i, n = {}, 1, #s
  while i <= n do
    local ch = s:sub(i, i)
    if ch:match '%s' then
      i = i + 1
    elseif ch == '"' or ch == "'" then
      -- The closing quote is the first one followed by whitespace or the end.
      local close = s:find(ch .. '%f[%s%z]', i + 1)
      if not close then
        return nil
      end
      table.insert(args, s:sub(i + 1, close - 1))
      i = close + 1
    else
      local stop = (s:find('%s', i) or n + 1) - 1
      table.insert(args, s:sub(i, stop))
      i = stop + 1
    end
  end
  return args
end

--- The :s that replaces literal `find` with literal `replace`, asking at each match.
--- \V: only backslash is special, so ~ . * [ match themselves.
--- \C: ignore 'ignorecase', as rg does.
--- In the replacement, & ~ and \ are special whatever the pattern's mode.
--- e: a file with no match must not stop :argdo.
function M.substitution(find, replace)
  return string.format([[%%s/\V\C%s/%s/gce]], vim.fn.escape(find, [[/\]]), vim.fn.escape(replace, [[/\&~]]))
end

function M.setup()
  -- :Find <keyword>
  -- Searches file contents, filenames, and directory names
  vim.api.nvim_create_user_command('Find', function(opts)
    local args = vim.split(opts.args, ' ')
    if #args ~= 1 then
      vim.notify('Usage: :Find <keyword>', vim.log.levels.WARN)
      return
    end

    local keyword = args[1]

    -- Search all three sources
    local by_content = files_by_content(keyword)
    local by_name = files_by_name(keyword)
    local by_dir = files_by_dir_name(keyword)

    local files = merge_file_lists(by_content, by_name, by_dir)

    if #files == 0 then
      vim.notify('No files found for: ' .. keyword, vim.log.levels.INFO)
      return
    end

    -- Report what was found
    local parts = {}
    if #by_content > 0 then
      table.insert(parts, #by_content .. ' by content')
    end
    if #by_name > 0 then
      table.insert(parts, #by_name .. ' by filename')
    end
    if #by_dir > 0 then
      table.insert(parts, #by_dir .. ' by directory')
    end

    local escaped = vim.tbl_map(function(f)
      return vim.fn.fnameescape(f)
    end, files)

    vim.cmd('args ' .. table.concat(escaped, ' '))
    vim.notify(string.format('%d files (%s)', #files, table.concat(parts, ', ')), vim.log.levels.INFO)
  end, {
    nargs = 1,
    desc = 'Find files by content, filename, or directory name',
  })

  -- :FindReplace <find> <replace>
  -- Both are literal text, matched case-sensitively; quote one that has spaces.
  vim.api.nvim_create_user_command('FindReplace', function(opts)
    local args = M.split_quoted(opts.args)
    if not args or #args ~= 2 or args[1] == '' then
      vim.notify('Usage: :FindReplace <find> <replace>', vim.log.levels.WARN)
      return
    end

    local find, replace = unpack(args)

    -- For replacement, only search file contents (not filenames).
    -- -F: literal, so rg and :s agree on what matches.
    if vim.fn.executable 'rg' ~= 1 then
      vim.notify(':FindReplace needs rg (ripgrep)', vim.log.levels.ERROR)
      return
    end
    local rg = vim.system({ 'rg', '-l', '-F', '--hidden', '--glob', '!.git', '--', find }, { text = true }):wait()
    local files = vim.split(rg.stdout or '', '\n', { trimempty = true })
    -- rg exits 2 on any error, matches or not: an unreadable file must not hide
    -- the rest, and an rg that found nothing because it failed is not "no match".
    local rg_error = vim.split(rg.stderr or '', '\n')[1]
    if rg.code == 2 and #files == 0 then
      vim.notify('rg failed: ' .. rg_error, vim.log.levels.ERROR)
      return
    elseif rg.code == 2 then
      vim.notify('rg skipped some files: ' .. rg_error, vim.log.levels.WARN)
    elseif rg.code ~= 0 then
      files = {}
    end

    if #files == 0 then
      vim.notify('No files contain: ' .. find, vim.log.levels.INFO)
      return
    end

    -- rg lists files in whatever order its threads finish.
    table.sort(files)

    -- `| update` writes each file, so unsaved edits there would be written too.
    -- Compared by real path: a buffer opened through a file symlink (~/.bashrc)
    -- is named after the link, and :argdo still lands in it.
    local function real(path)
      return vim.uv.fs_realpath(path) or path
    end
    local modified = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[buf].modified then
        modified[real(vim.api.nvim_buf_get_name(buf))] = true
      end
    end
    local unsaved = vim.tbl_filter(function(f)
      return modified[real(vim.fn.fnamemodify(f, ':p'))]
    end, files)
    if #unsaved > 0 then
      vim.notify('Save or undo these first: ' .. table.concat(unsaved, ', '), vim.log.levels.WARN)
      return
    end

    local escaped = vim.tbl_map(function(f)
      return vim.fn.fnameescape(f)
    end, files)

    vim.cmd('args ' .. table.concat(escaped, ' '))

    vim.cmd('argdo ' .. M.substitution(find, replace) .. ' | update')
  end, {
    nargs = '*',
    desc = 'Find and replace across project using ripgrep',
  })
end

return M
