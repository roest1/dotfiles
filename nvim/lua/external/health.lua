-- :checkhealth integration
--
-- Checks:
--   1. Neovim version (0.12+, see below)
--   2. External tools — the list lives in external/reqs.lua

local check_version = function()
  local verstr = tostring(vim.version())
  if not vim.version.ge then
    vim.health.error(string.format("Neovim out of date: '%s'. Upgrade to latest stable or nightly", verstr))
    return
  end

  -- 0.12, matching the floor enforced by nvim/deps.sh. Set by roslyn.nvim,
  -- which refuses to load below it; the config's own code only needs 0.10.
  if vim.version.ge(vim.version(), '0.12') then
    vim.health.ok(string.format("Neovim version is: '%s'", verstr))
  else
    vim.health.error(string.format("Neovim out of date: '%s'. Upgrade to latest stable or nightly", verstr))
  end
end

local external_reqs = require 'external.reqs'

local check_external_reqs = function()
  for _, exe in ipairs(external_reqs) do
    local is_executable = vim.fn.executable(exe) == 1
    if is_executable then
      vim.health.ok(string.format("Found: '%s'", exe))
    else
      vim.health.warn(string.format("Missing: '%s' — run `make install nvim` in the dotfiles clone, or install it by hand", exe))
    end
  end
end

local function check_tools(title, tools)
  vim.health.start(title)
  for _, tool in ipairs(tools) do
    local found = vim.fn.executable(tool.name) == 1
    if found then
      vim.health.ok(string.format("Found: '%s' (%s)", tool.name, tool.desc))
    elseif tool.required then
      vim.health.warn(string.format("Missing: '%s' (%s)", tool.name, tool.desc))
    else
      vim.health.info(string.format("Optional: '%s' not found (%s)", tool.name, tool.desc))
    end
  end
end

return {
  check = function()
    vim.health.start 'nvim config'

    vim.health.info [[Fix only warnings for tools you actually use.
  Run `make install nvim` in the dotfiles clone to install everything at once.]]

    local uv = vim.uv or vim.loop
    vim.health.info('System: ' .. vim.inspect(uv.os_uname()))

    check_version()
    check_external_reqs()

    -- prettierd, prettier and eslint_d used to be listed here. They were npm
    -- globals, they left with node, and nothing installs them now — so checking
    -- for them only produced warnings about tools this repo deliberately
    -- removed. Anything added back must be installed by something first.
    check_tools('Formatters (conform.nvim)', {
      { name = 'stylua', desc = 'Lua formatter', required = true },
      { name = 'ruff', desc = 'Python formatter + linter', required = true },
    })

    -- prettier and biome can't go in the list above: they are not on PATH and never
    -- will be. They're npm packages run as `bun <path>`, so the meaningful check is
    -- whether bun installed them, not whether the shell can find them. A project's
    -- own copy runs before these (external/web_formatters.lua).
    for name, what in pairs { prettier = 'web files, YAML', biome = 'web files in a project with a biome.json' } do
      if vim.uv.fs_stat(vim.fs.joinpath(require('external.lsp_servers').js_bin_dir(), name)) then
        vim.health.ok(("Found: '%s' (%s, run via bun)"):format(name, what))
      else
        vim.health.warn(("Missing: '%s' — run: bun install --cwd nvim/lsp-servers"):format(name))
      end
    end

    -- plugins/lsp.lua leaves a server off when its binary is missing, so this
    -- is the one place a missing server is named.
    vim.health.start 'Language servers'
    local servers = vim.tbl_keys(require('external.lsp_servers').build())
    table.sort(servers)
    for _, name in ipairs(servers) do
      local cmd = vim.lsp.config[name].cmd
      local bin = type(cmd) == 'table' and cmd[1] or nil
      if not bin or vim.fn.executable(bin) == 1 then
        vim.health.ok(name)
      else
        vim.health.warn(('%s is off: `%s` is not installed (make install nvim)'):format(name, bin))
      end
    end

    check_tools('Productivity (bash_productivity)', {
      { name = 'zoxide', desc = 'Smart cd', required = false },
      { name = 'fzf', desc = 'Fuzzy finder', required = false },
      { name = 'bat', desc = 'Better cat', required = false },
      { name = 'eza', desc = 'Better ls', required = false },
    })

    -- Clipboard image paste (:PasteImage) — backend is platform-specific, so
    -- only check the tool relevant to the current environment.
    local paste_title = 'Clipboard image paste (:PasteImage)'
    if vim.env.WAYLAND_DISPLAY then
      check_tools(paste_title, { { name = 'wl-paste', desc = 'Wayland clipboard → PNG (wl-clipboard)', required = false } })
    elseif vim.env.DISPLAY then
      check_tools(paste_title, { { name = 'xclip', desc = 'X11 clipboard → PNG', required = false } })
    else
      vim.health.start(paste_title)
      vim.health.info 'No GUI clipboard detected (headless/SSH) — :PasteImage needs a desktop session'
    end
  end,
}
