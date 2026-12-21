# dotfiles/Makefile
#
# Dotfiles + nvim monorepo. Fedora and RHEL (dnf).
# Every target is idempotent — safe to re-run.
#
# Everything this repo installs or links is declared in deps.conf. This file
# does not know what a "bash" or an "nvim" is; it reads sections from the
# manifest. Adding a program means adding a section there, not editing here.
#
#   make install              pull this clone and its plugins, then install
#                             everything enabled in deps.conf
#   make install nvim         pull this clone, then one section (repeatable)
#   make link                 symlinks only — no sudo, no network
#   make config               choose this machine's sections and plugins
#   make check                verify what's enabled is actually present
#
# To skip a tool, comment it out in deps.conf. There is no flag. To skip a section
# on one machine, `make config`.

SHELL := /bin/bash
.DEFAULT_GOAL := help

# make(1) spawns a non-interactive, non-login shell, which never reads .bashrc —
# so tool directories that only .bashrc puts on PATH are invisible here. Without
# this line the check target reports false MISSINGs for anything installed by
# cargo, bun, uv or mise.
export PATH := $(HOME)/.local/bin:$(HOME)/.local/share/mise/shims:$(HOME)/.cargo/bin:$(HOME)/.bun/bin:$(HOME)/.dotnet/tools:$(PATH)

UNAME := $(shell uname -s)
# make's own functions split their argument on whitespace, so $(abspath) and
# $(dir) cannot survive a path with a space in it: every later
# $(DOTFILES_DIR)/lib/... would resolve to /lib/... and `make help` would die
# before printing anything.
#
# CURDIR is set by make itself and never passes through a make function, so it
# survives the space. The trade is that this Makefile must be run from its own
# directory or via `make -C <dir>` (which sets CURDIR), not `make -f <path>`
# from somewhere else -- which is how it is invoked everywhere in this repo and
# in its docs.
#
# Every USE has to be quoted too, for the same reason cd did: an unquoted
# $(DOTFILES_DIR) in a recipe is two arguments.
DOTFILES_DIR := $(CURDIR)

# Sections come from the manifest, not from this file.
#
# Through lib/manifest.sh rather than a local sed, so one parser decides what a
# section is.
SECTIONS := $(shell bash -c 'source "$(DOTFILES_DIR)/lib/manifest.sh" && manifest_sections')

# Section names passed on the command line (`make install nvim`) are arguments,
# not targets, so they get a no-op rule to stop make complaining.
#
# This MUST be an allowlist of real section names, not a blocklist of known
# targets: with filter-out, every goal that wasn't listed — help, sync, shell,
# update, sections — got a stub rule that silently overrode the real one, which
# is why `make help` printed "overriding recipe for target 'help'".
ARGS := $(filter $(SECTIONS),$(MAKECMDGOALS))
$(eval $(ARGS):;@:)

# --------------------------------------------------------------------------- #
#  Targets                                                                     #
# --------------------------------------------------------------------------- #

# EVERY target belongs here, not just the ones that have bitten. A target that
# shares a name with a file or directory makes make answer "'<name>' is up to
# date" and run nothing -- a target that silently does nothing is worse than
# one that errors. `windows` did exactly that against the old windows/
# directory, and `lint` had the same latent bug.
#
# CI asserts this list stays complete, because the failure is invisible until
# a path happens to share a target's name.
.PHONY: help install link check status plugins lint sync prune test shell sections config mise-lock media $(SECTIONS)

