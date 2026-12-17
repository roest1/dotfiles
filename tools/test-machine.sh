#!/usr/bin/env bash
set -euo pipefail

# ─── Tests for lib/machine.sh ────────────────────────────────────────────────
#
# The files in ~/.config/dotfiles are people's own, so most of this is about
# what a sync must NOT do: drop a line, move a pick, or turn a section on that a
# machine was running without. Scratch $HOME, scratch manifests, no network.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  ok: $1"; PASS=$(( PASS + 1 )); }
fail() { echo "  FAIL: $1" >&2; [[ -z "${2:-}" ]] || sed 's/^/      | /' <<<"$2" >&2; FAIL=$(( FAIL + 1 )); }
# is <name> <got> <want>
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1" "got:  $2"$'\n'"want: $3"; fi; }
# has <name> <text> <string>
has() { if [[ "$2" == *"$3"* ]]; then ok "$1"; else fail "$1" "$2"; fi; }

unset XDG_CONFIG_HOME XDG_DATA_HOME DOTFILES_SECTIONS_FILE DOTFILES_PLUGINS_FILE
export HOME="$TMP/home"; mkdir -p "$HOME"
printf '[%s]\n' a b c >"$TMP/deps.conf"
printf '[%s]\n' a new b c >"$TMP/grown.conf"
F="$TMP/sections"

machine() { bash -c 'source "$1/lib/machine.sh"; shift; "$@"' _ "$ROOT" "$@"; }
sync_sections() { machine machine_sync_sections "$1" "$F"; }
enabled() { MANIFEST_FILE="$1" DOTFILES_SECTIONS_FILE="$F" machine manifest_enabled 2>&1 | paste -sd' '; }
# The machine's lines only, on one line.
own() { grep -v '^##' "$1" | grep -v '^$' | paste -sd'|'; }

# ── A fresh machine: every section, now and later ────────────────────────────
is "no file is every section" "$(enabled "$TMP/grown.conf")" "a new b c"
sync_sections "$TMP/deps.conf" >/dev/null
is "the file written names them all" "$(own "$F")" "*|a|b|c"
is "and it changes nothing about what runs" "$(enabled "$TMP/deps.conf")" "a b c"

# ── Commented out stays out, deleted comes back, new arrives on ──────────────
sed -i 's/^b$/# b   # no room/; /^c$/d; s/^a$/a  # a note/' "$F"
echo "# my own line of prose" >>"$F"
is "before a sync the reader already agrees" "$(enabled "$TMP/grown.conf")" "a new c"
out="$(sync_sections "$TMP/grown.conf")"
is "after it, every line of theirs is kept" "$(own "$F")" "*|a  # a note|# b   # no room|# my own line of prose|new|c"
is "and the same sections run" "$(enabled "$TMP/grown.conf")" "a new c"
has "it says what it added" "$out" "added new, c (on)"
before="$(cat "$F")"
is "a second sync says nothing" "$(sync_sections "$TMP/grown.conf")" ""
is "and changes nothing" "$(cat "$F")" "$before"

# ── `# *`: nothing arrives unasked ───────────────────────────────────────────
printf '# *\na\n# b\nc\n' >"$F"
is "a new section is off" "$(enabled "$TMP/grown.conf")" "a c"
sync_sections "$TMP/grown.conf" >/dev/null
is "and is added commented" "$(own "$F")" "# *|a|# b|c|# new"
is "and stays off" "$(enabled "$TMP/grown.conf")" "a c"

# ── A list from before the * line meant "exactly these", and still does ──────
printf '%s\n' a c >"$F"
is "an old list runs only its names" "$(enabled "$TMP/grown.conf")" "a c"
sync_sections "$TMP/grown.conf" >/dev/null
is "a sync turns nothing on in it" "$(enabled "$TMP/grown.conf")" "a c"
is "it names the rest, commented" "$(own "$F")" "# *|a|c|# new|# b"

# The header `dots` wrote said the opposite of what is true now.
{ machine _machine_old_headers | sed -n '/^# Which/,/always in\.$/p'; printf 'a\n#b\nc\n'; } >"$F"
sync_sections "$TMP/deps.conf" >/dev/null
is "dots' old header goes, its choices stay" "$(own "$F")" "# *|a|#b|c"

