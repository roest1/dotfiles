#!/usr/bin/env bash
# ─── Shared package-install helpers ──────────────────────────────────────────
#
# Sourced by lib/run.sh and by each section's optional deps.sh (bash/, nvim/,
# wezterm/) so there is exactly ONE implementation of "install a tool" here.
#
# Idempotency is structural, not incidental: every *_install helper short-circuits
# on `command -v`. That is what makes it safe for `make install` to run several
# sections in a row when they share tools (fd and rg are wanted by both bash and
# nvim) — the second one prints ✅ and does no work.
#
# The exception is mise_install_forced, which skips that short-circuit on
# purpose: `command -v` answers "does this exist", which is the wrong question
# when a distro ships a version too old to run. See nvim/deps.sh.
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/pkg.sh"
#   pkg_detect          # sets $PM
#   pkg_install rg

HERE_PKG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./tty.sh
source "$HERE_PKG/tty.sh"

# ─── Does this tool apply on this host? ──────────────────────────────────────

# Is this tool ours to install on THIS host? Consulted by run_tools, run_check
# and status_tools, so the three agree.
#
# A dotnet global tool applies exactly where dotnet does. dotnet itself is a
# project toolchain this repo does not install, so on a box without it the C#
# server is n/a rather than MISSING -- roslyn.nvim cannot attach there either
# way, and MISSING would send `make install nvim` to fetch something it has no
# runtime for.
#
# rust-analyzer applies exactly where cargo does, and here the cost of getting
# it wrong was measured. dnf's rust-analyzer requires dnf's rust, so `pkg` on a
# machine with no Rust installed a 376 MB toolchain to serve a language server,
# minutes before [theme] installed rustup: two toolchains, and rustup's proxy
# running the other one's analyzer. A machine where cargo is missing because
# rustup has not arrived YET loses nothing: ensure_cargo brings the component
# with the toolchain.
tool_applies_here() {
  case "$1" in
    roslyn-language-server) command -v dotnet >/dev/null 2>&1 ;;
    rust-analyzer) command -v cargo >/dev/null 2>&1 ;;
    *) true ;;
  esac
}

# Why tool_applies_here said no, for the two status lines that print it.
tool_na_reason() {
  case "$1" in
    roslyn-language-server) echo "no dotnet on this machine" ;;
    rust-analyzer) echo "no Rust toolchain on this machine" ;;
    *) echo "not applicable here" ;;
  esac
}

# ─── dnf: one setting, never the file ───────────────────────────────────────
#
# The only dnf option worth owning here. dnf4 and dnf5 both default to 3
# parallel downloads; past ~10 the link or the mirror is the limit rather than
# the count, and 20 is dnf's ceiling. One value for every machine, because there
# is nothing per-machine to tune: a slower link just saturates sooner.
#
# Set through dnf's own setter, which edits that one key in place and leaves the
# rest of dnf.conf alone. That matters on the work RHEL box, whose dnf.conf is
# not this repo's to rewrite. A re-run on a machine already at the value asks
# for no password: sudo is reached only when the value is wrong. Called from
# bash/deps.sh.
#
# The two dnfs spell it differently, and both are in the fleet: Fedora 44 is
# dnf5, while RHEL 9 and 10 stay on dnf4 (Red Hat does not build dnf5 for 10).
DNF_MAX_PARALLEL_DOWNLOADS=10

# Captured, then tested: no pipe. `dnf --version | head -1 | grep -q` under
# `set -o pipefail` (bash/deps.sh sets it) answers false whenever head closes
# the pipe before dnf has finished writing, because dnf then dies of SIGPIPE
# and the pipeline inherits its 141. That depends on timing. It passed in a
# local fedora:44 container and failed on the CI runner, which took the dnf4
# branch on Fedora 44 and reported `Unknown argument "--save"`.
dnf_is_dnf5() {
  local v
  v="$(dnf --version 2>/dev/null)" || return 1
  [[ "$v" == dnf5* ]]
}

# The EFFECTIVE value -- what dnf will use after every config file and drop-in
# is read -- not a grep of dnf.conf, which a dnf5 drop-in can override.
dnf_max_parallel_downloads() {
  local dump
  if dnf_is_dnf5; then
    dump="$(dnf --dump-main-config 2>/dev/null)"
  else
    dump="$(dnf config-manager --dump 2>/dev/null)"
  fi
  printf '%s\n' "$dump" | sed -n '/^max_parallel_downloads *= */{s///p;q}'
}

