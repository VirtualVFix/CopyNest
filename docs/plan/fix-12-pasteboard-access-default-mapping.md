# Fix 12 · Pasteboard accessBehavior .default mapping

**Track:** Fix  **Order:** 42  **Status:** Planned  **Depends on:** feature-07 (accessBehavior core), ui-15 (defer gate)

## Why

`PasteboardAccess.swift:32` maps `NSPasteboard.AccessBehavior.default` (the normal
"user never chose" state) to `.ask`, and since ui-15 the coordinator treats `.ask`
as a hard skip that posts `clipboardAccessNeeded`
(`CaptureCoordinator.swift:181-187`). The mapper's own comments
(`PasteboardAccess.swift:16, 22-25`) and the pinning test
(`PasteboardAccessTests.swift:30-40`) still describe `.ask` as a proceed value, so
code and spec disagree. Consequence if stock macOS 15.4+ reports `.default`: every
tick skips, the "Grant access" click (`AppDelegate.swift:518-522`) triggers no OS
prompt, and capture is permanently dead behind a stuck notice (2026-07-04 audit,
capture finding 2).

**Decision taken (user can veto): proceed on `.default`.** Capture works
pre-enforcement; on enforcement-enabled systems the OS shows its own one-time
per-app prompt at first read. `.alwaysDeny` still short-circuits, and a genuine
ask-equivalent state keeps the defer gate.

## Steps

1. **Verify on a live 15.4+ machine first**: what `accessBehavior` reports on stock
   config, and with `EnablePasteboardPrivacyDeveloperPreview` on. Record the matrix
   in the detailed plan; it decides step 2's exact mapping.
2. Remap `.default` to a proceed value (e.g. `.unknown`), keeping `.alwaysDeny` →
   `accessDenied` skip and `.alwaysAsk` (if the OS reports it) → defer gate.
3. Reconcile the comments and `PasteboardAccessTests` with the actual coordinator
   semantics (test asserts `.default` proceeds, `.alwaysDeny` skips, ask defers).
4. Resolve a stuck `clipboardAccessNeeded` notice when the effective behavior
   transitions to proceed (same edge-trigger pattern fix-06 used).

## Needs

- No new permissions; this is about when the OS's own prompt appears.
- Security note (CLAUDE.md §5/§6): keep detect-then-read intact; proceeding on
  `.default` must not add content reads before the marker checks (fix-13 owns the
  read discipline).
- Test-first: mapping matrix, skip-vs-proceed per behavior, notice resolution edge.

## Find the detail

- `Sources/CopyNestCore/Capture/PasteboardAccess.swift`
- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:151-188`
- `Sources/CopyNestApp/AppDelegate.swift:518-522`
- `Tests/CopyNestCoreTests/PasteboardAccessTests.swift`
- CLAUDE.md §5 (pasteboard privacy), ui-15 ledger entry

## Done when

- On a machine reporting `.default`, capture runs and at most the expected one-time
  OS prompt appears; `.alwaysDeny` still skips before any byte read.
- No stuck permission notice after behavior transitions; tests pin the matrix.
- `swift build` + `swift test` green; live matrix recorded in the detailed plan.
