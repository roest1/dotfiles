-- Markdown reader mode: :Render toggles it for the current buffer.
--
-- scaled_markdown.nvim draws headings as images, so they come out at
-- GitHub's sizes, and renders the rest (lists, tables, code blocks, alerts) in
-- place with extmarks and conceal. The cursor's line stays rendered in normal
-- mode; insert mode shows its source.
--
-- Why this plugin and not md-render.nvim: in WezTerm, md-render cannot scale
-- headings. Its OSC 66 text sizing only runs on Kitty (WezTerm drops the
-- sequence and its text), and the fork's image headings need kitty Unicode
-- placeholders, which WezTerm does not draw. scaled_markdown sends sixel to
-- WezTerm, which WezTerm does draw. The cost: it shows ![images] as their alt
-- text, not as pictures.
--
-- The look is GitHub's (GFM, dark theme): its heading scale, its font, no
-- icons or pills on headings, its bullets, its alert icons and colors.
-- Foreground colors are GitHub's own. Backgrounds (inline code, table stripes)
-- are left to the plugin, which blends them from the colorscheme: GitHub's are
-- translucent over its own page color, and a fixed hex cannot be that over a
-- transparent terminal.
--
-- What GitHub does that this cannot: the rule under # and ## headings, code
-- blocks without a border or language label, and pictures.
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

-- Octicons, the icon set GitHub draws its alerts with, from the Nerd Font.
local oct = {
  info = '\u{f449} ',
  light_bulb = '\u{f400} ',
  report = '\u{f50a} ',
  alert = '\u{f421} ',
  stop = '\u{f46e} ',
  image = '\u{f4e5} ',
}

return {
  add = { 'https://github.com/ETieppo/scaled_markdown.nvim' },
  setup = function()
    require('scaled_markdown').setup {
      enabled = false,
      -- The cursor's line stays rendered in normal mode. Both are needed:
      -- `reveal` is the plugin taking its decorations off that line, and
      -- 'concealcursor' is nvim showing the hidden markup on it. Insert mode
      -- still shows the source, so you edit what is really there.
      reveal = { cursor_line = false },
      window_options = { concealcursor = 'n' },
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
      },
    }
    -- Draw everything at most READING_WIDTH columns wide, like GitHub's one
    -- column: tables wrap their cells at it, and rules and headings stop at
    -- it. The plugin otherwise takes the whole window, so in a wide terminal
    -- a table ran far past paragraphs that are wrapped in the file at 85-90.
    -- A paragraph written as one long line is not capped: nvim wraps that at
    -- the window's edge, and nothing can reflow it to this width.
    --
    -- Internal like the repaint below, for the same reason: the plugin has
    -- no width option. Every width it uses comes from this one function.
    local READING_WIDTH = 90
    local ok_g, geometry = pcall(require, 'scaled_markdown.core.render.window_geometry')
    if ok_g and type(geometry.text_area_width) == 'function' then
      local window_width = geometry.text_area_width
      geometry.text_area_width = function(win)
        return math.min(window_width(win), READING_WIDTH)
      end
    end

    -- Repaint the heading pictures when the cursor changes rows.
    --
    -- WezTerm gets them as sixel, painted over the cells after nvim draws, and
    -- anything nvim redraws on those cells erases them. 'cursorline' redraws
    -- the row the cursor leaves and the row it enters. The plugin repaints
    -- only when a picture moves on screen, and with cursor_line = false above
    -- nothing moves, so a heading the cursor passed stayed half erased. With
    -- the plugin's default it is hidden by the reveal instead.
    --
    -- Both modules are the plugin's internals, not its API, hence the pcall:
    -- if an update renames them this goes quiet rather than erroring, and the
    -- bug comes back. Drop this once upstream repaints on its own.
    vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
      group = vim.api.nvim_create_augroup('dotfiles-render-repaint', { clear = true }),
      callback = function(ev)
        local row = vim.api.nvim_win_get_cursor(0)[1]
        if vim.w.render_row == row then
          return
        end
        vim.w.render_row = row
        local ok_a, attachment = pcall(require, 'scaled_markdown.core.buffer.buffer_attachment')
        local ok_p, painter = pcall(require, 'scaled_markdown.core.render.positioned_image_painter')
        if ok_a and ok_p and attachment.is_attached(ev.buf) then
          painter.request_repaint()
        end
      end,
    })

    vim.api.nvim_create_user_command('Render', function()
      vim.cmd 'ScaledMarkdown toggle'
    end, { desc = 'Toggle markdown reader mode for this buffer' })
  end,
}