# Prime sudo directly on /dev/tty before running a sudo command whose output
# may be captured into install.log. pam_fprintd writes "Place your finger on
# the fingerprint reader" to stderr while sudo's password prompt goes to
# /dev/tty, so priming here keeps both visible and avoids a silent stall.
# Costs nothing when credentials are already cached, and is never called unless
# a step actually needs sudo.
#
# Checks whether /dev/tty can be opened rather than `-t 0`: inside
# `run_install`'s tool loop, fd 0 is the `manifest_lines` process-substitution
# pipe even on an interactive terminal.
#
# `true`, never `:`. `:` is a POSIX special builtin, and in POSIX mode (bash
# run as `sh`, which is how CI's container steps run) a failed redirection on
# one exits the whole shell. With no terminal, `{ : </dev/tty; }` killed the
# caller silently instead of returning here.
_sudo_prime_tty() {
  { true </dev/tty; } 2>/dev/null || return 0
  sudo -n true 2>/dev/null && return 0
  install_ui_pause
  local rc=0
  { sudo -v; } </dev/tty >/dev/tty 2>/dev/tty || rc=$?
  install_ui_resume
  return "$rc"
}

ensure_dnf_parallel() {
  command -v dnf >/dev/null 2>&1 || { echo "  ↷  no dnf on this machine"; return 0; }
  local want="$DNF_MAX_PARALLEL_DOWNLOADS" have
  have="$(dnf_max_parallel_downloads)"
  if [[ "$have" == "$want" ]]; then
    echo "  ✅ dnf max_parallel_downloads=$want"
    return 0
  fi
  echo "  ➡️  dnf max_parallel_downloads ${have:-?} -> $want..."
  _sudo_prime_tty || { echo "  ⚠️  could not authenticate sudo for max_parallel_downloads"; return 1; }
  if dnf_is_dnf5; then
    sudo dnf config-manager setopt "max_parallel_downloads=$want"
  else
    sudo dnf config-manager --save --setopt="max_parallel_downloads=$want" >/dev/null
  fi || { echo "  ⚠️  could not set max_parallel_downloads"; return 1; }
  [[ "$(dnf_max_parallel_downloads)" == "$want" ]] \
    || { echo "  ⚠️  set, but dnf still reports $(dnf_max_parallel_downloads)"; return 1; }
  echo "  ✅ dnf max_parallel_downloads=$want"
}

# ─── Detect package manager ──────────────────────────────────────────────────

# dnf is the only system package manager: the fleet is Fedora and RHEL. apt
# went with WSL and Ubuntu on 2026-11-21, and a linuxbrew that happens to be
# installed is never `pkg` -- it was preferred over the distro once, on a RHEL
# 9 box, and two installs failed that dnf would have done. lib/status.sh still
# names a linuxbrew copy when it finds one, as provider `brew`.
#
# $PM stays a variable rather than becoming a constant so an unsupported host
# (no dnf at all) says so at install time instead of failing on each tool.
PM=""
pkg_detect() {
  if command -v dnf >/dev/null 2>&1; then
    PM="dnf"
  fi
  export PM
}

# ─── Name mapping (command name -> package name, where they differ) ─────────

dnf_pkg_name() {
  case "$1" in
    rg)       echo "ripgrep" ;;
    fd)       echo "fd-find" ;;
    node)     echo "nodejs" ;;
    nvim)     echo "neovim" ;;
    wl-paste) echo "wl-clipboard" ;;
    *)        echo "$1" ;;
  esac
}

# ─── Installers ──────────────────────────────────────────────────────────────