# One recipe line, not twelve, because lib/sgr.sh has to be sourced in the same
# shell that uses it — make runs each recipe line in its own.
#
# The escapes sit OUTSIDE awk's format specifiers, so %-12s still pads the
# target name alone and the columns land exactly where they did before. They
# are also empty unless stdout is a WezTerm terminal; see lib/sgr.sh.
help: ## Show this help
	@source "$(DOTFILES_DIR)/lib/sgr.sh"; \
	source "$(DOTFILES_DIR)/lib/tty.sh"; \
	body=$$( \
	  echo ""; \
	  awk -v b="$$SG_B" -v r="$$SG_R" -v o="$$SG_OFF" \
	      'BEGIN {FS = ":.*##"} /^[a-zA-Z_-]+:.*##/ \
	       {printf "  %smake %-12s%s %s%s\n", b, $$1, r, $$2, o}' $(MAKEFILE_LIST); \
	  echo ""; \
	  printf "  %sSections (from deps.conf):%s %s\n" "$$SG_B" "$$SG_OFF" "$(SECTIONS)"; \
	  printf "%s    make install nvim        install just that section%s\n" "$$SG" "$$SG_OFF"; \
	  printf "%s    make link bash           link just that section's config%s\n" "$$SG" "$$SG_OFF"; \
	  printf "%s    make check nvim          verify just that section%s\n" "$$SG" "$$SG_OFF"; \
	  echo ""; \
	  printf "%s  To skip a single tool, comment it out in deps.conf.%s\n" "$$SG" "$$SG_OFF"; \
	  printf "%s  To choose this machine's sections and plugins: make config%s\n" "$$SG" "$$SG_OFF" \
	); \
	echo ""; \
	tty_banner "$$SG_B" "$$SG_OFF" "dotfiles — $(UNAME)" "$$body"

sections: ## List sections declared in deps.conf
	@echo "$(SECTIONS)" | tr ' ' '\n'

# The files in ~/.config/dotfiles: which sections and plugins this machine has,
# and its fonts and colors. Adds what is new in the repo and keeps every line of
# yours: a section you commented out stays out, a font you picked stays picked.
# At a terminal this is a screen to choose on (lib/picker.sh). `make install` and
# `make link` do the same first, and open the screen only when there is something
# to decide: a first install, or a section that is new here.
config: ## Choose this machine's sections and plugins
	@$(PICKER) picker_config

# Plugins (lib/plugins.sh) ride along only when NO section is named: `make
# install nvim` means this repo's [nvim] and nothing else, and a plugin's
# sections are not this repo's to name. `make link` links plugins already
# cloned but never clones one -- it promises no network.
PLUGINS := source "$(DOTFILES_DIR)/lib/plugins.sh" &&
PICKER := source "$(DOTFILES_DIR)/lib/picker.sh" &&

# Pulls first: this clone and every plugin forward, without losing work (the
# rules are in lib/update.sh), or this clone alone when sections are named. Then
# it runs itself again, so the rest runs the Makefile the pull just brought in;
# DOTFILES_PULL_REPORT, the pull's lines for the summary, marks that second run.
#
# Then it links the whole repo (before any sudo or network step), then runs each
# section's tools, platform fixups, post steps and verification together. A
# failing step never stops the other sections: full output is written to
# ~/.local/state/dotfiles/install.log, and every failure, change and manual
# action is printed together at the end (exiting non-zero on any failure).
#
# The question of what to install comes before all of it, and stopping there stops
# everything: hence one shell, and the `exit`.
install: ## Pull, link config + install tools (optionally: make install <section>...)
	@if [ -z "$${DOTFILES_PULL_REPORT+set}" ]; then \
	  report=$$(mktemp); \
	  ( source "$(DOTFILES_DIR)/lib/update.sh" && $(if $(ARGS),update_repo "$(DOTFILES_DIR)",update_all) ) | tee "$$report"; \
	  DOTFILES_PULL_REPORT=$$report exec $(MAKE) --no-print-directory -C "$(DOTFILES_DIR)" install $(ARGS); \
	fi; \
	first=0; \
	$(if $(ARGS),:,( $(PICKER) picker_first_install ) && first=1; ( $(PICKER) picker_install ) || exit); \
	source "$(DOTFILES_DIR)/lib/run.sh"; \
	install_ui_init; \
	trap 'install_ui_cleanup; rm -f "$$DOTFILES_PULL_REPORT"' EXIT; \
	install_ui_classify_output dotfiles pull pull 0 "$$DOTFILES_PULL_REPORT"; \
	DOTFILES_FETCH_SUBMODULES=1 run_install $(ARGS) || exit; \
	$(if $(ARGS),:,( $(PLUGINS) plugins_fetch && plugins_run install ) || true); \
	install_ui_render_summary; rc=$$?; \
	[ "$$first" = 0 ] || ( $(PICKER) picker_offer_theme ); \
	exit $$rc

