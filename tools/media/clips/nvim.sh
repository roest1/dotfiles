# nvim's :Render: headings at size, and a picture.
# shellcheck shell=bash

setup() {
  mkdir "$WORK/notes"
  cp "$ROOT/ps1/images/demo.png" "$WORK/notes/prompt.png"
  cat >"$WORK/notes/notes.md" <<'MD'
# Markdown, rendered in place

`:Render` draws headings at size and **local pictures** as pictures.

![The prompt](prompt.png)

## And the rest

| Command | What |
| --- | --- |
| `gdiff` | a diff, side by side |
| `github` | the repo on GitHub, live |

> [!TIP]
> `:Render` again turns it off.
MD
  keys "$SHELL_PANE" "cd '$WORK/notes' && clear"$'\r'
  sleep 1
}

clip() {
  run "$SHELL_PANE" 'nvim notes.md'
  wait_for "$SHELL_PANE" 'Markdown, rendered'
  sleep 2
  run "$SHELL_PANE" ':Render'
  sleep 4
  type_in "$SHELL_PANE" 'jjjjjjjjjjjjjjjj'
  sleep 3
}