# Install a system package. Usage: pkg_install <command_name> [package_name]
#
# The package name is the manifest's own column when the caller has one, which
# provider_install does, and dnf_pkg_name's table when it does not, which is a
# deps.sh asking for `wl-paste`. Until 2026-11-30 it was the table alone and
# nothing on this path read the manifest's column: `tool pkg clangd
# clang-tools-extra` ran `dnf install clangd`, which dnf resolved through a
# Provides to clang-devel, 900 MB of LLVM headers and static libraries around
# the one binary that was asked for.
#
# manifest_lines fills an absent column with the command, so a package equal to
# the command means "none given" and still goes through the table.
pkg_install() {
  local cmd="$1" pkg="${2:-}"

  if command -v "$cmd" >/dev/null 2>&1; then
    echo "  ✅ $cmd"
    return 0
  fi

  echo "  ➡️  Installing $cmd..."

  case "$PM" in
    # stderr stays open on the sudo paths. It carries two things worth seeing:
    # the package manager's reason for failing — otherwise the ⚠️ below is the
    # only trace, and it says "failed" without saying why — and sudo's PAM
    # conversation. pam_fprintd writes "Place your finger on the fingerprint
    # reader" there while the password prompt goes to /dev/tty, so suppressing
    # stderr turns fingerprint auth into a silent 30-second stall.
    dnf)
      [[ -n "$pkg" && "$pkg" != "$cmd" ]] || pkg=$(dnf_pkg_name "$cmd")
      _sudo_prime_tty || { echo "  ⚠️  dnf install $pkg failed"; return 1; }
      sudo dnf install -y "$pkg" || { echo "  ⚠️  dnf install $pkg failed"; return 1; }
      ;;
    *)
      echo "  ❌ No dnf on this machine (Fedora/RHEL only). Install $cmd manually."
      return 1
      ;;
  esac
}

# Install a cargo crate. Usage: cargo_install <command_name> [crate_name]
# Make sure `cargo` exists, installing rustup if it does not. Usage: ensure_cargo
#
# Lifted out of cargo_install because a second caller appeared: theme/deps.sh
# builds this repo's own crates with `cargo install --path`, which the manifest's
# cargo provider cannot express, and it should not get to hold its own opinion
# about what a missing cargo means. One implementation, two callers.
#
# rustup rather than the distro package, which is the opposite of this repo's
# usual preference and the same exception [nvim] makes for the same reason: the
# workspace declares a rust-version floor, distro rust lags it, and a toolchain
# too old to build the tree fails at the END of a long install rather than at
# the start. rustup also keeps itself current, which `dnf install rust` cannot.
#
# The curl-piped installer is not a new precedent here: uv and mise both
# arrive this way when a package manager cannot serve them.
ensure_cargo() {
  command -v cargo >/dev/null 2>&1 && return 0

  echo "  ⚠️  cargo not found — installing rustup..."
  # --no-modify-path, because the installer otherwise appends a line to
  # ~/.bash_profile, and that is a symlink into this repo: the first install on
  # a new machine left a tracked file modified. bashrc already sources
  # ~/.cargo/env and adds ~/.cargo/bin, and the installer writes that env file
  # with or without the flag.
  #
  # rust-analyzer and rust-src come with the toolchain because that is where
  # rust-analyzer's docs say to take it from, and because no later moment is
  # early enough. On a new machine rustup arrives here from [theme]'s deps.sh,
  # AFTER [nvim]'s deps.sh has looked for a rustup to add them to. nvim/deps.sh
  # still adds them to a rustup that was on the machine first.
  curl https://sh.rustup.rs -sSf \
    | sh -s -- -y --no-modify-path --component rust-analyzer,rust-src || {
    echo "  ❌ rustup install failed. Install it manually: https://rustup.rs"
    return 1
  }
  # Nothing has put ~/.cargo/bin on THIS shell's PATH: it read its rc files
  # before rustup existed. Without this the very next `command -v cargo` fails.
  # shellcheck disable=SC1091
  source "$HOME/.cargo/env" 2>/dev/null || export PATH="$HOME/.cargo/bin:$PATH"

  # Both checks are load-bearing, and it is not belt-and-braces. `curl | sh`
  # exits with SH's status, so a curl that 404s still reports success unless
  # the caller set pipefail — and whether it did is the caller's business, not
  # this function's. Asking whether cargo is now runnable is the only test that
  # does not depend on that.
  command -v cargo >/dev/null 2>&1 || {
    echo "  ❌ cargo still not on PATH. Install rustup manually: https://rustup.rs"
    return 1
  }
}

# cargo can download and compile without a C toolchain, and then fail at the
# LINK step, minutes in, with a wall of build-script output. Every crate needs a
# linker, so ask before starting rather than after. A minimal RHEL 9 has none:
# that is how eza failed in CI's AlmaLinux row.
cargo_can_link() {
  command -v cc >/dev/null 2>&1 && return 0
  echo "  ❌ cargo needs a C linker and there is no \`cc\`. Install one:"
  echo "       sudo dnf install gcc"
  return 1
}

