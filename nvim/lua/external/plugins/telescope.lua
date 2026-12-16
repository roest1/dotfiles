-- Fuzzy finder: <leader>sf (files) and <leader>sg (text in files).
--
-- Three defaults differ from stock telescope, each because the stock one
-- returned nothing without saying why:
--
--   * Grep is PLAIN TEXT. Stock live_grep reads the prompt as a regex, so
--     `setup(` is a syntax error (an empty list) and `[nvim]` is a character
--     class (every line with an n, v, i or m). <C-e> in the picker switches to
--     regex and back, keeping what you typed. The prompt title says which.
--   * Hidden files are searched, .git/ is not. Half of a dotfiles repo starts
--     with a dot.
--   * The search starts where you are looking, not at wherever nvim was
--     launched. In oil it is the directory oil shows, exactly (`-` first to
--     widen it). In a file it is the repo holding the file, or the file's
--     directory outside a repo. The prompt title shows it.

-- rg does both jobs so there is one set of rules for what is visible.
local VISIBLE = { '--hidden', '--glob', '!**/.git/*' }

local function search_root()
  local ok, oil = pcall(require, 'oil')
  local oil_dir = ok and oil.get_current_dir()
  if oil_dir then
    return oil_dir
  end
  local dir = vim.uv.cwd()
  local name = vim.api.nvim_buf_get_name(0)
  if vim.bo.buftype == '' and name ~= '' then
    dir = vim.fs.dirname(name)
  end
  return vim.fs.root(dir, '.git') or dir
end

local function title(what, root)
  return ('%s in %s'):format(what, vim.fn.fnamemodify(root, ':~'))
end

local function find_files()
  local root = search_root()
  require('telescope.builtin').find_files {
    cwd = root,
    prompt_title = title('Files', root),
    find_command = vim.list_extend({ 'rg', '--files', '--color', 'never' }, VISIBLE),
  }
end

local function grep(opts)
  opts = opts or {}
  local root = opts.root or search_root()
  local regex = opts.regex or false
  require('telescope.builtin').live_grep {
    cwd = root,
    default_text = opts.text,
    prompt_title = title(regex and 'Grep REGEX (<C-e>: plain text)' or 'Grep plain text (<C-e>: regex)', root),
    additional_args = regex and {} or { '--fixed-strings' },
    attach_mappings = function(prompt_bufnr, map)
      map({ 'i', 'n' }, '<C-e>', function()
        local text = require('telescope.actions.state').get_current_line()
        require('telescope.actions').close(prompt_bufnr)
        vim.schedule(function()
          grep { root = root, regex = not regex, text = text }
        end)
      end)
      return true
    end,
  }
end

return {
  add = {
    'https://github.com/nvim-telescope/telescope.nvim',
    'https://github.com/nvim-lua/plenary.nvim',
    'https://github.com/nvim-telescope/telescope-fzf-native.nvim',
    'https://github.com/nvim-telescope/telescope-ui-select.nvim',
    'https://github.com/nvim-tree/nvim-web-devicons',
  },
  build = {
    -- The fzf sorter is C. Without the compiled library telescope falls back
    -- to its Lua sorter (the pcall below), slower but working.
    ['telescope-fzf-native.nvim'] = function(data)
      if vim.fn.executable 'make' == 1 then
        vim.system({ 'make' }, { cwd = data.path }):wait()
      end
    end,
  },
  setup = function()
    -- plenary (end of life) and telescope-ui-select (no commits since 2023) still call
    -- vim.F.if_nil, which 0.13 deprecates and 0.15 removes. vim.nonnil is the same
    -- function renamed. Drop this when neither plugin is loaded any more.
    if vim.nonnil then
      vim.F = vim.F or {}
      vim.F.if_nil = vim.nonnil
    end

    local telescope = require 'telescope'
    local vimgrep = vim.list_extend(vim.deepcopy(require('telescope.config').values.vimgrep_arguments), VISIBLE)
    telescope.setup {
      defaults = { vimgrep_arguments = vimgrep },
      extensions = {
        ['ui-select'] = { require('telescope.themes').get_dropdown() },
      },
    }
    pcall(telescope.load_extension, 'fzf')
    pcall(telescope.load_extension, 'ui-select')

    vim.keymap.set('n', '<leader>sf', find_files, { desc = '[S]earch [F]iles' })
    vim.keymap.set('n', '<leader>sg', grep, { desc = '[S]earch by [G]rep (plain text)' })
  end,
}
