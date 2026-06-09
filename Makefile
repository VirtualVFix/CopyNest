# CopyNest build entry point.
#
# Single source of truth for every build / run / test variant. VS Code tasks
# (.vscode/tasks.json), CI, and the UI-automation skill all call these targets
# instead of re-spelling the underlying swift / xcodebuild commands. Run `make`
# (or `make help`) to list them.
#
# Local, developer-only configuration lives in `.env` (gitignored; copy it from
# `env.example`). The variables are loaded below and exported into the recipe
# environment, so they affect these build/run steps only -- never a shipped
# build. Use plain `KEY=value` lines (Make syntax: no quotes, no spaces around =).
-include .env
export

# Code signing for the .app targets: when DEVELOPMENT_TEAM is set (in .env) build
# signed with it; otherwise compile-check unsigned so no Apple team is required.
SIGN := $(if $(strip $(DEVELOPMENT_TEAM)),CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM=$(strip $(DEVELOPMENT_TEAM)),CODE_SIGNING_ALLOWED=NO)
XCODEBUILD := xcodebuild -project CopyNest.xcodeproj -scheme CopyNest

.PHONY: help build build-release build-tests test run run-capture project open app app-release xcbuild clean

help: ## List the available targets
	@echo "CopyNest build targets (see env.example for the .env variables):"
	@grep -E '^[a-zA-Z0-9_-]+:.*## ' $(firstword $(MAKEFILE_LIST)) | awk 'BEGIN{FS=":.*## "}{printf "  make %-14s %s\n", $$1, $$2}'

# --- SwiftPM: libraries + executable -----------------------------------------

build: ## Debug build of the libs + CopyNestApp (swift build)
	swift build

build-release: ## Optimized release build, no DEBUG flag (swift build -c release)
	swift build -c release

build-tests: ## Compile everything including the test bundles, without running
	swift build --build-tests

test: ## Run the full test suite (swift test)
	swift test

# --- Unbundled smoke run: debug, no Info.plist / entitlements / LSUIElement ---

run: ## Run CopyNestApp unbundled. Honors .env (e.g. COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE)
	swift run CopyNestApp

# The history panel is screenshot-excluded by default (security, design 6.5). This
# passes the DEBUG-only opt-in flag explicitly so UI automation can capture it; the
# same is achieved by COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE=1 in .env (then `make run`).
# A release build ignores the flag entirely.
run-capture: ## Run with the history panel made screenshot-able (DEBUG only)
	swift run CopyNestApp --debug-allow-screen-capture

# --- Signed .app via the generated Xcode project -----------------------------

project: ## Generate CopyNest.xcodeproj from project.yml (needs: brew install xcodegen)
	./scripts/generate-project.sh

open: project ## Generate the project and open it in Xcode
	open CopyNest.xcodeproj

app: project ## Build the .app (Debug). Signed if DEVELOPMENT_TEAM is set in .env, else unsigned
	$(XCODEBUILD) -configuration Debug $(SIGN) build

app-release: project ## Build the .app (Release). Signed if DEVELOPMENT_TEAM is set, else unsigned
	$(XCODEBUILD) -configuration Release $(SIGN) build

xcbuild: app ## Alias for `app` (kept for the copynest-ui-automation skill)

clean: ## Remove .build and the generated Xcode project
	rm -rf .build CopyNest.xcodeproj
