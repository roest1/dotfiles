-- ~/.config/nvim/lua/external/wezterm.lua
--
-- Seamless <C-h/j/k/l> navigation across Neovim splits and WezTerm panes.
--
-- Two halves, paired with wezterm/wezterm.lua:
--   1. Announces IS_NVIM=true via an OSC 1337 user var while nvim holds the
--      pane (cleared on suspend/exit), so WezTerm passes <C-h/j/k/l> through
--      to nvim instead of intercepting them — even over ssh.
--   2. When <C-h/j/k/l> hits the edge of nvim's own splits (wincmd did not
--      change the current window), asks WezTerm to focus the adjacent pane, by
--      setting a second user var, NVIM_NAV, to the direction.
--
-- It also reports nvim's folder when `:cd` changes it (OSC 7, what the shell sends
-- at every prompt), because a new pane opens in the folder last reported. The shell
-- reports its own again once nvim is gone.
--
-- All of it travels as escape sequences in nvim's own output, so it works wherever
-- nvim runs. `wezterm cli` did the second half until 2026-12-15 and cannot: over
-- ssh there is no WEZTERM_PANE and no socket to the terminal, while half 1 still
-- claimed the keys (ssh forwards TERM_PROGRAM here), so focus was stuck in nvim.
--
-- Outside WezTerm, all of it is a no-op and <C-h/j/k/l> is plain wincmd.

local M = {}

local DIRS = {
  h = 'Left',
  j = 'Down',
  k = 'Up',
  l = 'Right',
}

-- Overridable in tests, which have no terminal to send to.
M._send = function(seq)
  if #vim.api.nvim_list_uis() == 0 then
    return
  end
  pcall(vim.api.nvim_ui_send, seq)
end

-- WezTerm takes the value in base64; an empty string clears the variable.
local function set_user_var(name, val)
  if vim.env.TERM_PROGRAM ~= 'WezTerm' then
    return
  end
  M._send(('\027]1337;SetUserVar=%s=%s\007'):format(name, vim.base64.encode(val)))
end

local function report_cwd()
  local path = vim.uri_from_fname(vim.fn.getcwd()):gsub('^file://', '')
  M._send(('\027]7;file://%s%s\027\\'):format(vim.uv.os_gethostname(), path))
end

function M.navigate(dir)
  local wez_dir = DIRS[dir]
  if not wez_dir then
    return
  end

  local before = vim.api.nvim_get_current_win()
  vim.cmd.wincmd(dir)
  if vim.api.nvim_get_current_win() ~= before then
    return
  end

  -- Do not leap out of a floating window (oil float, hover, etc.) into another
  -- terminal pane.
  if vim.api.nvim_win_get_config(before).relative ~= '' then
    return
  end

  set_user_var('NVIM_NAV', wez_dir)
end

function M.setup()
  if vim.env.TERM_PROGRAM ~= 'WezTerm' then
    return
  end

  set_user_var('IS_NVIM', 'true')

  local group = vim.api.nvim_create_augroup('external.wezterm', { clear = true })
  vim.api.nvim_create_autocmd('VimResume', {
    group = group,
    callback = function()
      set_user_var('IS_NVIM', 'true')
      report_cwd()
    end,
    desc = 'Re-announce IS_NVIM and the folder to WezTerm after resume',
  })
  vim.api.nvim_create_autocmd('DirChanged', {
    group = group,
    callback = report_cwd,
    desc = 'Tell WezTerm the folder, for the next pane',
  })
  vim.api.nvim_create_autocmd({ 'VimLeavePre', 'VimSuspend' }, {
    group = group,
    callback = function()
      set_user_var('IS_NVIM', '')
    end,
    desc = 'Clear IS_NVIM user var in WezTerm on exit or suspend',
  })
end

return M
