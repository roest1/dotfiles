#!/usr/bin/env bash
set -euo pipefail

# ─── [wezterm] platform fixups ───────────────────────────────────────────────
#
# The manifest declares `pkg||manual wezterm`. Neither Fedora nor RHEL
# packages wezterm in their default repos; `pkg` serves it once upstream's
# nightly COPR is enabled, which is the install this prints and the one the
# machines run. This fills the gap with the fonts and the install advice.
#
# Prints the COPR command but never runs it: enabling a third-party repo with
# root is the owner's call, not a side effect of `make install`. Until then
# `make check` reports wezterm as MISSING.
#
# The COPR, not a release asset, because only a package gets updates. An RPM
# unpacked into ~/.local is owned by nothing, so `dnf upgrade` never sees it
# and every provider short-circuits on `command -v`: one build sat for five
# months that way. The GitHub `nightly` release also stopped at fedora41
# assets, while the COPR builds every current Fedora and RHEL 8/9.
#
# Run automatically after the [wezterm] section's tools by lib/run.sh.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/pkg.sh
source "$HERE/../lib/pkg.sh"

pkg_detect
ensure_local_bin_on_path

# ─── Fonts ───────────────────────────────────────────────────────────────────
#
# Every family wezterm.lua names, plus IosevkaTerm: no lane defaults to it, but
# it is the one family that draws Claude Code's glyphs at cell width, so it is
# here for `theme` to offer. CI holds this list to wezterm.lua.
#
# Where each one comes from is not this repo's to know. roest1/fonts, the
# submodule at fonts/, keeps a catalogue with one file per font and installs
# from it, skipping a family fontconfig already has. Why each font is here --
# 0xProto's 0.62em cell, the glyphs IosevkaTerm has and the others lack -- is
# written in those files.
FONTS=(
  '0xProto Nerd Font'
  'JetBrainsMono Nerd Font'
  'IosevkaTerm Nerd Font'
  'Science Gothic'
)
if [[ -x "$HERE/fonts/install.sh" ]]; then
  # Exit 1 is a download that failed, which costs looks, not function: wezterm
  # falls back to its bundled JetBrains Mono. Exit 2 is a family the catalogue
  # does not have, which no retry fixes, so that one stops the script.
  "$HERE/fonts/install.sh" "${FONTS[@]}" || [[ $? -eq 1 ]]
else
  echo "  ⚠️  wezterm/fonts has no install.sh — is the submodule checked out? No fonts installed."
fi

# There used to be a version floor here, reading wezterm/MIN_VERSION, and it was
# the wrong shape. It guessed at the ONE thing no program can prove -- whether
# this binary applies font_rules on the blink attribute at draw time -- from a
# build stamp, while the four things that CAN be proven went unchecked. A floor
# also cannot fail safe: anything at or above it passed untested, so the silent
# failure it existed to catch survived inside its own green tick.
#
# `make status wezterm` asks the answerable half (files, link, ls-fonts
# resolution) and `theme` shows the carrier line for the half only an eye can
# read. See status_fonts in lib/status.sh.
if command -v wezterm >/dev/null 2>&1; then
  echo "  ✅ wezterm ($(wezterm --version 2>/dev/null | head -1))"
  echo "     font lanes: make status wezterm"
  exit 0
fi

echo ""
echo "  wezterm is not installed and isn't in this platform's default repos."
echo ""
cat <<'EOF'
    Fedora and RHEL don't package wezterm. Upstream's nightly COPR does, and
    `dnf upgrade` keeps it current (https://wezterm.org/install/linux.html):

EOF
# Quoted echo, not heredoc text: dots' sudo scan (tui/dots/src/repo.rs) skips
# quoted strings as printed advice but reads a heredoc line as a call.
echo "      sudo dnf copr enable wezfurlong/wezterm-nightly"
echo "      sudo dnf install wezterm"
cat <<'EOF'

    No sudo? Unpack the COPR's RPM into $HOME instead. Nothing updates this
    copy: repeat it to upgrade, and `make status` shows it as `manual`.

      # download wezterm-*.rpm for your release from
      #   https://copr.fedorainfracloud.org/coprs/wezfurlong/wezterm-nightly/
      mkdir -p ~/.local/wezterm-root
      rpm2cpio wezterm-*.rpm | (cd ~/.local/wezterm-root && cpio -idmv)
      ln -sf ~/.local/wezterm-root/usr/bin/wezterm{,-gui,-mux-server} ~/.local/bin/

    Moving from that copy to the COPR, delete it: ~/.local/bin comes first on
    PATH, so it would keep running.

      rm ~/.local/bin/wezterm{,-gui,-mux-server}
      rm -rf ~/.local/wezterm-root
EOF

echo ""
echo "  NOTE: wezterm.lua declares the 'mux' unix domain the Jarvis sidecar"
echo "        connects to. Installing wezterm-mux-server matters for that, not"
echo "        just the GUI."
echo ""