link: ## Symlink config only — no sudo, no network, nothing installed
	@$(if $(ARGS),:,$(PICKER) picker_link)
	@bash "$(DOTFILES_DIR)/install.sh" $(ARGS)
	@$(if $(ARGS),:,$(PLUGINS) plugins_run link || true)

check: ## Verify enabled tools are present (optionally: make check <section>...)
	@source "$(DOTFILES_DIR)/lib/run.sh" && run_check $(ARGS) || true
	@$(if $(ARGS),:,$(PLUGINS) plugins_run check || true)

# One row per section, then what is wrong with the command that fixes it, in the
# same style as `make install`. Reads only: it never changes the machine.
#   ✗  the machine is not what deps.conf says
#   ⚠  it is, and something still needs you: a bypassed pin, a clone behind
#   ·  worth knowing, nothing to fix
# Name a section, or set VERBOSE=1, to see every link and tool in it.
status: ## Sync status: is the machine what deps.conf says? (declared vs. actual)
	@source "$(DOTFILES_DIR)/lib/status.sh"; \
	status_ui_init; \
	trap 'status_ui_cleanup' EXIT; \
	status_all $(ARGS) || true; \
	$(if $(ARGS),:,( $(PLUGINS) plugins_run status ) || true); \
	status_render || true

plugins: ## Clone + install the plugins in ~/.config/dotfiles/plugins
	@$(PLUGINS) plugins_fetch && plugins_run install

# No file list here either — tools/lint.sh holds it, and .githooks/pre-commit
# and the CI job call the same script. This is the whole-tree sweep, which is
# what CI runs; the hook passes only what is staged.
lint: ## Run shellcheck over every shell source (same check CI runs)
	@bash "$(DOTFILES_DIR)/tools/lint.sh"

sync: ## Install/update nvim plugins + parsers (headless)
	@$(MAKE) -C "$(DOTFILES_DIR)/nvim" sync

# `mise prune` is two unrelated jobs behind one name: it prunes tracked
# configuration links AND unused tool versions. The config half runs first and
# needs no confirmation; the tool half prompts. So in any non-interactive
# context — a script, this Makefile, CI — bare `mise prune` does the config
# half, prints "pruned configuration links", removes nothing, and looks like it
# worked. That is not a flag worth remembering under pressure, so it lives here
# instead. Shows what will go, then does it.
prune: ## Remove superseded mise tool versions (shows them first)
	@command -v mise >/dev/null 2>&1 || { echo "mise not installed — nothing to prune"; exit 0; }
	@if [ -z "$$(mise ls --prunable 2>/dev/null)" ]; then \
		echo "no superseded mise versions"; \
	else \
		echo "superseded versions:"; \
		mise ls --prunable | sed 's/^/  /'; \
		mise prune --tools -y; \
	fi

# deps.conf declares the tool set; this derives the version pins from it and
# turns them into a checksummed, per-platform lockfile. Same arrangement as
# nvim/lsp-servers: one authored file, one generated file, CI asserting both
# still agree. Run after adding or removing a mise-provided tool, or to bump.
mise-lock: ## Regenerate mise.toml from deps.conf and refresh mise.lock
	@bash "$(DOTFILES_DIR)/tools/gen-mise.sh"
	@cd "$(DOTFILES_DIR)" && mise lock

# Needs Xvfb, which deps.conf does not install; tools/media/record.sh says why.
media: ## Record the demo clips (CLIPS="tabs nvim" for only those)
	@bash "$(DOTFILES_DIR)/tools/media/record.sh" $(CLIPS)