cargo_install() {
  local cmd="$1"
  local crate="${2:-$1}"

  if command -v "$cmd" >/dev/null 2>&1; then
    echo "  ✅ $cmd"
    return 0
  fi

  ensure_cargo || return 1
  cargo_can_link || return 1

  echo "  ➡️  Installing $crate via cargo..."
  cargo install "$crate" 2>/dev/null \
    || echo "  ⚠️  cargo install $crate failed"
}

# Install a plugin's own crate, for its <section>/deps.sh.
# Usage: cargo_install_clone <clone dir> <crate>      the binary has the crate's name
#
# What is built is origin's default branch as last fetched, which `make install`
# has just done, and never what is checked out: a plugin's clone can also be where
# it is worked on, and a half-written branch must not become the command every
# shell runs. Returns 1, having said why, when nothing was installed.
#
# A subshell, so the EXIT trap and CARGO_NET_GIT_FETCH_WITH_CLI stay in here.
cargo_install_clone() (
  clone="$1" crate="$2"
  ensure_cargo && cargo_can_link || exit 1

  # tui-core comes by an https URL that git/gitconfig rewrites to SSH, and cargo's
  # own git client can use only a key that ssh-agent holds.
  export CARGO_NET_GIT_FETCH_WITH_CLI=true

  bin="${CARGO_INSTALL_ROOT:-${CARGO_HOME:-$HOME/.cargo}}/bin/$crate"
  tmp="$(mktemp -d)" || exit 1
  trap 'rm -rf "$tmp"' EXIT
  # Quiet unless it fails, and then the command's own words: a rerun can lose the cause.
  step() {
    local what="$1"; shift
    "$@" >"$tmp/log" 2>&1 && return
    echo "  ❌ $crate: $what failed:"
    tail -n 20 "$tmp/log" | sed 's/^/       /'
    return 1
  }

  commit="$(git -C "$clone" rev-parse -q --verify 'refs/remotes/origin/HEAD^{commit}')" || {
    echo "  ❌ $crate: origin names no default branch: git -C $clone remote set-head origin --auto"
    exit 1
  }

  # The dependencies first and apart, because only this can ask for a passphrase
  # or a host key, and the drawer `make install` draws has to pause for that.
  mkdir "$tmp/src"
  step "reading $commit" git -C "$clone" archive -o "$tmp/src.tar" "$commit" || exit 1
  step "unpacking $commit" tar -xf "$tmp/src.tar" -C "$tmp/src" || exit 1
  install_ui_pause
  fetched=0
  step "cargo fetch" cargo fetch --locked --manifest-path "$tmp/src/Cargo.toml" || fetched=1
  install_ui_resume
  (( fetched == 0 )) || exit 1

  # Every time: cargo knows the commit it installed, and does nothing for the same one.
  before="$(sha256sum "$bin" 2>/dev/null)"
  step "cargo install" cargo install --locked --git "file://$clone" --rev "$commit" "$crate" || exit 1
  if [[ "$(sha256sum "$bin" 2>/dev/null)" == "$before" ]]; then
    echo "  ✅ $crate"
  else
    echo "  ➡️  $crate built from ${commit:0:7}: close the one that is open and start it again"
  fi
)

