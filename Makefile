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

.PHONY: help build build-release build-tests test run run-capture build-signed run-signed dev-cert dev-cert-remove project open app app-release xcbuild clean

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

run: ## Run CopyNestApp unbundled; signs with DEV_SIGN_ID when that cert exists (else ad-hoc). Honors .env
	swift build
	@$(SIGN_IF_PRESENT)
	"$(DEV_BIN)"

# The history panel is screenshot-excluded by default (security, design 6.5). This
# passes the DEBUG-only opt-in flag explicitly so UI automation can capture it; the
# same is achieved by COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE=1 in .env (then `make run`).
# A release build ignores the flag entirely.
run-capture: ## Run with the history panel made screenshot-able (DEBUG only); signs when DEV_SIGN_ID exists
	swift build
	@$(SIGN_IF_PRESENT)
	"$(DEV_BIN)" --debug-allow-screen-capture

# The plain `make run` binary is ad-hoc signed, so its code hash changes on every
# build. The master key (ai.copynest.MasterKey) lives in the login keychain with an
# ACL bound to the creating binary, so after a rebuild macOS no longer recognizes the
# caller and re-prompts ("enter login keychain password / Always Allow") each launch.
# Signing the binary with a STABLE self-signed identity fixes that: after one Always
# Allow the ACL keeps matching across rebuilds. Dev-only; never touches a shipped build.
#
# One-time setup: create a self-signed Code Signing certificate named like DEV_SIGN_ID.
#   Keychain Access > Certificate Assistant > Create a Certificate
#   Name: CopyNest Dev   Identity Type: Self Signed Root   Certificate Type: Code Signing
# Override the name with DEV_SIGN_ID in .env if you used a different one.
DEV_SIGN_ID ?= CopyNest Dev
DEV_BIN := .build/debug/CopyNestApp
DEV_ENTITLEMENTS := scripts/dev-codesign.entitlements

# The one codesign invocation shared by every signed path (SIGN_IF_PRESENT and build-signed), so the
# flags / entitlements stay in one place.
CODESIGN_DEV = codesign --force --sign "$(DEV_SIGN_ID)" --entitlements "$(DEV_ENTITLEMENTS)" "$(DEV_BIN)"

# Sign the just-built DEV_BIN with the stable dev identity IF that cert exists; otherwise run
# ad-hoc and warn that the master-key Keychain prompt may return. Keeps every run path quiet for
# devs who ran `make dev-cert`, without breaking a fresh checkout or CI with no cert. Shared by
# `run` and `run-capture`; build-signed / run-signed hard-require the cert instead.
SIGN_IF_PRESENT = security find-identity -p codesigning | grep -qF "$(DEV_SIGN_ID)" \
	&& $(CODESIGN_DEV) \
	|| echo "note: no '$(DEV_SIGN_ID)' code signing cert; running ad-hoc -- the master-key Keychain prompt may return. Run 'make dev-cert' to silence it."

# IMPORTANT: the SwiftPM/linker stamps a FRESH ad-hoc signature on every relink, and
# an ad-hoc signature's designated requirement is a per-build cdhash -- so the login-
# keychain ACL on the master key never matches twice and macOS re-prompts each build.
# Signing with the fixed DEV_SIGN_ID cert gives a STABLE `identifier + leaf cert` DR, so
# the ACL keeps matching. This must be the LAST step before launch on EVERY run path
# (plain `make run`, `swift run`, the bare binary, and a Cmd+B build all revert it to
# ad-hoc). build-signed is shared by run-signed AND the VS Code debugger preLaunchTask.
# get-task-allow (DEV_ENTITLEMENTS) keeps LLDB able to attach after the re-sign.
build-signed: ## swift build + sign with DEV_SIGN_ID (stable identity, debuggable). Used by run-signed and the debugger
	@# No -v: a self-signed cert is untrusted (CSSMERR_TP_NOT_TRUSTED) so -v hides it, but
	@# codesign signs with it fine (trust gates verification, not signing).
	@security find-identity -p codesigning | grep -qF "$(DEV_SIGN_ID)" || { \
		echo "error: code signing identity '$(DEV_SIGN_ID)' not found."; \
		echo "Run 'make dev-cert' to create it (or set DEV_SIGN_ID in .env to one you have)."; \
		exit 1; }
	swift build
	$(CODESIGN_DEV)

run-signed: build-signed ## Build, sign, and run unbundled so the Keychain stops re-prompting (dev only)
	"$(DEV_BIN)"

dev-cert: ## One-time: create the self-signed DEV_SIGN_ID code signing cert for run-signed
	./scripts/make-dev-cert.sh

dev-cert-remove: ## Remove (revoke) the self-signed DEV_SIGN_ID cert + key + trust setting created by dev-cert
	@security find-identity -p codesigning | grep -qF "$(DEV_SIGN_ID)" || { \
		echo "No '$(DEV_SIGN_ID)' code signing identity found. Nothing to remove."; exit 0; }
	@# Drop the code-signing trust setting first (best-effort; needs the cert file before delete).
	-@f=$$(mktemp); security find-certificate -c "$(DEV_SIGN_ID)" -p > "$$f" 2>/dev/null \
		&& security remove-trusted-cert "$$f" 2>/dev/null; rm -f "$$f"
	security delete-identity -c "$(DEV_SIGN_ID)" "$$HOME/Library/Keychains/login.keychain-db"
	@echo "Removed code signing identity + trust for '$(DEV_SIGN_ID)'. Next 'make run' reverts to ad-hoc signing."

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
