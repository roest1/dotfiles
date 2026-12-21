-- Unit test for lua/external/web_formatters.lua
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/web_formatters_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; CI greps for it. No plugins and no network: the projects are
-- scratch directories with empty files where bun would have installed a tool.
--
-- What this guards: a wrong answer here is silent. The file is still formatted, only
-- by the wrong tool or the wrong version, and the project's CI is what notices.

local ok = true
local function check(name, cond)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
  end
end

local W = require 'external.web_formatters'
local ours = require('external.lsp_servers').js_bin_dir()

local root = vim.uv.fs_realpath(vim.fn.tempname():match '(.*)/')
root = vim.fs.joinpath(root, 'web_formatters_spec')
local function touch(rel)
  local path = vim.fs.joinpath(root, rel)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile({}, path)
  return path
end

--- What conform would run for a file: the formatter's name and its arguments.
local function pick(path)
  local buf = vim.fn.bufadd(path)
  local names = W.code(buf)
  return names[1], W.formatters[names[1]].args(nil, { buf = buf, dirname = vim.fs.dirname(path) }), #names
end

print 'web_formatters'

-- ── a Biome project, as a monorepo: config and packages at its root ────────
touch 'biome/biome.json'
local biome = touch 'biome/node_modules/.bin/biome'
local name, args, count = pick(touch 'biome/apps/web/src/a.ts')
check('a project with a biome.json gets Biome', name == 'biome-check')
check('and nothing after it', count == 1)
check("at the project's own version", args[1] == biome)
check('sorting imports, without lint fixes', args[2] == 'check' and vim.list_contains(args, '--linter-enabled=false'))

for _, config in ipairs { 'biome.jsonc', '.biome.json', '.biome.jsonc' } do
  touch('named-' .. config .. '/' .. config)
  check(config .. ' counts too', pick(touch('named-' .. config .. '/a.ts')) == 'biome-check')
end

-- ── a Biome project whose packages are not installed ───────────────────────
touch 'bare/biome.json'
name, args = pick(touch 'bare/a.ts')
check('without its packages, Biome still', name == 'biome-check')
check('from nvim/lsp-servers', args[1] == vim.fs.joinpath(ours, 'biome'))

-- ── a prettier project ─────────────────────────────────────────────────────
touch 'prettier/.prettierrc'
local prettier = touch 'prettier/node_modules/.bin/prettier'
name, args = pick(touch 'prettier/src/a.ts')
check('a prettier project gets prettier', name == 'prettier')
check("at the project's own version", args[1] == prettier)

-- ── neither ────────────────────────────────────────────────────────────────
name, args = pick(touch 'neither/a.ts')
check('a file in no project gets prettier', name == 'prettier')
check('from nvim/lsp-servers', args[1] == vim.fs.joinpath(ours, 'prettier'))

-- ── Markdown in a Biome project has no prettier of its own ─────────────────
check('prettier in a Biome project falls back', W.bin('prettier', vim.fs.joinpath(root, 'biome')) == vim.fs.joinpath(ours, 'prettier'))
-- ── markdown prose wraps at the reading width ──────────────────────────────
local function prettier_args(path, filetype)
  local buf = vim.fn.bufadd(path)
  vim.bo[buf].filetype = filetype
  return W.formatters.prettier.args(nil, { buf = buf, dirname = vim.fs.dirname(path) })
end
args = prettier_args(touch 'notes/a.md', 'markdown')
check('markdown wraps its prose', table.concat(args, ' '):find('--prose-wrap always --print-width ' .. W.PROSE_WIDTH, 1, true) ~= nil)
check("and a project's prettier config wins", vim.list_contains(args, 'prefer-file'))
check('and its code blocks stay as written', table.concat(args, ' '):find('--embedded-language-formatting off', 1, true) ~= nil)
check('and an .editorconfig cannot drop those flags', vim.tbl_contains(args, '--no-editorconfig'))
args = prettier_args(touch 'notes/a.yaml', 'yaml')
check('other filetypes keep their width', not vim.list_contains(args, '--print-width'))

-- ── neither may need node ──────────────────────────────────────────────────
for key, def in pairs(W.formatters) do
  check(key .. ' runs through bun', def.command == 'bun')
end
check('prettier does not use stdin, which is silent under bun', W.formatters.prettier.stdin == false)

vim.fn.delete(root, 'rf')
print(ok and 'ALL PASS' or 'FAILED')
