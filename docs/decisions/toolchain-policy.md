# Toolchain policy: one provider per tool, chosen by rule

**Status:** adopted 2026-11-07. Screening section is open.
**Applies to:** `deps.conf`, `lib/status.sh`, `.github/dependabot.yml`.

## The rule

Every `tool` line answers one question: **whose release stream do you want for this
tool?** There are three answers, tried in this order.

1. **The distro's, unpinned (`pkg`).** The default. Security fixes arrive as the
   distro's backports, into the version it already ships. Pinning would block exactly
   those fixes, and apt and dnf do not keep old versions around to pin to anyway. The
   cost is accepted: the version differs between Fedora, RHEL and Ubuntu.
2. **Upstream's, pinned (`mise`, recorded in `mise.toml` + `mise.lock`).** Only when a
   caller needs a version the distros don't reliably ship (nvim 0.12 against Ubuntu's
   0.9.5), or when no distro carries the tool at all (`qsv`, `stylua`,
   `lua-language-server`), or when the distro's security fixes are measured to arrive weeks
   late for a tool that runs a project's code (`node`, numbers in [`bun.md`](bun.md)). The
   result is the same version on every machine, with a verified checksum.
3. **Something else (`uv`, `cargo`, `manual`).** Only when neither of the above can
   do the job. Examples: uv's distro build has `self update` compiled out; `theme` is built from
   this tree; tree-sitter has to compile against RHEL 9's glibc 2.34.

A fallback after `||` must name the machine or condition that needs it, in a comment
above the line.

