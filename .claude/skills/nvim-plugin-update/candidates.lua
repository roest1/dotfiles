-- Which nvim plugins have an update that has cleared the cooldown.
--
--   nvim -l candidates.lua <nvim-pack-lock.json> <cache dir> [cooldown days]
--
-- For each plugin in the lockfile: a bare clone of its source (blobs fetched on
-- demand) in <cache dir>, the newest commit on its default branch that is at
-- least [cooldown days] old (default 7, the repo's cooldown everywhere else),
-- and how that compares with the pinned commit. Prints one JSON object per
-- plugin. Reads the network; writes only <cache dir>. Changes nothing in the
-- repo: deciding and editing the lockfile is the agent's job.
--
-- status:
--   current    the pin is the newest commit old enough
--   update     newer commits old enough exist; `to` is the newest of them
--   cooling    newer commits exist, none old enough yet
--   rewritten  the pin is not an ancestor of the branch: history was rewritten
--              or the pin was never on it. Never update these unattended
--   error      the fetch or a git call failed; see `error`

local lockfile, cache, days = arg[1], arg[2], tonumber(arg[3] or '7')
assert(lockfile and cache, 'usage: nvim -l candidates.lua <lockfile> <cache dir> [days]')
local lock = vim.json.decode(table.concat(vim.fn.readfile(lockfile), '\n'))

-- Plugins that do not wait out the cooldown, with who decided and why. The
-- diff is still read in full; only the wait is waived.
--   scaled_markdown.nvim  the user, 2026-12-03. Young (Oct 2026), its fixes
--                         land daily, and :Render was built on a same-day
--                         commit. A week-old pin would always lag them.
local COOLDOWN_DAYS = {
  ['scaled_markdown.nvim'] = 0,
}
vim.fn.mkdir(cache, 'p')

local function git(dir, ...)
  local r = vim.system({ 'git', '-C', dir, ... }, { text = true }):wait()
  if r.code ~= 0 then
    return nil, vim.trim(r.stderr or '')
  end
  return vim.trim(r.stdout)
end

local function count(dir, range)
  return tonumber(git(dir, 'rev-list', '--count', range) or '0')
end

for name, p in vim.spairs(lock.plugins) do
  local out = { name = name, src = p.src, from = p.rev, cooldown = COOLDOWN_DAYS[name] or days }
  local cutoff = os.time() - out.cooldown * 86400
  local dir = cache .. '/' .. name .. '.git'
  local ok, err
  if vim.fn.isdirectory(dir) == 0 then
    local r = vim.system({ 'git', 'clone', '--quiet', '--bare', '--filter=blob:none', p.src, dir }, { text = true }):wait()
    ok, err = r.code == 0, vim.trim(r.stderr or '')
  else
    ok, err = git(dir, 'fetch', '--quiet', '--prune', 'origin', '+refs/heads/*:refs/heads/*')
  end
  local branch = ok and git(dir, 'symbolic-ref', '--short', 'HEAD')
  if not branch then
    out.status, out.error = 'error', err or 'no default branch'
  else
    out.branch = branch
    out.head = git(dir, 'rev-parse', branch)
    out.to = git(dir, 'rev-list', '-1', '--before=' .. cutoff, branch)
    local pinned_on_branch = git(dir, 'merge-base', '--is-ancestor', p.rev, branch) ~= nil
    if not pinned_on_branch then
      out.status = 'rewritten'
    elseif out.head == p.rev or out.to == p.rev or not out.to or git(dir, 'merge-base', '--is-ancestor', out.to, p.rev) ~= nil then
      out.status = out.head == p.rev and 'current' or 'cooling'
      out.to = nil
    else
      out.status = 'update'
      out.commits = count(dir, p.rev .. '..' .. out.to)
    end
    out.waiting = count(dir, (out.to or p.rev) .. '..' .. branch)
  end
  io.write(vim.json.encode(out), '\n')
end
