-- Which formatter a web file gets, and which copy of it runs.
--
-- The project decides both. One with a biome.json is formatted by Biome, any other
-- by prettier, and the copy in the project's own node_modules runs, so a save here
-- and the project's CI cannot disagree. The copies in nvim/lsp-servers are for a
-- file with no project around it, or a project whose packages are not installed.
--
-- Split out from plugins/formatter.lua so nvim/tests/web_formatters_spec.lua can
-- test it under `nvim --clean`.

local M = {}

local BIOME_CONFIGS = { 'biome.json', 'biome.jsonc', '.biome.json', '.biome.jsonc' }

--- The column markdown prose is wrapped at, and the widest `:Render` draws anything
--- (plugins/markdown.lua), so wrapped paragraphs and tables, headings and code blocks
--- end at the same edge, like GitHub's one column.
M.PROSE_WIDTH = 90

--- prettier's own default, `preserve`, never wraps, so a paragraph an agent wrote as
--- one line stayed one line: nvim soft-wraps that at the window's edge, past every
--- other block. `prefer-file` drops these flags where the project has a prettier
--- config, so its own wrapping wins and a save cannot fight its CI. `--no-editorconfig`
--- because prettier counts an .editorconfig as that config too and drops every flag here
--- (prettier 3.10.2). Code blocks are left as written: a snippet is often a fragment
--- whose indentation says where it goes, and prettier would reindent it as a whole file.
local MARKDOWN_ARGS = {
  '--no-editorconfig',
  '--prose-wrap',
  'always',
  '--print-width',
  tostring(M.PROSE_WIDTH),
  '--config-precedence',
  'prefer-file',
  '--embedded-language-formatting',
  'off',
}

--- The project's own copy of an npm tool, or the one in nvim/lsp-servers.
--- Walks up, so a package in a monorepo finds what its root installed.
---@param name string
---@param dir string  the directory of the file being formatted
---@return string
function M.bin(name, dir)
  local rel = vim.fs.joinpath('node_modules', '.bin', name)
  local root = vim.fs.root(dir, function(_, path)
    return vim.uv.fs_stat(vim.fs.joinpath(path, rel)) ~= nil
  end)
  return vim.fs.joinpath(root or vim.fs.dirname(require('external.lsp_servers').modules_dir()), rel)
end

--- For the filetypes Biome formats. A conform `formatters_by_ft` function.
---@param bufnr integer
---@return string[]
function M.code(bufnr)
  return vim.fs.root(bufnr, BIOME_CONFIGS) and { 'biome-check' } or { 'prettier' }
end

--- Overrides for conform's own definitions, which supply the rest (Biome's `cwd`,
--- for one, is the directory of the biome.json).
---
--- Both run as `bun <path>`: the bins npm publishes start with `#!/usr/bin/env node`,
--- and this setup does not need node.
M.formatters = {
  -- `check`, not `format`, because only `check` sorts imports. Lint fixes are off: a
  -- save must not rewrite code that is half typed. A file the project's biome.json
  -- leaves out comes back unchanged.
  ['biome-check'] = {
    command = 'bun',
    args = function(_, ctx)
      return { M.bin('biome', ctx.dirname), 'check', '--write', '--linter-enabled=false', '--stdin-file-path', '$FILENAME' }
    end,
  },

  -- NOT stdin, and this is load-bearing. prettier's --stdin-filepath exits 0 and
  -- writes NOTHING under bun, while working correctly under node, which would look
  -- like "formatting silently does nothing". --write on conform's temp file works.
  prettier = {
    command = 'bun',
    args = function(_, ctx)
      local args = { M.bin('prettier', ctx.dirname), '--write', '$FILENAME' }
      if vim.bo[ctx.buf].filetype == 'markdown' then
        vim.list_extend(args, MARKDOWN_ARGS)
      end
      return args
    end,
    stdin = false,
  },
}

return M