# Make sure `uv` exists, installing it from Astral's installer if it does not.
# Usage: ensure_uv
#
# The sibling of ensure_cargo, lifted out for the same reason: a second caller
# appeared. uv/deps.sh installs uv as a tool in its own right, uv_install wants
# it as a means to an end, and neither should hold its own opinion about where
# uv comes from. One implementation, two callers.
#
# THE ORDER HERE IS THE POINT, and it is the reverse of this file's habit. The
# official installer goes first and `pkg` is the fallback, because the distro
# package is not the same artefact: it has `uv self update` compiled out, so it
# can only ever be as current as the distro's next package bump. uv ships
# weekly. Fedora 44 shipped 0.11.32 against an upstream 0.12.9, and no amount
# of asking uv to update itself could close that. See [uv] in deps.conf.
#
# `pkg` stays as the fallback rather than being deleted, and that is not
# hedging: a machine that cannot reach astral.sh is better off with a stale uv
# than with none, and it is the only route left on a box with no network but a
# populated package cache. Nothing else in this repo needs uv to be current;
# the reason to prefer the installer is that the tool can then fix itself.
#
# Short-circuits on `command -v`, which means it will NOT install over a distro
# uv that is already present. That is deliberate — two copies on PATH is the
# problem in docs/decisions/tool-duplication.md, and installing a second one to
# fix the first makes it worse. uv/deps.sh reports that state instead.
ensure_uv() {
  command -v uv >/dev/null 2>&1 && return 0

  echo "  ➡️  Installing uv (official installer)..."
  curl -LsSf https://astral.sh/uv/install.sh | sh || true
  ensure_local_bin_on_path

  # Asking whether uv is now runnable, rather than trusting the pipeline's exit
  # status — `curl | sh` exits with sh's status, so a curl that 404s still
  # reports success unless the caller set pipefail, and whether it did is not
  # this function's business. Same reasoning as ensure_cargo.
  if command -v uv >/dev/null 2>&1; then
    return 0
  fi

  echo "  ↩︎  astral.sh unreachable — falling back to the distro package"
  echo "      (that build cannot 'uv self update'; re-run this once you have"
  echo "       a network to get the self-updatable one)"
  pkg_install "uv" || return 1
  command -v uv >/dev/null 2>&1
}

# Install a Python tool with uv, at the version uv/tools.txt pins.
# Usage: uv_install <command> [package]
#
# uv installs tools into isolated environments and is made
# by the same people as ruff. Where uv itself comes from is ensure_uv's call.
#
# Like mise_install, a tool already on PATH is not simply accepted: if uv owns
# that copy and it is not the pin, or its environment is broken, it is
# reinstalled. A copy another provider installed (dnf's ruff, under `uv||pkg`)
# is left alone, as everywhere else in this file.
uv_install() {
  local cmd="$1"
  local pkg="${2:-$1}"
  local pin spec drift err
  pin="$(uv_pin "$pkg")"
  spec="$pkg${pin:+==$pin}"

  if command -v "$cmd" >/dev/null 2>&1; then
    drift="$(uv_tool_drift "$cmd" "$pkg")"
    if [[ -z "$drift" ]]; then
      echo "  ✅ $cmd"
      return 0
    fi
    echo "  ➡️  $cmd: $drift"
  fi

  ensure_uv || { echo "  ⚠️  uv unavailable — skipping $pkg"; return 1; }
  [[ -n "$pin" ]] || echo "  ⚠️  $pkg is not pinned in uv/tools.txt — installing the newest"

  echo "  ➡️  Installing $spec via uv..."
  # --reinstall rebuilds the environment, which a pin change alone would not
  # do for a broken one. stderr is printed only on failure, as in mise_install.
  if ! err="$(uv tool install --reinstall "$spec" 2>&1 >/dev/null)"; then
    echo "  ⚠️  uv tool install $spec failed"
    [[ -n "$err" ]] && printf '%s\n' "$err" | sed 's/^/      /'
    return 1
  fi
  # uv puts shims in ~/.local/bin
  ensure_local_bin_on_path
}