printf '*\na\nb\nc\ntypo\ntwo words\n' >"$F"
out="$(enabled "$TMP/deps.conf")"
has "a name that is no section warns" "$out" "'typo'"
has "and so does a line that is no name" "$out" "'two words'"

# ── The picker's answers flip lines in place, and touch nothing else ─────────
printf '# *\n# why b is off\na   # needed\n  # b  # slow\n#c\n' >"$F"
is "an answer says nothing itself" "$(machine machine_sync_sections "$TMP/grown.conf" "$F" "" " * b new " " a c ")" ""
is "names flip, notes and prose stay" "$(own "$F")" "*|# why b is off|# a   # needed|  b  # slow|#c|new"
is "and that is what runs" "$(enabled "$TMP/grown.conf")" "new b"
printf 'a\na\n# b\n# b\nc\n' >"$F"
machine machine_sync_sections "$TMP/deps.conf" "$F" "" " b c " " a " >/dev/null
is "a name written twice goes off everywhere and on once" "$(own "$F")" "# *|# a|# a|b|# b|c"
P="$TMP/flip"
printf '# name  git-url  [clone dir]\n# the desk one\none  git@h:me/one.git  ~/one  # mine\n#two  https://h/two.git\n' >"$P"
plugs() { bash -c 'source "$1/lib/plugins.sh"; shift; "$@"' _ "$ROOT" "$@"; }
plugs machine_sync_plugins "$P" " two " " one " "three  /src/three"
is "plugins flip the same way, and a new one is added last" "$(own "$P")" \
  "# name  git-url  [clone dir]|# the desk one|# one  git@h:me/one.git  ~/one  # mine|two  https://h/two.git|three  /src/three"
OLD="# mine  https://h/old.git" NEW="mine  https://h/new.git"
for order in "$OLD|$NEW" "$NEW|$OLD"; do
  tr '|' '\n' <<<"$order" >"$P"
  plugs machine_sync_plugins "$P" " " " mine "
  plugs machine_sync_plugins "$P" " mine " " "
  is "off and on again is the same url [${order%%|*} first]" "$(own "$P" | tr '|' '\n' | grep -v '^#')" "$NEW"
  has "and the other line is still there" "$(own "$P")" "$OLD"
done
for url in work:org/repo.git git@h:o/r.git ssh://h/r https://h/r /src/r; do
  plugs plugins_is_url "$url" && ok "$url is a url" || fail "$url is a url"
done
for url in nope 10:30 note: git-url; do
  plugs plugins_is_url "$url" && fail "$url is not a url" || ok "$url is not a url"
done

# ── All four files, through make ─────────────────────────────────────────────
D="$HOME/.config/dotfiles"; mkdir -p "$D" "$TMP/plug"
printf '[%s]\n' one two >"$TMP/plug/deps.conf"
printf '# my plugins\ndemo  https://invalid.example/x.git  %s\n# off  https://invalid.example/y.git\n' "$TMP/plug" >"$D/plugins"
printf 'two\n' >"$D/sections.demo"
printf '# tried Hack\nshell.font = Iosevka\nicons = nerd\nfuture.key = 1\n' >"$D/theme.conf"
make --no-print-directory -C "$ROOT" config >/dev/null
is "plugins keeps every line" "$(own "$D/plugins")" "# my plugins|demo  https://invalid.example/x.git  $TMP/plug|# off  https://invalid.example/y.git"
is "a plugin's narrowed list stays narrow" "$(own "$D/sections.demo")" "# *|two|# one"
is "theme.conf keeps every pick" "$(own "$D/theme.conf")" "# tried Hack|shell.font = Iosevka|icons = nerd|future.key = 1"
KEYS="$(machine machine_theme_defaults | sed 's/ =.*//')"
is "theme.conf names every key once" \
  "$(sed -E 's/^##  +//' "$D/theme.conf" | sed -nE 's/^([a-z.]+) = .*/\1/p' | sort | paste -sd' ')" \
  "$(printf '%s\n' future.key "$KEYS" | sort | paste -sd' ')"
before="$(cat "$D"/*)"
is "a second run prints nothing" "$(make --no-print-directory -C "$ROOT" config)" ""
is "and changes no file" "$(cat "$D"/*)" "$before"

