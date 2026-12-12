-- ~/.config/nvim/lua/external/wezterm.lua
--
-- Seamless <C-h/j/k/l> navigation across Neovim splits and WezTerm panes.
--
-- Two halves, paired with wezterm/wezterm.lua:
--   1. Announces IS_NVIM=true via an OSC 1337 user var while nvim holds the
--      pane (cleared on suspend/exit), so WezTerm passes <C-h/j/k/l> through
--      to nvim instead of intercepting them — even over ssh.
--   2. When <C-h/j/k/l> hits the edge of nvim's own splits (wincmd did not
--      change the current window), hands focus to the adjacent WezTerm pane
--      via `wezterm cli activate-pane-direction`.
--
-- Outside WezTerm, both halves are no-ops and <C-h/j/k/l> is plain wincmd.

local M = {}

local DIRS = {
  h = 'Left',
  j = 'Down',
  k = 'Up',
  l = 'Right',
}

-- Base64 for "true" ("dHJ1ZQ=="); empty string clears the user var.
local function set_user_var(val)
  if vim.env.TERM_PROGRAM ~= 'WezTerm' then
    return
  end
  if #vim.api.nvim_list_uis() == 0 then
    return
  end
  pcall(vim.api.nvim_ui_send, '\027]1337;SetUserVar=IS_NVIM=' .. val .. '\007')
end

-- Overridable in tests so unit tests can assert the CLI call without spawning
-- wezterm.
M._run = function(cmd)
  vim.system(cmd)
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

  local pane = vim.env.WEZTERM_PANE
  if pane and pane ~= '' then
    M._run { 'wezterm', 'cli', 'activate-pane-direction', wez_dir }
  end
end

function M.setup()
  if vim.env.TERM_PROGRAM ~= 'WezTerm' then
    return
  end

  set_user_var 'dHJ1ZQ=='

  local group = vim.api.nvim_create_augroup('external.wezterm', { clear = true })
  vim.api.nvim_create_autocmd('VimResume', {
    group = group,
    callback = function()
      set_user_var 'dHJ1ZQ=='
    end,
    desc = 'Re-announce IS_NVIM to WezTerm after resume',
  })
  vim.api.nvim_create_autocmd({ 'VimLeavePre', 'VimSuspend' }, {
    group = group,
    callback = function()
      set_user_var ''
    end,
    desc = 'Clear IS_NVIM user var in WezTerm on exit or suspend',
  })
end

return M