`deps.conf` already followed this rule before this file was written. Every chain that is
not `pkg`-first carries its own reason (`[bash]`'s header, nvim, tree-sitter, uv).
This file states the rule those comments were each applying, so the next tool is
placed by the rule rather than by analogy with a neighbor.

**"I'd like the same version everywhere" is not "a caller needs this version".** The
first draft of this policy moved `fzf` and `tree-sitter` to mise for uniformity, and both
moves were wrong. `fzf` has no caller with a version need (`AGENTS.md`, the fzf
convention), and tree-sitter's `pkg||cargo||mise` order is the RHEL glibc case. Uniformity
is tier 2's *side effect*, not its entry criterion.

## Why mise, rather than a curl installer per tool

Measured 2026-11-09 against `fedora:44` and AlmaLinux 9.8 + EPEL (the work box's
point release): no distro in the fleet ships `bun`, `qsv`, `stylua` or
`lua-language-server`. RHEL 9 also lacks `eza`, `uv` and `ruff`, and its neovim is
0.8.0 against a 0.12 floor. Something has to install those, and the question is
only what.

A curl installer per tool would work, and mise is still the better answer, because
of what each curl line would lose:

- **The pin.** Most installers fetch latest. Pinning means a different flag or URL
  per tool, scattered across `deps.sh` files.
- **The checksum.** `curl | sh` runs whatever the server returns at that moment.
  `mise.lock` records a sha256 per platform, so a swapped release fails to install.
  That is the supply-chain half of the reason this repo pins anything. It holds only
  for backends that write a hash. Until 2026-11-09 neovim was locked through
  mise's registry default, a vfox plugin, which records a URL and no hash, so the
  one binary this repo depends on most was the one installed unchecked.
  `tools/gen-mise.sh` now pins such a tool under its `aqua:` backend
  (`"aqua:neovim/neovim"`, the same upstream tarball; the long form because
  Renovate cannot look up the short one, see `mise_key`), and `--check` fails CI if
  any tool in `mise.lock` lacks a linux-x64 sha256. Verified with a tampered hash:
  `mise use -g` from the repo root refuses it.
- **One update route.** A bump is one line in `mise.toml` and `make mise-lock`, and
  Renovate can open that PR. Curl installers each have their own story: `bun
  upgrade`, `uv self update`, nothing at all for qsv.

mise is itself one curl install, so the trade is **one trusted installer in exchange
for many, and the tools become data**. It stays small on purpose: the tier-2 tools
above, and nothing the distro already serves well.

## Applying a bump: pull, then `make install`

The workflow this repo is for is: a PR bumps a version, every machine pulls and
runs `make install`, and that machine now runs the bumped version. For mise tools
that did not hold until 2026-12-08. The 2026-11-09 fix below was right but unreachable:
`provider_install`, which `make install` calls, stopped at `command -v` first, and CI
tested `mise_install` directly. Before that fix, `mise_install` stopped at `command -v`, and the
version a mise tool runs comes from the *global* mise config, which only
`mise_install` writes. The Alienware's still said `neovim = "latest"`,
`qsv = "latest"` and `lua-language-server = "latest"`, from before pins existed.
Inside the repo the repo's `mise.toml` overrode them, which is why `make status`
(run from the repo) looked clean.

Now, when the global config lists a tool, `mise_install` compares the entry with
the pin. Any difference (value, backend key, or the pinned version missing from
disk) runs `mise use -g <pin>` from the repo root, so `mise.lock` is enforced. It
then retires the old entry with `mise unuse -g`, after the new one is in. A tool
the global config does not list is left alone: mise does not manage it on that
machine, and tier 1 says the distro's copy is fine. `make status` reports the same
comparison as `off pin`.

That leaves a gap on a mise-**first** chain, where a caller does want the pinned version:
the distro's copy satisfies `mise||pkg`, and nothing installs the pin. Since 2026-12-15
`make status` says so (`⚠ pin bypassed`) when the version running is not the pin. It is
not drift, because the chain allows it, and `make install` does not change it, because
which copy to keep is your call. `manual` is exempt: naming it accepts an installer that
updates itself.

What `make install` applies, by lane:

| Lane | Applied by `make install` |
| --- | --- |
| mise tools | yes, as above |
| `nvim/lsp-servers` (bun) | yes, `bun install --frozen-lockfile` on every run |
| `nvim/nvim-pack-lock.json` | yes, `make -C nvim sync` checks out the pinned commits |
| `theme` | yes, `cargo install --locked --path` |
| distro packages | no: tier 1, the distro's own upgrade (`dnf upgrade`) |
| uv | no: `uv self update` |
| uv tools (ruff, ty, sqruff) | yes, `uv tool install --reinstall` at `uv/tools.txt`'s pin |

uv is the exception that proves the rule. Its own installer is preferred over both
mise and `pkg` because only that build can `uv self update` (see `[uv]`).

The tools uv installs are pinned like mise's: `uv/tools.txt` holds one `name==version`
per uv tool in `deps.conf` (CI checks the two lists match), and Renovate's
`pip_requirements` manager bumps it on the mise schedule. Unpinned, each machine kept
whatever was newest on its first install; on 2026-12-14 ty was 1.4.0 on one and 0.0.114
on the other. `uv_install` also rebuilds an environment that a distro Python upgrade
broke (`uv_tool_drift`, lib/pkg.sh), because `uv.toml`'s `python-preference = "system"`
builds every tool on Fedora's Python, and Fedora moves it a minor version a year.

## dnf: one key, never the file

`max_parallel_downloads=10` on every machine with dnf, set by `bash/deps.sh` through
dnf's own setter (`dnf config-manager setopt` on dnf5, `--save --setopt` on dnf4).
That edits the one key in place. CI asserts every other line of `dnf.conf` survives on
both dnfs, which matters on the work box, whose `dnf.conf` is not this repo's to
rewrite. `make status` reports the *effective* value, as dnf resolves it after any
drop-in.

It lives in `[bash]` rather than in a section of its
own. That section would have no link and no tool, and no machine would opt out of this anyway.

## What is not a provider

**linuxbrew.** `pkg` means dnf, and `pkg_detect` never answers brew (it reached brew
only on a machine with neither apt nor dnf, until 2026-11-21). `provider_of` disagreed: it
answered `pkg` for any `Cellar` path, a leftover from when macOS made brew the system
package manager. Found on the Alienware's WSL guest, 2026-11-07: 11 declared tools,
five of them present *only* as Homebrew copies, all reading `✓ pkg`.

Now:

- a linuxbrew copy reports as `brew`, and no declaration accepts it;
- `manual`'s wildcard does not absorb it. zoxide was `pkg||manual` then, and was the
  one tool still green.

CI asserts both.

**Order matters when removing it: remove linuxbrew first, then `make install`.** The
reverse order looks safer and does nothing, because every installer short-circuits on
`command -v`, and the brew copies answer it. Removed from the Alienware 2026-11-09. The
inventory is in `~/.local/state/dotfiles/homebrew-removed-2026-11-09.txt` there.

`bash/bashrc` used to evaluate `brew shellenv` where a brew binary existed, which
*prepends* linuxbrew to PATH. No machine in the fleet needs brew, so that went in the
same change that dropped apt (2026-11-21, [`windows-wsl.md`](windows-wsl.md)).

## Known mismatches, not fixed here

- **shellcheck.** CI installs apt's (`ubuntu-latest`), while a machine runs the distro's, or
  mise's pin where dnf cannot install it (`pkg||mise`). A script can lint clean locally and
  fail in CI when the two versions disagree on a rule. One version for both would
  mean the mise pin in CI and on the machines. Open.
- **ruff on the Alienware** is a standalone binary in `~/.local/bin` that is neither a
  uv tool nor a package. `make status` reports it. That is machine state, not repo state.

## Vulnerability screening (open)

GitHub's advisory database covers 12 language ecosystems and **no** deb or rpm
packages, so tier 1 above can never raise a Dependabot alert. That is the trade the
rule makes on purpose: the distro's security stream is tier 1's screen.

| Lane | Screened by | State |
| --- | --- | --- |
| `nvim/lsp-servers/yarn.lock` (bun's tree, regenerated) | Dependabot | working — see `.github/dependabot.yml` |
| the TUIs' `Cargo.lock` | Dependabot, in roest1/theme-tui, roest1/github-tui, roest1/services-tui and roest1/tasks-tui | working, monthly version PRs there |
| GitHub Actions | Dependabot | working |
| `mise.toml` / `mise.lock` | Renovate (`renovate.json`), version bumps only | configured; needs the Renovate GitHub app on the repo. No advisory database covers these as CLI tools |
| distro packages | the distro | `dnf updateinfo --security` / `apt list --upgradable` |
| `nvim/nvim-pack-lock.json` | the `nvim-plugin-update` skill (`.claude/skills/`): an agent reads every plugin diff and opens one PR | runs weekly, Mondays 9am America/New_York, as a cloud scheduled task (`trig_01TZVRuojNLhdHrLjWtF9Wp2`, Opus 5.5) since 2026-12-03; prompt, settings and why it is not a local timer: `scheduled-task.md` beside the skill. It clones `main`, so the skill it follows is the one merged there. No advisory database exists; pinned commits plus that reading are the mitigation. Real only since 2026-11: the lazy.nvim lockfile before it was untracked, and every install updated to the newest commits |

Every version PR, from either bot or the plugin skill, waits for a release to
be 7 days old (`COOLDOWN_DAYS` in the skill's `candidates.lua` lists the one
exemption so far, scaled_markdown.nvim, and why;
`cooldown` in `dependabot.yml`, `minimumReleaseAge` in `renovate.json`, and
`SERVER_COOLDOWN` for `make -C nvim servers`). Security updates are exempt from
Dependabot's cooldown. Renovate touches only `mise.toml`, so the two bots never
propose the same bump. A Renovate PR that bumps `mise.toml` without
regenerating `mise.lock` fails `gen-mise.sh --check` until `make mise-lock`
runs on its branch. Hosted Renovate treats `mise lock` as an unsafe execution,
so expect to do that by hand.

Proposed, not decided:

- **`make audit`**, run locally on each machine: `syft` inventories installed packages
  and the Go/Rust libraries compiled into binaries; `grype` checks that inventory against
  distro trackers and NVD. It is the only lane that sees tier 1 and the libraries
  inside `fzf` and `gh`. The cost is two more tools in `deps.conf`.
- **Dependency submission of mise tools as PURLs (package URLs).** Rejected for now. Of
  the eight tools, only four map to an ecosystem GitHub tracks (`stylua`, `tree-sitter`
  and `qsv` as cargo, `fzf` as Go), and advisories against whole CLI programs are rare.
