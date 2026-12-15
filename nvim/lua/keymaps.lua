-- lua/keymaps.lua
--
-- Core keybindings and autocommands.
-- Plugin-specific keymaps live in their own plugin files.

-- Clear search highlights and extra cursors with Escape. From nvim 0.13 `Q` places
-- a multicursor, and the default key that clears them is <C-L>, which is split
-- navigation below. Same call as that default; does nothing on 0.12. `gQ` restores.
vim.keymap.set(
  'n',
  '<Esc>',
  '<cmd>nohlsearch<Bar>call nvim_buf_clear_namespace(0, nvim_create_namespace("nvim.multicursor"), 0, -1)<CR>',
  { desc = 'Clear search highlights and extra cursors' }
)

-- End of line: L (since 0 goes to beginning)
vim.keymap.set('n', 'L', '$')
vim.keymap.set('v', 'L', '$')

-- Split navigation with Ctrl+hjkl (crosses into adjacent WezTerm panes at the edge)
local wezterm_nav = require 'external.wezterm'
vim.keymap.set('n', '<C-h>', function()
  wezterm_nav.navigate 'h'
end, { desc = 'Move focus to the left split or pane' })
vim.keymap.set('n', '<C-l>', function()
  wezterm_nav.navigate 'l'
end, { desc = 'Move focus to the right split or pane' })
vim.keymap.set('n', '<C-j>', function()
  wezterm_nav.navigate 'j'
end, { desc = 'Move focus to the lower split or pane' })
vim.keymap.set('n', '<C-k>', function()
  wezterm_nav.navigate 'k'
end, { desc = 'Move focus to the upper split or pane' })

-- Highlight yanked text briefly
vim.api.nvim_create_autocmd('TextYankPost', {
  desc = 'Highlight when yanking (copying) text',
  group = vim.api.nvim_create_augroup('kickstart-highlight-yank', { clear = true }),
  callback = function()
    -- hl_op is 0.13's name for on_yank, which 0.14 removes; 0.12 has only on_yank
    local highlight = vim.hl.hl_op or vim.hl.on_yank
    highlight()
  end,
})

-- Yank entire buffer to system clipboard
vim.api.nvim_create_user_command('YankBuffer', function()
  vim.cmd 'normal! gg"+yG'
end, { desc = 'Copy entire buffer to system clipboard (OSC52)' })

vim.cmd [[
cnoreabbrev <expr> %y ((getcmdtype() == ':' && getcmdline() ==# '%y') ? 'YankBuffer' : '%y')
]]
