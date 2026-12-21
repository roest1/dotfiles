#!/usr/bin/env bash
set -euo pipefail

# ─── [wezterm] platform fixups ───────────────────────────────────────────────
#
# The manifest declares `pkg||manual wezterm`. Neither Fedora nor RHEL
# packages wezterm in their default repos; `pkg` serves it once a COPR is
# enabled. On Fedora that is roest1/wezterm-daily, the build of the fork
# github.com/roest1/wezterm (branch daily: wezterm main plus the changes its
# .github/README.md lists, rebuilt daily). It covers only the Fedora releases
# ticked in that COPR project, Fedora 45 today. Elsewhere, and once that README
# says the fork adds nothing, upstream's wezfurlong/wezterm-nightly. This fills
# the gap with the fonts and the install advice.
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
  'Hack Nerd Font'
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

# ─── RaTeX (math in nvim's :Render) ──────────────────────────────────────────
#
# deps.conf declares `manual ratex-render`: no package manager has RaTeX, so
# this takes the CLI archive from its GitHub release. The version and the
# sha256 of each archive are pinned here, because a download that is run has to
# be one that was looked at. The hashes are the ones GitHub records for the
# release's assets:
#
#   gh api repos/erweixin/RaTeX/releases/tags/v<version> \
#     --jq '.assets[] | "\(.name) \(.digest)"'
#
# Renovate bumps RATEX_VERSION (renovate.json) and leaves the hashes; the
# wezterm job in ci.yml fails until both match that release. Paste them from the
# command above. A machine keeps its copy until ~/.local/bin/ratex-render is
# deleted, so the next install replaces it.
#
# The archive holds three binaries. Only `render`, which writes PNGs, is
# installed, under the name the plugin looks for.
# renovate: datasource=github-releases depName=erweixin/RaTeX
RATEX_VERSION="0.1.16"

install_ratex() {
  command -v ratex-render >/dev/null 2>&1 && { echo "  ✅ ratex-render"; return 0; }

  local target want
  case "$(uname -m)" in
    x86_64|amd64)
      target="x86_64-unknown-linux-musl"
      want="5eac31a091068f51dfafba64ebb1758b2c118c5e6066c0534cbd07775872fa85" ;;
    arm64|aarch64)
      target="aarch64-unknown-linux-musl"
      want="505d963c1ef117f2e557ee8392623fd847b03cf19ae7bc4e8f59e687456de826" ;;
    *) echo "  ⚠️  ratex-render: unsupported arch $(uname -m) — skipping"; return 0 ;;
  esac

  command -v curl >/dev/null 2>&1 || { echo "  ⚠️  ratex-render needs curl"; return 0; }

  local name url tmp got
  name="ratex-cli-v${RATEX_VERSION}-${target}"
  url="https://github.com/erweixin/RaTeX/releases/download/v${RATEX_VERSION}/${name}.tar.gz"
  tmp="$(mktemp -d)"

  echo "  ➡️  Installing ratex-render (RaTeX ${RATEX_VERSION})..."
  if ! curl -fsSL "$url" -o "$tmp/ratex.tar.gz"; then
    echo "  ⚠️  ratex-render download failed — skipping"
    rm -rf "$tmp"; return 0
  fi

  got="$(sha256sum "$tmp/ratex.tar.gz" | awk '{print $1}')"
  if [[ "$want" != "$got" ]]; then
    echo "  ❌ ratex-render checksum mismatch — refusing to install"
    echo "     expected $want"
    echo "     got      ${got:-<could not hash>}"
    rm -rf "$tmp"; return 1
  fi

  if ! tar -xzf "$tmp/ratex.tar.gz" -C "$tmp" "$name/render"; then
    echo "  ⚠️  ratex-render: the archive has no $name/render"
    rm -rf "$tmp"; return 0
  fi

  mkdir -p "$HOME/.local/bin"
  install -m 0755 "$tmp/$name/render" "$HOME/.local/bin/ratex-render" 2>/dev/null \
    || { echo "  ⚠️  ratex-render: could not place binary"; rm -rf "$tmp"; return 0; }
  rm -rf "$tmp"
  echo "  🔗 ratex-render -> ~/.local/bin/ratex-render"
}

echo ""
echo "  ratex-render (math in :Render):"
install_ratex

# Wire agy's `title` command into ~/.gemini/antigravity-cli/settings.json when
# agy is installed. The script itself is symlinked to ~/.config/wezterm/ by
# deps.conf; settings.json cannot be symlinked because agy replaces it by
# atomic rename on every /model, /effort, /config, or approval write.
if out=$("$HERE/agy-tab-state.sh" --setup 2>&1); then
  [[ -n "$out" ]] && echo "  ✅ ${out#agy tab state: }"
else
  echo "  ⚠️  ${out#agy tab state: }"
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
  # Installed from upstream's COPR: point at the fork's, which also has to
  # replace it as a repo. With both enabled, dnf takes whichever build is
  # newer, so upstream's next nightly would undo the fork's.
  if [[ "$(rpm -q --qf '%{VENDOR}' wezterm-gui 2>/dev/null)" == *"user wezfurlong"* ]]; then
    echo "  ⚠️  wezterm comes from upstream's COPR, not the fork's. To switch:"
    echo "      sudo dnf copr disable wezfurlong/wezterm-nightly"
    echo "      sudo dnf copr enable roest1/wezterm-daily"
    echo "      sudo dnf distro-sync wezterm wezterm-gui wezterm-common wezterm-mux-server"
  fi
  echo "  ✅ wezterm ($(wezterm --version 2>/dev/null | head -1))"
  echo "     font lanes: make status wezterm"
  exit 0
fi

echo ""
echo "  ⚠️  wezterm is not installed and isn't in this platform's default repos."
echo ""
cat <<'EOF'
    Fedora and RHEL don't package wezterm. The fork's COPR does for Fedora,
    and `dnf upgrade` keeps it current (https://github.com/roest1/wezterm).
    On RHEL, or a Fedora release the COPR doesn't build, use upstream's
    wezfurlong/wezterm-nightly instead (https://wezterm.org/install/linux.html):

EOF
echo "      sudo dnf copr enable roest1/wezterm-daily"
echo "      sudo dnf install wezterm"
cat <<'EOF'

    No sudo? Unpack the COPR's RPM into $HOME instead. Nothing updates this
    copy: repeat it to upgrade, and `make status` shows it as `manual`.

      # download wezterm-*.rpm for your release from
      #   https://copr.fedorainfracloud.org/coprs/roest1/wezterm-daily/
      mkdir -p ~/.local/wezterm-root
      rpm2cpio wezterm-*.rpm | (cd ~/.local/wezterm-root && cpio -idmv)
      ln -sf ~/.local/wezterm-root/usr/bin/wezterm{,-gui,-mux-server} ~/.local/bin/

    Moving from that copy to the COPR, delete it: ~/.local/bin comes first on
    PATH, so it would keep running.

      rm ~/.local/bin/wezterm{,-gui,-mux-server}
      rm -rf ~/.local/wezterm-root

    Delete a launcher made for that copy too. One in ~/.local/share/applications
    hides the package's launcher of the same name, and its TryExec names the
    deleted binary, so GNOME drops WezTerm from the app grid and the dock.

      rm -f ~/.local/share/applications/org.wezfurlong.wezterm.desktop
EOF

echo ""
echo "  NOTE: wezterm.lua declares the 'mux' unix domain the Jarvis sidecar"
echo "        connects to. Installing wezterm-mux-server matters for that, not"
echo "        just the GUI."
echo ""
