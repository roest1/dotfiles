-- Markdown reader mode: :Render toggles it for the current buffer.
--
-- scaled_markdown.nvim draws headings as images, so they come out at
-- GitHub's sizes, and renders the rest (lists, tables, code blocks, alerts) in
-- place with extmarks and conceal. The cursor's line stays rendered in normal
-- mode; insert mode shows its source.
--
-- Why this plugin and not md-render.nvim: in WezTerm, md-render cannot scale
-- headings. Its OSC 66 text sizing only runs on Kitty (WezTerm drops the
-- sequence and its text). scaled_markdown draws headings as pictures, in
-- sixel or with kitty Unicode placeholders (graphics_protocol below). It draws
-- local images as pictures the same way, plays GIFs and local videos, and
-- draws display math and Mermaid blocks as pictures.
--
-- The look is GitHub's (GFM, dark theme): its heading scale, its font, no
-- icons or pills on headings, its bullets, its alert icons and colors.
-- Foreground colors are GitHub's own. Backgrounds (inline code, table stripes)
-- are left to the plugin, which blends them from the colorscheme: GitHub's are
-- translucent over its own page color, and a fixed hex cannot be that over a
-- transparent terminal.
--
-- What GitHub does that this cannot: the rule under # and ## headings, code
-- blocks without a border or language label, and remote images. Only a local
-- file is drawn; a URL keeps its icon and alt text, and so do several images
-- on one line (badges).
--
-- enabled = false: nothing renders on open; :Render is the only switch.

-- GitHub's dark-theme colors (Primer).
local gh = {
  fg = '#f0f6fc', -- fgColor-default
  muted = '#9198a1', -- fgColor-muted
  border = '#3d444d', -- borderColor-default
  accent = '#4493f8', -- links, NOTE
  success = '#3fb950', -- TIP
  done = '#ab7df8', -- IMPORTANT
  attention = '#d29922', -- WARNING
  danger = '#f85149', -- CAUTION
}

-- The widest the rendering gets, in columns.
local READING_WIDTH = 90

-- Octicons, the icon set GitHub draws its alerts with, from the Nerd Font.
-- mermaid-cli, from the tree `make install wezterm` installs (deps.conf). The
-- path goes through the ~/.config/nvim symlink into the dotfiles clone, like
-- lsp_servers.lua's. A machine that never installed it has no file here, and
-- the plugin then leaves a Mermaid block as a code block.
local mmdc = vim.fs.joinpath(vim.fn.stdpath 'config', 'diagrams', 'node_modules', '.bin', 'mmdc')

local oct = {
  info = '\u{f449} ',
  light_bulb = '\u{f400} ',
  report = '\u{f50a} ',
  alert = '\u{f421} ',
  stop = '\u{f46e} ',
  image = '\u{f4e5} ',
}

-- Kitty Unicode placeholders where the terminal draws them, else the plugin's
-- own choice, which is sixel in WezTerm. Placeholders put each picture in the
-- text, in full color: sixel is a 256-color palette, so a gradient shows dither
-- bands, and the plugin's docs/terminals.md lists what sixel cannot do while
-- the screen moves.
--
-- Upstream WezTerm does not draw placeholders: wezterm#7924 adds them and was
-- still open on 2026-12-21. The fork's COPR (roest1/wezterm-daily, which
-- wezterm/deps.sh installs on Fedora) carries it from its 2026-12-21 build, so
-- both are checked: the terminal's build date, and the package's vendor. A
-- terminal reached through tmux or SSH does not pass TERM_PROGRAM on, and gets
-- the plugin's choice. Remove this once the plugin picks placeholders for
-- WezTerm itself.
local function graphics_protocol()
  if vim.env.TERM_PROGRAM ~= 'WezTerm' or (vim.env.TERM_PROGRAM_VERSION or '') < '20261221' then
    return 'auto'
  end
  local vendor = vim.fn.system { 'rpm', '-q', '--qf', '%{VENDOR}', 'wezterm-gui' }
  return vendor:find('user roest1', 1, true) and 'kitty_placeholder' or 'auto'
