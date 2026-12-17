#!/usr/bin/env bash
# ─── [tailscale] — Tailscale's own package, running and signed in ────────────
#
# Run by the dotfiles engine (lib/run.sh). Prints the command for whatever is
# missing and never runs it, like wezterm/deps.sh: a vendor repo, a boot service
# and a login are the owner's call, not a side effect of `make install`.
#
# deps.conf says `manual` and not `pkg` because Fedora packages Tailscale too,
# behind Tailscale's own repo (1.102.5 against 1.106.6 on 2026-12-16). The
# engine installs a `pkg` tool before this file runs, so a new machine would get
# Fedora's copy.
#
# The commands are the ones https://tailscale.com/install.sh runs, plus the login.
#
# It stops at "connected". Tailscale SSH, serve and the rest are choices about who
# may reach a machine, so a plugin that needs one checks for it itself.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/pkg.sh
source "$HERE/../lib/pkg.sh"

# Tailscale's repo file for this distro: one for every Fedora, one per RHEL major.
repo_url() {
  local ID="" VERSION_ID=""
  # shellcheck source=/dev/null
  source /etc/os-release
  case "$ID" in
    fedora) echo "https://pkgs.tailscale.com/stable/fedora/tailscale.repo" ;;
    rhel)   echo "https://pkgs.tailscale.com/stable/rhel/${VERSION_ID%%.*}/tailscale.repo" ;;
    *)      return 1 ;;
  esac
}

# True when an enabled repo in /etc/yum.repos.d points at Tailscale.
repo_enabled() {
  local f
  for f in /etc/yum.repos.d/*.repo; do
    grep -qs '^baseurl=https://pkgs\.tailscale\.com/' "$f" && grep -qs '^enabled=1' "$f" && return 0
  done
  return 1
}

print_repo_commands() {
  repo_enabled && return 0
  rpm -q --whatprovides 'dnf-command(config-manager)' >/dev/null 2>&1 \
    || echo "      sudo dnf install 'dnf-command(config-manager)'"
  # dnf5 (Fedora) and dnf4 (RHEL 9 and 10) spell it differently.
  if dnf_is_dnf5; then
    echo "      sudo dnf config-manager addrepo --overwrite --from-repofile=$url"
  else
    echo "      sudo dnf config-manager --add-repo $url"
  fi
}

if ! url="$(repo_url)"; then
  echo "  ⚠️  tailscale/deps.sh knows Fedora and RHEL only. For this distro: https://tailscale.com/download/linux"
  exit 0
fi

# Nothing below can be checked without the package, so print the whole setup.
if ! command -v tailscale >/dev/null 2>&1; then
  echo "  ⚠️  Tailscale is not installed. Run these, then rerun make install:"
  print_repo_commands
  echo "      sudo dnf install tailscale"
  echo "      sudo systemctl enable --now tailscaled"
  echo "      sudo tailscale up"
  exit 0
fi

# Tailscale leaves the RPM's vendor empty, so the packager is what names it.
packager="$(rpm -q --qf '%{PACKAGER}' tailscale 2>/dev/null)" || packager="no RPM"
if [[ "$packager" != "Tailscale Inc"* ]]; then
  echo "  ⚠️  tailscale is not Tailscale's own package (from: $packager), so it can lag behind. Replace it:"
  print_repo_commands
  if [[ "$packager" == "no RPM" ]]; then
    echo "      sudo dnf install tailscale     # then remove the copy at $(command -v tailscale)"
  else
    echo "      sudo dnf upgrade --refresh tailscale"
  fi
elif ! repo_enabled; then
  echo "  ⚠️  Tailscale's repo is not enabled, so dnf upgrade will not update it. Add it:"
  print_repo_commands
else
  echo "  ✅ tailscale from Tailscale's repo"
fi

if ! systemctl is-enabled --quiet tailscaled 2>/dev/null || ! systemctl is-active --quiet tailscaled 2>/dev/null; then
  echo "  ⚠️  tailscaled is not both running and set to start at boot:"
  echo "      sudo systemctl enable --now tailscaled"
  echo "      sudo tailscale up     # if it then says it is logged out"
  exit 0
fi

# `status` fails unless this machine is signed in and connected.
if ! tailscale status --peers=false >/dev/null 2>&1; then
  echo "  ⚠️  this machine is not connected to a tailnet. This prints a login link if it needs one:"
  echo "      sudo tailscale up"
  exit 0
fi
echo "  ✅ connected to a tailnet"
