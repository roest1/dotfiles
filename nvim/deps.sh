#!/usr/bin/env bash
set -euo pipefail

# ─── [nvim] platform fixups ──────────────────────────────────────────────────
#
# The editor toolchain is declared in deps.conf. This file exists only for
# things that are genuinely conditional on the platform and can't be expressed
# as a manifest line without inventing a DSL for `if`.
#
# Run automatically after the [nvim] section's tools by lib/run.sh.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/pkg.sh
source "$HERE/../lib/pkg.sh"

pkg_detect
ensure_local_bin_on_path

# ── neovim version floor ─────────────────────────────────────────────────────
#
# This config needs 0.10+ — lua/external/lsp_servers.lua calls vim.fs.joinpath,
# added in 0.10. Ubuntu 24.04's apt ships 0.9.5, and `pkg` legitimately succeeds
# there, so provider_install's `command -v` short-circuit sees a working nvim and
# stops. The result was a config that installed fine and then failed at startup
# with "attempt to call field 'joinpath' (a nil value)", which reads as a broken
# config rather than as too old a neovim. CI hit exactly this.
#
# deps.conf cannot express "at least 0.10": the manifest carries providers, not
# version constraints, and adding a version column would be inventing the `if`
# DSL that file exists to avoid. So the floor is enforced here, after the
# section's tools have run — which is what deps.sh is for.
#
# deps.conf declares `pkg||mise` so a mise-provided nvim is not reported as drift
# by `make status`.

# 0.12, not 0.10. Two different floors got conflated: lsp_servers.lua needs
# vim.fs.joinpath (0.10), but roslyn.nvim refuses to load below 0.12 and says so
# on every startup. The plugin set is the real constraint, so it sets the floor.
#
# This is not as aggressive as it sounds — Fedora 44 ships 0.12.4 in `updates`
# and Fedora 45 has 0.12.4 too, so `pkg` still satisfies it there. Ubuntu 24.04's
# 0.9.5 is what actually needs the mise fallback.
NVIM_MIN_MAJOR=0
NVIM_MIN_MINOR=12

# Prints the running nvim's version, or nothing if absent/unparseable.
nvim_version() {
  command -v nvim >/dev/null 2>&1 || return 0
  nvim --version 2>/dev/null | awk 'NR==1 { sub(/^v/, "", $2); print $2 }'
}

# True when $1 is below the floor. Not `sort -V`: only major/minor matter here
# and a string split is simpler than a sort for two numbers.
nvim_below_floor() {
  local v="$1" maj min rest
  [ -n "$v" ] || return 1
  maj="${v%%.*}"; rest="${v#*.}"; min="${rest%%.*}"
  maj="${maj//[!0-9]/}"; min="${min//[!0-9]/}"
  [ -n "$maj" ] || return 1
  [ -n "$min" ] || min=0
  if [ "$maj" -lt "$NVIM_MIN_MAJOR" ]; then return 0; fi
  if [ "$maj" -eq "$NVIM_MIN_MAJOR" ] && [ "$min" -lt "$NVIM_MIN_MINOR" ]; then return 0; fi
  return 1
}

echo ""
echo "  neovim (need >= $NVIM_MIN_MAJOR.$NVIM_MIN_MINOR):"
_nvim_v="$(nvim_version)"
if [ -z "$_nvim_v" ]; then
  echo "  ⚠️  nvim not installed — the [nvim] tools should have provided it"
elif nvim_below_floor "$_nvim_v"; then
  echo "  ↩︎  found $_nvim_v, below the floor"

  # Try the distro package FIRST. If it's merely out of date rather than too old
  # to exist, upgrading it satisfies the floor and leaves ONE nvim on the machine
  # — which is the whole point. Fedora 44 shipping 0.12.4 while a stale box sat
  # on 0.11.6 is exactly this case; Ubuntu 24.04, whose newest is 0.9.5, is the
  # case where this can't help and mise has to.
  if [ -n "${PM:-}" ] && pkg_upgrade neovim; then
    _nvim_v="$(nvim_version)"
    if ! nvim_below_floor "$_nvim_v"; then
      echo "  ✅ $PM upgraded it to $_nvim_v — no second install needed"
    fi
  fi

  if nvim_below_floor "$(nvim_version)"; then
    echo "  ➡️  $PM can't reach the floor — installing a current neovim via mise"
    echo "     (this leaves two nvim binaries: the distro's and mise's. The mise"
    echo "      shim wins on PATH; the distro one is inert but still installed.)"
    mise_install_forced nvim neovim || {
      echo "  ❌ could not upgrade nvim. This config will fail to start on $_nvim_v."
      echo "     Install neovim >= $NVIM_MIN_MAJOR.$NVIM_MIN_MINOR by hand, or run:"
      echo "       mise use -g neovim@latest"
    }
  fi