# ── A file it cannot write is a warning, not a failed install ────────────────
if (( EUID != 0 )); then
  printf 'a\n' >"$F"; chmod 400 "$F"
  if out="$(sync_sections "$TMP/grown.conf" 2>&1)"; then ok "a read-only file does not fail"; else fail "a read-only file failed" "$out"; fi
  is "and is left alone" "$(cat "$F")" "a"
  has "and it says so" "$out" "could not write"
  chmod 600 "$F"
fi

# ── A full disk costs the update, not the file ───────────────────────────────
# A file size limit of 0 fails every write the way a full disk does.
full() { bash -c 'source "$1/lib/machine.sh"; shift; trap "" XFSZ; ulimit -f 0; "$@"' _ "$ROOT" "$@" 2>&1; }
printf 'a\n' >"$F"; printf 'p  url\n' >"$TMP/plugins"; printf 'icons = nerd\n' >"$TMP/theme.conf"
out="$(full machine_sync_sections "$TMP/grown.conf" "$F"; full machine_sync_plugins "$TMP/plugins"; full machine_sync_theme "$TMP/theme.conf")"
is "sections, plugins and theme.conf survive it" "$(cat "$F" "$TMP/plugins" "$TMP/theme.conf" | paste -sd'|')" "a|p  url|icons = nerd"
is "each says so" "$(grep -c 'left as it was' <<<"$out")" "3"
is "no half copy is left behind" "$(find "$TMP" -maxdepth 1 -name '*.new')" ""

ino="$(stat -c %i "$TMP/theme.conf")"
machine machine_sync_theme "$TMP/theme.conf"
is "theme.conf keeps its inode, which wezterm watches" "$(stat -c %i "$TMP/theme.conf")" "$ino"
chmod 600 "$TMP/plugins"; ln -s plugins "$TMP/linked"
machine machine_sync_plugins "$TMP/linked"
is "a symlink stays one, and the mode is kept" "$(stat -c '%F %a' "$TMP/linked" "$TMP/plugins" | cut -d' ' -f1-3 | paste -sd'|')" "symbolic link 777|regular file 600"
echo "icons = nerd" >"$TMP/theme.conf"; echo "the good copy" >"$TMP/theme.conf.new"
out="$(machine machine_sync_theme "$TMP/theme.conf" 2>&1)"
is "a copy from a broken write is never overwritten" "$(cat "$TMP/theme.conf.new" "$TMP/theme.conf" | paste -sd'|')" "the good copy|icons = nerd"
has "and is pointed out" "$out" "theme.conf.new is left"

# ── The defaults listed are the readers' ─────────────────────────────────────
def() { machine machine_theme_defaults | sed -n "s/^${1//./\\.} = //p"; }
lua() { sed -nE "s/^local $1 = '([^']+)'/\1/p" "$ROOT/nvim/lua/external/theme.lua"; }
wez() { sed -n '/^local DEFAULT_FONTS = {/,/^}/p' "$ROOT/wezterm/wezterm.lua" | grep -F "$1" | sed -E 's/.*= "([^"]+)",/\1/'; }
is "shell.font" "$(def shell.font)" "$(wez 'shell =')"
is "nvim.ui.font" "$(def nvim.ui.font)" "$(wez '["nvim.ui"]')"
is "nvim.editor.font" "$(def nvim.editor.font)" "$(wez '["nvim.editor"]')"
is "claude.font" "$(def claude.font)" "$(wez 'claude =')"
is "nvim.ui.colors" "$(def nvim.ui.colors)" "$(lua DEFAULT_UI)"
is "nvim.editor.colors" "$(def nvim.editor.colors)" "$(lua DEFAULT_EDITOR)"
is "shell.colors" "$(def shell.colors)" \
  "$(sed -nE "s|.*read_theme\(here \.\. '/themes/([^']+)\.conf'\).*|\1|p" "$ROOT/wezterm/tests/theme_spec.lua")"
if [[ -f "$ROOT/tui/theme/src/conf.rs" ]]; then
  is "the keys are the ones theme sets" "$(paste -sd' ' <<<"$KEYS")" \
    "$(sed -n '/^const KEYS/,/^];/p' "$ROOT/tui/theme/src/conf.rs" | sed -nE 's/^ *"([^"]+)",/\1/p' | paste -sd' ')"
fi

echo ""
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