# uv_pin <package>: the version uv/tools.txt pins, or nothing.
uv_pin() {
  local root
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  [[ -f "$root/uv/tools.txt" ]] || return 0
  awk -v p="$1" '
    { sub(/#.*/, ""); gsub(/[ \t]/, "") }
    index($0, "==") { split($0, a, "=="); if (a[1] == p) { print a[2]; exit } }
  ' "$root/uv/tools.txt"
}

# _uv_tool_env <command>: the uv tool environment <command> runs from, or
# nothing when uv does not own it. Read from the path, not from `uv tool list`,
# because a broken environment drops out of that list (uv prints "Failed find
# package") while its link in ~/.local/bin still points into it.
_uv_tool_env() {
  local path resolved tooldir rest
  command -v uv >/dev/null 2>&1 || return 0
  path="$(command -v "$1" 2>/dev/null)" || return 0
  resolved="$(readlink -f "$path" 2>/dev/null)" || return 0
  tooldir="$(uv tool dir 2>/dev/null)" || return 0
  [[ -n "$tooldir" && "$resolved" == "$tooldir"/* ]] || return 0
  rest="${resolved#"$tooldir"/}"
  echo "$tooldir/${rest%%/*}"
}

# uv_tool_drift <command> [package]
#
# Empty when there is nothing to converge, otherwise a one-line reason. Nothing
# to converge when uv does not own the copy on PATH. Otherwise drift is:
#   - a broken environment. uv builds a tool's environment on an interpreter
#     and keeps its packages in lib/python3.N. When the distro moves that
#     interpreter to another minor version (Fedora 3.14 -> 3.15, found
#     2026-12-14), the packages stop loading: sqruff died with
#     ModuleNotFoundError, while ruff and ty kept running only because their
#     entry points are compiled. uv.toml's python-preference = "system" means
#     this recurs at every Fedora Python upgrade. Checked first, because a
#     broken environment also hides the installed version.
#   - no pin, or a version that is not the pin.
uv_tool_drift() {
  local cmd="$1" pkg="${2:-$1}" env built runs pin have
  env="$(_uv_tool_env "$cmd")"
  [[ -n "$env" ]] || return 0

  # Broken = no site-packages for the Python the environment runs now. Not
  # "the lib/python3.N folder differs": uv's --reinstall adds the new folder
  # and leaves the old one behind, so a repaired environment holds both.
  runs="$("$env/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"
  if [[ -z "$runs" || ! -d "$env/lib/python$runs/site-packages" ]]; then
    built="$(find "$env/lib" -maxdepth 1 -name 'python3.*' -printf '%f\n' 2>/dev/null | sort -V | tail -1)"
    built="${built#python}"
    echo "environment built on Python ${built:-?}, its interpreter is now ${runs:-gone}"
    return 0
  fi

  pin="$(uv_pin "$pkg")"
  have="$(uv tool list 2>/dev/null | awk -v p="$pkg" '$1 == p { sub(/^v/, "", $2); print $2; exit }')"
  if [[ -z "$pin" ]]; then
    echo "not pinned in uv/tools.txt (uv has ${have:-?})"
  elif [[ "$have" != "$pin" ]]; then
    echo "pinned $pin, uv has ${have:-?}"
  fi
}

# Install a tool with mise. Usage: mise_install <command> [tool-name]
#
# For tools distros don't reliably carry (stylua, tree-sitter, bun). Gives
# pinned versions across machines and downloads binaries instead of compiling.
# pkg_upgrade <package>
#
# Upgrade a distro package that is installed but too old. Deliberately narrow:
# there is no general "keep everything current" here, because that is the
# system's job, not this repo's. It exists so a version floor can be satisfied
# by the package already on the machine instead of installing a second copy
# alongside it — Fedora 44 shipping neovim 0.12.4 while a stale box sat on
# 0.11.6 is the case that motivated it.
#
# Returns non-zero if the upgrade didn't happen or didn't help; the caller is
# expected to fall back.
pkg_upgrade() {
  local pkg="$1"

  case "$PM" in
    dnf)
      _sudo_prime_tty || return 1
      sudo dnf upgrade -y "$pkg" >/dev/null 2>&1 || return 1
      ;;
    *)   return 1 ;;
  esac
}

mise_install() {
  local cmd="$1" pkg="${2:-}" drift

  if command -v "$cmd" >/dev/null 2>&1; then
    # Present is not the same as current. When mise manages this tool here,
    # the version it runs comes from the GLOBAL config, which nothing but this
    # function writes. So a pin bumped in mise.toml would never reach a
    # machine that already had the tool, and "pull, make install" would leave
    # it on the old version while reporting ✅. That was the state until
    # 2026-11-09. See mise_global_drift.
    drift="$(mise_global_drift "$cmd" "$pkg")"
    if [[ -z "$drift" ]]; then
      echo "  ✅ $cmd"
      return 0
    fi
    echo "  ⬆️  $cmd: $drift"
  fi

  mise_install_forced "$@"
}

# The pinned "key@version" for a tool, from the repo's generated mise.toml.
# Empty if the tool isn't pinned there.
#
# Two names are tried because mise's registry name matches neither field of a
# deps.conf tool line consistently: `nvim neovim` is `neovim` to mise (the
# package field), while `tree-sitter tree-sitter-cli` is `tree-sitter` (the
# command) — `tree-sitter-cli` is cargo's and dnf's name and mise has no such
# entry, so the old `mise use -g "${pkg:-$cmd}@latest"` could never have
# installed it. tools/gen-mise.sh resolves the name against the registry and
# writes the winner here, so this just has to find it.
#
# The key may be backend-qualified ("aqua:neovim"), which is how
# gen-mise.sh picks a checksummed backend over a registry default that records
# none. The whole key is the spec: `mise use -g aqua:neovim@0.12.4`.
_mise_pin() {
  local cmd="$1" pkg="${2:-}" root key version
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  [[ -f "$root/mise.toml" ]] || return 0
  IFS=$'\t' read -r key version < <(_mise_toml_entries "$root/mise.toml" "$cmd" "$pkg")
  [[ -n "${key:-}" && -n "${version:-}" ]] && echo "${key}@${version}"
  return 0
}

# _mise_toml_entries <file> <cmd> [pkg]
#
# "key<TAB>value" for every [tools] entry in a mise config that names this
# tool, under either name, bare ("neovim") or backend-qualified
# ("aqua:neovim", or aqua's long form "aqua:neovim/neovim", matched on the
# name after the backend and any owner/). A value that is
# not a plain string (a table, an array) prints as "?", which never equals a
# pin and so reads as drift rather than being silently skipped.
_mise_toml_entries() {
  local file="$1" cmd="$2" pkg="${3:-}"
  [[ -f "$file" ]] || return 0
  awk -v a="${pkg:-$cmd}" -v b="$cmd" '
    /^[ \t]*\[/ { intools = ($0 ~ /^[ \t]*\[tools\][ \t]*$/); next }
    !intools || $0 !~ /=/ || $0 ~ /^[ \t]*#/ { next }
    {
      key = $0; sub(/[ \t]*=.*/, "", key); gsub(/^[ \t]+|"/, "", key)
      val = $0; sub(/^[^=]*=[ \t]*/, "", val); sub(/[ \t]+(#.*)?$/, "", val)
      if (val ~ /^"[^"]*"$/) gsub(/"/, "", val); else val = "?"
      name = key; sub(/^[^:]*:/, "", name); sub(/^.*\//, "", name)
      if (key == a || key == b || (key ~ /:/ && (name == a || name == b)))
        print key "\t" val
    }' "$file"
}

# The config `mise use -g` writes, resolved the way mise resolves it.
_mise_global_config() {
  echo "${MISE_GLOBAL_CONFIG_FILE:-${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}/config.toml}"
}

# mise_global_drift <cmd> [pkg]
#
# Empty when there is nothing to converge, otherwise a one-line reason. There
# is nothing to converge when the global config does not list the tool (mise
# does not manage it on this machine: the distro or another provider does, and
# tier 1 of docs/decisions/toolchain-policy.md says leave that alone), or when
# mise.toml pins no version for it.
#
# Drift is any global entry that is not exactly the pin, key and value: an old
# "latest" from before pins existed, a version the repo has since bumped, or a
# bare "neovim" left behind after the pin moved to "aqua:neovim". An
# exact entry whose version is not on disk is drift too, the stale-shim case
# `make status` calls mise-stale.
mise_global_drift() {
  local cmd="$1" pkg="${2:-}" spec key val n=0 other=""
  spec="$(_mise_pin "$cmd" "$pkg")"
  [[ -n "$spec" ]] || return 0
  command -v mise >/dev/null 2>&1 || return 0
  while IFS=$'\t' read -r key val; do
    [[ -z "$key" ]] && continue
    n=$((n + 1))
    [[ "$key@$val" == "$spec" ]] || other="${other:+$other, }$key=$val"
  done < <(_mise_toml_entries "$(_mise_global_config)" "$cmd" "$pkg")
  if [[ $n -eq 0 ]]; then
    # No global entry usually means another provider owns the copy on PATH.
    # Not when that copy is mise's own shim: with no global version, a shim
    # runs only where a mise.toml pins the tool, which is inside this clone,
    # so `make` (run from here) sees it working while every other directory
    # gets "No version is set for shim". Found 2026-12-14 with bun, which a
    # self-updating ~/.bun/bin copy had been covering for.
    [[ "$(command -v "$cmd" 2>/dev/null)" == */mise/shims/* ]] \
      && echo "a mise shim with no global version: it runs only inside the dotfiles clone"
    return 0
  fi
  if [[ -n "$other" ]]; then
    echo "global mise has $other, repo pins $spec"
  elif ! mise where "$spec" >/dev/null 2>&1; then
    echo "pinned $spec is not installed"
  fi
}

# The system library a mise tool's prebuilt binary links to and mise does not
# bring. mise runs node once to check it, so without libatomic the install
# itself fails, and only on a machine with no gcc: seen 2026-12-29 with node
# 26.15.1 on bare Fedora 45 and RHEL 9 images. Here and not in a node/deps.sh,
# because a section's deps.sh runs after its tools.
mise_system_libs() {
  case "$1" in
    node) rpm -q libatomic >/dev/null 2>&1 || pkg_install libatomic ;;
  esac
}

# mise_install_forced <cmd> [tool]
#
# mise_install without the `command -v` short-circuit, for when the command is
# present but not usable. `command -v` answers "does this exist", which is the
# right question almost everywhere and the wrong one when a distro ships a
# version too old to run the config — RHEL 9 EPEL's neovim 0.8.0 against a
# config that needs 0.12. The caller decides it's unusable; this just installs
# over it. Two callers: the version floor in nvim/deps.sh, and mise_install
# itself when mise_global_drift says the global config is not the pin.
mise_install_forced() {
  local cmd="$1" pkg="${2:-}" spec

  if ! command -v mise >/dev/null 2>&1; then
    echo "  ➡️  Installing mise..."
    pkg_install "mise" || curl -fsSL https://mise.run | sh
    export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
  fi

  command -v mise >/dev/null 2>&1 || { echo "  ⚠️  mise unavailable — skipping ${pkg:-$cmd}"; return 1; }

  mise_system_libs "$cmd" || return 1

  # Pinned wins. `@latest` is the fallback, not the default, and it announces
  # itself: an unpinned install is how two machines built a month apart ended
  # up with different software and nothing in the repo recording which.
  spec="$(_mise_pin "$cmd" "$pkg")"
  if [[ -z "$spec" ]]; then
    spec="${pkg:-$cmd}@latest"
    echo "  ⚠️  ${pkg:-$cmd} is not pinned in mise.toml — installing unpinned"
    echo "      (run 'make mise-lock' to pin it)"
  fi

  echo "  ➡️  Installing $spec via mise..."
  # -g so the tool is on PATH everywhere, not only inside this repo. The repo's
  # mise.toml is the source of the version; the global config is where it's
  # applied.
  # stderr is kept, and printed only when mise fails. The old `2>/dev/null`
  # here cost a full investigation (issue #12): the nvim-floor job went red
  # with "mise use -g neovim@... failed" and nothing else, when mise had said
  # exactly what was wrong -- GitHub's API returning 429 to an anonymous
  # runner. Silence on success is still right; mise's progress output is noise
  # in `make install`. Silence on failure is what hid the cause.
  #
  # Run from the repo root, so mise reads the repo's mise.lock and refuses a
  # download whose sha256 does not match it. `-g` only says where the version
  # is recorded. Verified 2026-11-09 with a tampered hash: from the repo root,
  # `mise use -g` fails "Actual: sha256:...". make already runs here, which
  # is why this held before, but a caller elsewhere would install unchecked.
  local err root key _val
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  if ! err="$(cd "$root" && mise use -g "$spec" 2>&1 >/dev/null)"; then
    echo "  ⚠️  mise use -g $spec failed"
    [ -n "$err" ] && printf '%s\n' "$err" | sed 's/^/      /'
    return 1
  fi
  # Retire any other global entry for the same tool, AFTER the new one is in,
  # so a failed install never leaves the machine with neither. Two entries
  # would both claim the same shim and leave which one runs to mise.
  while IFS=$'\t' read -r key _val; do
    [[ -z "$key" || "$key" == "${spec%@*}" ]] && continue
    (cd "$root" && mise unuse -g "$key" >/dev/null 2>&1) \
      || echo "  ⚠️  could not remove the old global entry '$key' (mise unuse -g $key)"
  done < <(_mise_toml_entries "$(_mise_global_config)" "$cmd" "$pkg")
  export PATH="$HOME/.local/share/mise/shims:$PATH"
}

# Ensure ~/.local/bin is on PATH for this process (uv/cargo bins).
ensure_local_bin_on_path() {
  if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    export PATH="$HOME/.local/bin:$PATH"
  fi
}