else
  echo "  ✅ nvim $_nvim_v"
fi

# clang/libclang: needed by cargo's bindgen, which a from-source tree-sitter
# build pulls in. Only install it when we'd actually compile — i.e. when
# tree-sitter is still missing after the manifest's providers have run.
if [ "$PM" = "dnf" ] && ! command -v tree-sitter >/dev/null 2>&1; then
  pkg_install "clang"
  pkg_install "clang-devel"
fi

# ── lemminx (XML language server) ────────────────────────────────────────────
#
# The one server with no package manager anywhere: not in dnf, apt, the aqua
# registry, or npm. Mason installed it by pulling a zip from
# redhat-developer/vscode-xml's releases, so this does the same thing — which is
# why deps.conf declares it `manual`.
#
# The version and the sha256 of each arch's binary are pinned here, as for
# RaTeX in wezterm/deps.sh: a download that is run has to be one that was
# looked at. Each release publishes a .sha256 beside its zip, and it covers the
# EXTRACTED BINARY, not the zip, so that is what is pinned and checked: the file
# about to be executed. It also lets an installed copy be checked against the
# pin, so a bump reaches a machine on its next install with nothing to delete.
#
# Not releases/latest: vscode-xml also publishes a nightly whose tag is
# literally `latest`. Renovate bumps LEMMINX_VERSION (renovate.json) and leaves
# the hashes; the nvim job in ci.yml fails until both match the release. Take
# them from:
#
#   curl -fsSL https://github.com/redhat-developer/vscode-xml/releases/download/<version>/lemminx-linux-<arch>.sha256
#
# renovate: datasource=github-releases depName=redhat-developer/vscode-xml
LEMMINX_VERSION="0.31.0"

install_lemminx() {
  local arch want
  case "$(uname -m)" in
    x86_64|amd64)
      arch="x86_64"
      want="2d9ddcc3b3175972bbcfa2d107c92c33d27256e8b8380465d15276d68b21d916" ;;
    arm64|aarch64)
      arch="aarch_64"
      want="bcb58425345690603333308ffe2d9d85f5b281e683b7c54cfd927e6e3594d8f2" ;;
    *) echo "  ⚠️  lemminx: unsupported arch $(uname -m) — skipping"; return 0 ;;
  esac

  # Only the copy this installs is replaced; one from somewhere else is left be.
  local dest="$HOME/.local/bin/lemminx" asset="lemminx-linux-${arch}"
  if [ -e "$dest" ]; then
    [ "$(sha256sum "$dest" | awk '{print $1}')" = "$want" ] \
      && { echo "  ✅ lemminx $LEMMINX_VERSION"; return 0; }
    echo "  ➡️  ~/.local/bin/lemminx is not $LEMMINX_VERSION — replacing it"
  elif command -v lemminx >/dev/null 2>&1; then
    echo "  ✅ lemminx ($(command -v lemminx), not installed by this repo)"
    return 0
  fi

  command -v curl >/dev/null 2>&1 || { echo "  ⚠️  lemminx needs curl"; return 0; }
  command -v unzip >/dev/null 2>&1 || { echo "  ⚠️  lemminx needs unzip"; return 0; }

  local url tmp
  url="https://github.com/redhat-developer/vscode-xml/releases/download/${LEMMINX_VERSION}/${asset}.zip"
  tmp="$(mktemp -d)"

  echo "  ➡️  Installing lemminx $LEMMINX_VERSION ($asset)..."
  if ! curl -fsSL "$url" -o "$tmp/l.zip"; then
    echo "  ⚠️  lemminx download failed — skipping"
    rm -rf "$tmp"; return 0
  fi

  unzip -qo "$tmp/l.zip" -d "$tmp" || { echo "  ⚠️  lemminx unzip failed"; rm -rf "$tmp"; return 0; }

  local got
  got="$(sha256sum "$tmp/$asset" 2>/dev/null | awk '{print $1}')"
  if [ -z "$got" ] || [ "$want" != "$got" ]; then
    echo "  ❌ lemminx checksum mismatch — refusing to install"
    echo "     expected $want"
    echo "     got      ${got:-<could not hash>}"
    rm -rf "$tmp"; return 1
  fi

  mkdir -p "$HOME/.local/bin"
  install -m 0755 "$tmp/$asset" "$dest" 2>/dev/null \
    || { echo "  ⚠️  lemminx: could not place binary"; rm -rf "$tmp"; return 0; }
  rm -rf "$tmp"
  echo "  🔗 lemminx -> ~/.local/bin/lemminx"
}

