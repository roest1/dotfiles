-- The file browser.
--   -           open the current file's directory
--   <leader>-   the same, in a floating window
return {
  add = {
    'https://github.com/stevearc/oil.nvim',
    'https://github.com/nvim-tree/nvim-web-devicons',
  },
  setup = function()
    -- Before oil loads: it chooses where icons come from once, on the way in.
    require('external.icons').wrap_oil()
    require('oil').setup {
      -- The icon set is a pick (`theme`, external/icons.lua), and the column's
      -- options are where its spacing and its fallback folder icon are set.
      columns = require('external.icons').oil_columns(),
      view_options = {
        show_hidden = true,
      },
      -- Oil binds <C-h> (horizontal split) and <C-l> (refresh) buffer-locally
      -- by default, which shadows global <C-h/j/k/l> split/pane navigation.
      keymaps = {
        ['<C-h>'] = false,
        ['<C-l>'] = false,
      },
    }

    -- Per-file git diffstat floated at the right edge (`:OilGit` to toggle),
    -- then these stat columns. Oil's own `columns` sit beside the name; a stat
    -- column wanted at the edge goes here instead ('size', 'mtime').
    require('external.oilgit').setup { columns = { 'size' } }

    vim.keymap.set('n', '-', '<CMD>Oil<CR>', { desc = 'Open parent directory' })
    vim.keymap.set('n', '<leader>-', require('oil').toggle_float)
  end,
}
