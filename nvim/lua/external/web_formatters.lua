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

--- The project's own copy of an npm tool, nil when it has none installed.
--- Walks up, so a package in a monorepo finds what its root installed.
---@param name string
---@param dir string  the directory of the file being formatted
---@return string?
local function own(name, dir)
  local rel = vim.fs.joinpath('node_modules', '.bin', name)
  local root = vim.fs.root(dir, function(_, path)
    return vim.uv.fs_stat(vim.fs.joinpath(path, rel)) ~= nil
  end)
  return root and vim.fs.joinpath(root, rel)
end

--- The project's own copy of an npm tool, or the one in nvim/lsp-servers.
---@param name string
---@param dir string  the directory of the file being formatted
---@return string
function M.bin(name, dir)
  return own(name, dir) or vim.fs.joinpath(require('external.lsp_servers').js_bin_dir(), name)
end

--- For the filetypes Biome formats. A conform `formatters_by_ft` function.
---@param bufnr integer
---@return string[]
function M.code(bufnr)
  return vim.fs.root(bufnr, BIOME_CONFIGS) and { 'biome-check' } or { 'prettier' }
end

--- For Markdown: prettier where the project installed it, so a save agrees with its
--- CI, and nothing anywhere else. Prettier pads every table cell to the widest in its
--- column, so one long cell makes the source unreadable and the diff the whole table.
--- It has no option for that alone: `proseWrap: never` leaves a wide table be, and
--- also joins every hard-wrapped paragraph into one line.
---@param bufnr integer
---@return string[]
function M.markdown(bufnr)
  return own('prettier', vim.fs.dirname(vim.api.nvim_buf_get_name(bufnr))) and { 'prettier' } or {}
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
      return { M.bin('prettier', ctx.dirname), '--write', '$FILENAME' }
    end,
    stdin = false,
  },
}

return M