echo ""
echo "  lemminx (XML):"
install_lemminx

# ── roslyn-language-server (C#) ──────────────────────────────────────────────
#
# roslyn.nvim looks for `roslyn-language-server` on PATH and nothing else, and
# that name is a dotnet global tool. dotnet is not this repo's to install -- it
# is a project toolchain, like a JDK -- so this installs the server only where
# a dotnet already is, and says what it would have done where there is none.
# tool_applies_here reports the same split, so `make status` agrees.
#
# The Azure DevOps feed is the one roslyn.nvim's README recommends: vscode's
# C# extension ships from it, and nuget.org lags it by weeks. `dotnet tool
# install -g` lands in ~/.dotnet/tools, which bashrc and the Makefile both put
# on PATH; a machine without that line has the server and cannot see it.
# `--prerelease` because every build on either feed is tagged that way.
install_roslyn() {
  if ! command -v dotnet >/dev/null 2>&1; then
    echo "  ↷  no dotnet here — skipped (install the .NET SDK first if you want C#)"
    return 0
  fi
  export PATH="$HOME/.dotnet/tools:$PATH"
  command -v roslyn-language-server >/dev/null 2>&1 && { echo "  ✅ roslyn-language-server"; return 0; }
  echo "  ➡️  dotnet tool install -g roslyn-language-server"
  dotnet tool install -g roslyn-language-server --prerelease \
    --source https://pkgs.dev.azure.com/azure-public/vside/_packaging/vs-impl/nuget/v3/index.json \
    >/dev/null \
    || { echo "  ⚠️  roslyn-language-server install failed — the command is in nvim/deps.sh (install_roslyn)"; return 0; }
  echo "  🔗 roslyn-language-server -> ~/.dotnet/tools"
}

echo ""
echo "  roslyn-language-server (C#):"
install_roslyn

# ── rust-analyzer (Rust) ─────────────────────────────────────────────────────
#
# rust-analyzer's docs recommend the rustup component, which always matches the
# toolchain. rustup puts a `rust-analyzer` proxy in ~/.cargo/bin whether or not
# the component is installed, so being on PATH proves nothing. Neither does
# running it, which was the test here until 2026-11-30: without the component
# the proxy falls back to another rust-analyzer on PATH and exits 0, so a
# machine with dnf's copy behind the proxy read ✅ and never got the component.
# rustup is asked what it has instead. rust-src is what lets the analyzer
# resolve the standard library.
#
# A rustup that ensure_cargo (lib/pkg.sh) installs arrives with both, so this is
# for one that was on the machine first. Without rustup it does nothing: a
# machine with the distro's cargo got the distro's rust-analyzer from deps.conf,
# and one with no Rust is n/a (tool_applies_here).
install_rust_analyzer() {
  if ! command -v rustup >/dev/null 2>&1; then
    echo "  ↷  no rustup here — nothing to add (rustup brings its own; a distro cargo gets the distro's)"
    return 0
  fi
  local have
  have="$(rustup component list --installed 2>/dev/null || true)"
  if grep -q '^rust-analyzer' <<<"$have" && grep -q '^rust-src' <<<"$have"; then
    echo "  ✅ rust-analyzer"
    return 0
  fi
  echo "  ➡️  rustup component add rust-analyzer rust-src"
  rustup component add rust-analyzer rust-src >/dev/null 2>&1 \
    || { echo "  ⚠️  rust-analyzer: rustup could not add the component"; return 0; }
  echo "  🔗 rust-analyzer -> rustup component"
}

echo ""
echo "  rust-analyzer (Rust):"
install_rust_analyzer

# ── Clipboard image paste (:PasteImage) ──────────────────────────────────────
# Lets `:PasteImage` drop a screenshot from the OS clipboard into a directory
# (e.g. while browsing in Oil). xclip (X11) + wl-clipboard (Wayland); install
# both, harmless -- which one runs is decided at paste time by the session.
#
# (A macOS branch lived here until 2026-10-26, and once ran `brew install
# pngpaste` on a RHEL box with linuxbrew because it keyed on $PM -- the same
# class of mistake as keying a provider on $PM; see CLAUDE.md.)
#
# Nothing here is load-bearing: :PasteImage degrades to an error message. So the
# whole block is best-effort and must not decide the script's exit status.

echo ""
echo "  clipboard image paste:"

if [ -n "${PM}" ]; then
  pkg_install "xclip" || true
  pkg_install "wl-paste" || true
fi

exit 0
