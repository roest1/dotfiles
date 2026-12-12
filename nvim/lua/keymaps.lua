-- lua/keymaps.lua
--
-- Core keybindings and autocommands.
-- Plugin-specific keymaps live in their own plugin files.

-- Clear search highlights with Escape
vim.keymap.set('n', '<Esc>', '<cmd>nohlsearch<CR>')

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
    vim.hl.on_yank()
  end,
})

-- Yank entire buffer to system clipboard
vim.api.nvim_create_user_command('YankBuffer', function()
  vim.cmd 'normal! gg"+yG'
end, { desc = 'Copy entire buffer to system clipboard (OSC52)' })

vim.cmd [[
cnoreabbrev <expr> %y ((getcmdtype() == ':' && getcmdline() ==# '%y') ? 'YankBuffer' : '%y')
]]
