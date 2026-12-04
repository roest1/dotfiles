-- The colorschemes on offer. Which one each lane uses is machine-local, read
-- from ~/.config/dotfiles/theme.conf by external/theme.lua; the repo default
-- is dracula for nvim's chrome and onedark for the file, both transparent.
return {
  add = {
    -- What a scheme that will not load falls back to, so it must always be there. Named, because the
    -- repository is called "neovim".
    { src = 'https://github.com/rose-pine/neovim', name = 'rose-pine' },
    -- Dracula: both opaque and transparent were tried and kept.
    'https://github.com/Mofiqul/dracula.nvim',
    -- Atom One Dark. `theme` kept it opaque until 2026-11-28, because One Dark's
    -- text over the rose-pine base reads badly. It is offered transparent now
    -- like the rest: a transparent lane shows whatever `shell.colors` paints,
    -- so it looks like One Dark where the shell palette is One Dark too.
    'https://github.com/navarasu/onedark.nvim',
  },
  setup = function()
    require('external.theme').setup()
  end,
}