end

return {
  -- ETieppo's master holds everything the fork's daily branch had: pictures,
  -- video, math, Mermaid (#12), headings without their markdown syntax (#15),
  -- link_color (#16) and <CR> on a link (#17). github-tui fetches the same repo.
  add = {
    {
      src = 'https://github.com/ETieppo/scaled_markdown.nvim',
    },
  },
  setup = function()
    require('scaled_markdown').setup {
      enabled = false,
      -- At most READING_WIDTH columns wide, like GitHub's one column: tables
      -- wrap their cells at it, and headings, code blocks, rules and pictures
      -- stop at it. Without it the plugin takes the whole window, so in a wide
      -- terminal a table ran far past paragraphs that are wrapped in the file
      -- at 85-90. A paragraph written as one long line is the window's to
      -- wrap, so :Render narrows the window (below).
      max_width = READING_WIDTH,
      -- Pictures take the plugin's defaults, which are all on, so there is no
      -- `images` table here. Local images are drawn, GIFs and
      -- videos play, and j and k scroll past a picture
      -- a row at a time (`images.smooth_scroll`). On a picture's line, `f` is
      -- full screen and <CR> plays or pauses, or on a still picture opens it
      -- in the system viewer. Pictures need `magick` (ImageMagick 7) and, for
      -- video, `ffmpeg`: without them an image keeps its icon and alt text,
      -- and `:checkhealth scaled_markdown` says which is missing. deps.conf
      -- installs both with the terminal, under [wezterm].
      --
      -- 60 is the most a video on the web usually has; at the plugin's
      -- default, 12, motion visibly stutters. Sound is off, and would need
      -- `mpv` as well.
      --
      -- JPEG, since beside placeholders the default is PNG, with frames about
      -- six times as large, and that did not reach 60. It costs a pause while
      -- a video is partly off the screen.
      videos = { frame_rate = 60, format = 'jpeg', sound = { enabled = false } },
      --
      -- On a link, <CR> follows it, also a default: an #anchor jumps to its
      -- heading (<C-o> comes back), a path opens in nvim, a URL in the
      -- browser, and a linked badge follows its link, as a click on GitHub.
      --
      -- Math takes the defaults too, but for `latex.baseline` below: RaTeX
      -- draws it, which the plugin looks for on PATH as `ratex-render`
      -- (wezterm/deps.sh puts it there). That is a formula alone on its line
      -- or in `$$`, and math inside a sentence, a table cell and a heading. A
      -- formula too tall for the one row it gets in a sentence, and all math
      -- on a machine without RaTeX, is laid out in Unicode as before.
      --
      -- A ```mermaid block is drawn by mermaid-cli, in the colorscheme's
      -- colors. One browser start draws every diagram on screen, about two
      -- seconds, and each picture is cached, so a diagram is drawn once. The
      -- plugin stops that browser reaching the network, so opening someone
      -- else's file fetches nothing. A diagram that does not parse stays a
      -- code block with Mermaid's error as a diagnostic.
      --
      -- Off without node: mermaid-cli runs on node and not on bun
      -- (docs/decisions/bun.md and the [wezterm] block in deps.conf), and
      -- node is machine state that this repo does not install. With it off, a
      -- Mermaid block is a code block, and no diagram shows an error for a
      -- runtime that is not there.
      diagrams = {
        mermaid = { enabled = vim.fn.executable 'node' == 1, command = mmdc },
      },
      -- The cursor's line stays rendered in normal mode. Both are needed:
      -- `reveal` is the plugin taking its decorations off that line, and
      -- 'concealcursor' is nvim showing the hidden markup on it. Insert mode
      -- still shows the source, so you edit what is really there.
      reveal = { cursor_line = false },
      -- A long line wraps between words, as a browser does, not mid-word.
      -- 'wrap' is nvim's default; it is here so a window that turned it off
      -- still reads as a page. The plugin restores them all when :Render ends.
      --
      -- 'scrolloff' is 10 in options.lua. Above 0, scrolling up sticks near a
      -- wrapped table or a code block: it drags the cursor onto a line the
      -- plugin hides, which nvim cannot scroll past (neovim/neovim#42077, open
      -- on 2026-12-26). Remove it once that is fixed.
      window_options = { concealcursor = 'n', wrap = true, linebreak = true, scrolloff = 0 },
      terminal = { graphics_protocol = graphics_protocol() },
      mods = {
        heading = {
          -- No pill, no gradient, no icon: bold text in the text color.
          style = 'accent',
          icon = '',
          fg = gh.fg,
          -- GitHub's font stack falls through to Arial on Linux;
          -- Liberation Sans is metric-identical to it. Noto Sans, the one
          -- before it, is a variable font here, and the plugin draws those at
          -- their default weight, so bold would be lost.
          graphics = { font = 'Liberation Sans:bold' },
          -- A link in a heading is drawn in the link color, as GitHub does,
          -- not in the heading's. The color is set below.
          link_color = true,
          -- GitHub's sizes, in em of body text.
          h1 = { graphics = { line_height = 2 } },
          h2 = { graphics = { line_height = 1.5 } },
          h3 = { graphics = { line_height = 1.25 } },
          h4 = { graphics = { line_height = 1 } },
          h5 = { graphics = { line_height = 0.875 } },
          h6 = { graphics = { line_height = 0.85 }, fg = gh.muted },
        },
        -- disc, circle, square; deeper levels stay square.
        list = {
          l1 = { icon = '•' },
          l2 = { icon = '◦' },
          l3 = { icon = '▪' },
          l4 = { icon = '▪' },
        },
        checkbox = {
          unchecked = { icon = '󰄱' },
          checked = { icon = '󰄲', fg = gh.accent },
        },
        quote = {
          bar = '▎',
          fg = gh.border,
          NOTE = { icon = oct.info, fg = gh.accent },
          TIP = { icon = oct.light_bulb, fg = gh.success },
          IMPORTANT = { icon = oct.report, fg = gh.done },
          WARNING = { icon = oct.alert, fg = gh.attention },
          WARN = { icon = oct.alert, fg = gh.attention },
          CAUTION = { icon = oct.stop, fg = gh.danger },
        },
        -- The border and the language name stay: the plugin always draws
        -- them. Muted, with no icon, they are the closest to GitHub's box.
        code_block = { icon = '', fg = gh.border },
        -- One color, not the colorscheme's gradient. In a table `fg` is the
        -- borders and the cell text both.
        table = {
          fg = gh.fg,
          row_underline = { enabled = true, fg = gh.border },
          row_stripes = { enabled = false },
        },
        link = { icon = '', fg = gh.accent, autolink = { icon = '' } },
        link_reference = { icon = '' },
        -- Hide the backticks outright. The default puts a space in each one's
        -- place, and the code background showed on those spaces as gray pads.
        inline_code = { delimiter_replacement = '' },
        image = { icon = oct.image },
        thematic_break = { character = '━', fg = gh.border },
        latex = { baseline = 0.28 },
      },
    }

    -- Links in headings in GitHub's link color, like the body links above.
    -- The plugin defines this group with `default`, from the colorscheme's
    -- link color, so this one wins. :colorscheme clears every group, so it is
    -- set again then.
    local function heading_link_color()
      vim.api.nvim_set_hl(0, 'ScaledMarkdownHeadingLink', { fg = gh.accent, bold = true })
    end
    heading_link_color()
    vim.api.nvim_create_autocmd('ColorScheme', { callback = heading_link_color })

    -- A paragraph written as one long line wraps at READING_WIDTH too: in a
    -- wider window, empty windows on each side narrow the text to it
    -- (external/reading_column.lua says why it takes windows).
    local reading_column = require 'external.reading_column'
    reading_column.setup()
    vim.api.nvim_create_user_command('Render', function()
      local buf = vim.api.nvim_get_current_buf()
      vim.cmd 'ScaledMarkdown toggle'
      reading_column.set(buf, not reading_column.get(buf) and READING_WIDTH or nil)
    end, { desc = 'Toggle markdown reader mode for this buffer' })
  end,
}