test: ## Run the Lua unit tests (no plugins, no network)
	@command -v nvim >/dev/null 2>&1 || { echo "nvim not installed — skipping"; exit 0; }
	@# Logs go to $TMPDIR: inside Claude's sandbox /tmp and ~/.local/state are
	@# read-only, and nvim would drop its log in the working tree instead. -n: no
	@# swap files, which go in ~/.local/state too.
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/lsp_servers_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-test.txt" || { echo "tests failed"; exit 1; }
	@# The keymap counter writes keymap-usage.json: a fresh scratch state dir each run.
	@XDG_STATE_HOME=$$(mktemp -d) NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/usage_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-usage-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-usage-test.txt" || { echo "usage tests failed"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/keymaps_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-keymaps-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-keymaps-test.txt" || { echo "keymap tests failed"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/plugins_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-plugins-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-plugins-test.txt" || { echo "plugin list and nvim-pack-lock.json disagree"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/plugins_sync_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-plugins-sync-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-plugins-sync-test.txt" || { echo "plugin sync tests failed"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/web_formatters_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-web-formatters-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-web-formatters-test.txt" || { echo "choosing Biome or prettier failed"; exit 1; }
	@# The modules behind :FindReplace, :Copy, :PasteImage and :OilGit, and the
	@# predicate altfont and theme share. They need git, rg and fd.
	@for spec in findreplace copy pasteimg oilgit filebuf; do \
		NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
			-c "luafile $(DOTFILES_DIR)/nvim/tests/$${spec}_spec.lua" -c "qa!" 2>&1 \
			| tee "$${TMPDIR:-/tmp}/dotfiles-$$spec-test.txt"; \
		grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-$$spec-test.txt" || { echo "nvim/tests/$${spec}_spec.lua failed"; exit 1; }; \
	done
	@# The two readers of ~/.config/dotfiles/theme.conf. Both set XDG_CONFIG_HOME
	@# to a scratch directory themselves, so neither sees this machine's picks.
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/theme_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-theme-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-theme-test.txt" || { echo "nvim's theme.conf reader failed"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/icons_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-icons-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-icons-test.txt" || { echo "nvim's icon set reader failed"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless --cmd "set runtimepath+=$(DOTFILES_DIR)/nvim" \
		-c "luafile $(DOTFILES_DIR)/nvim/tests/wezterm_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-wezterm-nav-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-wezterm-nav-test.txt" || { echo "nvim's wezterm navigation failed"; exit 1; }
	@NVIM_LOG_FILE="$${TMPDIR:-/tmp}/dotfiles-nvim.log" nvim --clean -n --headless \
		-c "luafile $(DOTFILES_DIR)/wezterm/tests/theme_spec.lua" -c "qa!" 2>&1 \
		| tee "$${TMPDIR:-/tmp}/dotfiles-wezterm-theme-test.txt"
	@grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-wezterm-theme-test.txt" || { echo "wezterm's theme.conf reader failed"; exit 1; }
	@# A misspelled setting is silent in daily use (see the top of wezterm.lua). ls-fonts
	@# is the command that reports one, and it exits 0 either way, so read what it says.
	@if command -v wezterm >/dev/null 2>&1; then \
		out=$$(WEZTERM_CONFIG_CHECK=1 wezterm --config-file "$(DOTFILES_DIR)/wezterm/wezterm.lua" ls-fonts 2>&1 >/dev/null); \
		if grep -q ERROR <<<"$$out"; then echo "$$out"; echo "wezterm rejects wezterm.lua"; exit 1; fi; \
		echo "wezterm accepts wezterm.lua"; \
	else \
		echo "wezterm not installed — skipping the config check"; \
	fi
	@# LSP servers: only meaningful once they're installed, so skip rather than fail
	@if command -v bun >/dev/null 2>&1 && [ -d "$(DOTFILES_DIR)/nvim/lsp-servers/node_modules" ]; then \
		bun "$(DOTFILES_DIR)/nvim/lsp-servers/verify.ts" | tee "$${TMPDIR:-/tmp}/dotfiles-lsp.txt"; \
		grep -q "ALL PASS" "$${TMPDIR:-/tmp}/dotfiles-lsp.txt" || { echo "lsp handshake failed"; exit 1; }; \
	else \
		echo "lsp servers not installed — skipping handshake test"; \
	fi

# --------------------------------------------------------------------------- #
#  Misc                                                                        #
# --------------------------------------------------------------------------- #

# `sudo chsh`, not a bare `chsh`, which asks for the USER'S password through PAM:
# a second prompt, beside the sudo one that everything else here uses.
shell: ## Set default shell to bash
	@current=$$(getent passwd $$USER 2>/dev/null | cut -d: -f7); \
	if echo "$$current" | grep -q bash; then \
		echo "Already using bash ($$current)"; \
	else \
		echo "Current shell: $$current"; \
		echo "Switching default shell to /bin/bash (sudo):"; \
		sudo chsh -s /bin/bash "$$USER"; \
		echo "Done. Log out and back in to use bash."; \
	fi
