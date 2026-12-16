-- Unit test: sync() points a plugin's clone at the list's `src` before it updates.
--
--   nvim --clean --headless --cmd "set runtimepath+=$PWD/nvim" \
--        -c "luafile nvim/tests/plugins_sync_spec.lua" -c "qa!"
--
-- Prints "ALL PASS"; `make test` greps for it. vim.pack is a stub and the clone
-- is an empty repository in a temp folder, so nothing is fetched.
--
-- What this guards: on 2026-12-14 a plugin moved from a fork to its upstream and
-- the fork was deleted. The lockfile and the list agreed, so vim.pack left the
-- clone's remote alone, and the pinned commit was not in what it fetched from.

local ok = true
local function check(name, cond)
  print((cond and '  pass  ' or '  FAIL  ') .. name)
  if not cond then
    ok = false
  end
end

local function git(dir, ...)
  return vim.trim(vim.system({ 'git', '-C', dir, ... }, { text = true }):wait().stdout or '')
end

print 'plugins: sync'

local upstream = 'https://invalid.example/upstream'
local moved, same = vim.fn.tempname(), vim.fn.tempname()
for dir, url in pairs { [moved] = 'https://invalid.example/fork', [same] = upstream } do
  vim.fn.mkdir(dir, 'p')
  git(dir, 'init', '-q')
  git(dir, 'remote', 'add', 'origin', url)
end

local url_at_update, opts_at_update
vim.pack.get = function()
  return {
    { path = moved, active = true, spec = { name = 'moved', src = upstream } },
    { path = same, active = true, spec = { name = 'same', src = upstream } },
    { path = moved .. '-absent', active = true, spec = { name = 'absent', src = upstream } },
  }
end
vim.pack.update = function(_, opts)
  url_at_update, opts_at_update = git(moved, 'config', '--get', 'remote.origin.url'), opts
end

local ran, err = pcall(require('external.plugins').sync)
check('a plugin missing from disk does not stop it' .. (ran and '' or ': ' .. tostring(err)), ran)
check('a moved plugin fetches from its new source', url_at_update == upstream)
check('an unmoved one is left alone', git(same, 'config', '--get', 'remote.origin.url') == upstream)
check('it syncs to the lockfile, not to something newer', (opts_at_update or {}).target == 'lockfile')

print ''
print(ok and 'ALL PASS' or 'FAILURES')
