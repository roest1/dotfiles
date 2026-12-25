-- Formatters, by filetype. Format on save itself is in lua/options.lua.
return {
  add = { 'https://github.com/stevearc/conform.nvim' },
  setup = function()
    local conform = require 'conform'
    local web = require 'external.web_formatters'
    conform.setup {
      formatters_by_ft = {
        -- To see what your <key> = { '...' } should be for a language, open a
        -- file and run `:set filetype?`.
        --
        -- No `cs` entry on purpose. C# formatting comes from roslyn through
        -- `lsp_format = 'fallback'` in the keymap below — the LSP already does
        -- it, so a separate formatter would be a second opinion to keep in sync.
        -- csharpier and dotnet-format were defined here and mapped to nothing,
        -- and each spawns a fresh `dotnet` process per format; .NET cold start
        -- is what made that feel slow, not the language server.
        lua = { 'stylua' },

        -- Biome in a project that has a biome.json, prettier everywhere else, each
        -- at the project's own version: external/web_formatters.lua.
        --
        -- jsonc is listed because tsconfig*.json and friends open as jsonc. Without
        -- it they fell through to jsonls via `lsp_format = 'fallback'`, which
        -- reindents to shiftwidth (4) and explodes every array onto its own line.
        typescript = web.code,
        typescriptreact = web.code,
        javascript = web.code,
        javascriptreact = web.code,
        json = web.code,
        jsonc = web.code,
        css = web.code,
        -- Only where the project has prettier: external/web_formatters.lua.
        markdown = web.markdown,
        -- Always prettier: Biome's support for these is experimental or partial.
        --
        -- `bash` and `toml` are deliberately absent: prettier has no parser for
        -- either.
        html = { 'prettier' },
        yaml = { 'prettier' },
        -- ruff_format is ruff's black-compatible formatter. This entry said
        -- `ruff` from 2026-10 to 2026-11, which conform treats as a deprecated
        -- name for ruff_fix (`ruff check --fix`): lint autofixes ran on save
        -- and nothing was ever formatted. Lint now shows as diagnostics from
        -- ruff's language server; apply a fix with gra.
        python = { 'ruff_format' },
      },
      formatters = web.formatters,
    }

    -- FORMAT-ON-SAVE IS NOT HERE. It's a BufWritePre autocmd in lua/options.lua,
    -- not conform's own `format_on_save` option — it saves and restores the
    -- cursor around the format, which that option doesn't do. Look there before
    -- concluding this config doesn't auto-format; grepping this file for
    -- `format_on_save` finds nothing and is genuinely misleading.
    --
    -- This keymap is the MANUAL trigger, and the only way to format a visual
    -- selection rather than the whole buffer. It was deleted in 1b17ef2
    -- ("remove unused keybindings", Jun 2026) and restored after the docs were
    -- found still promising it.
    --
    -- `lsp_format = 'fallback'` matches what the autocmd passes: a filetype with
    -- no entry above still gets formatted by its language server. That is where
    -- C# formatting comes from (roslyn) — keep the two in step.
    vim.keymap.set({ 'n', 'v' }, '<leader>l', function()
      conform.format {
        lsp_format = 'fallback',
        async = false,
        timeout_ms = 3000,
      }
    end, { desc = 'Format file or range (Visual mode)' })
  end,
}
