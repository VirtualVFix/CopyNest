# Feature 06 · Paste transform engine

**Track:** Feature  **Order:** 6  **Status:** Done (2026-06-13, see PROGRESS.md; App Store 2.5.1 distribution note in findings.md)  **Depends on:** none

## Goal

Reshape a clip just before it pastes (the headline case: strip the whitespace a web
console injects so code pastes in its original shape). UI triggers are in U7 and the
panel; this plan is the engine.

## Steps

1. Add a `JSContext`-based engine plus built-in Swift transforms (trim whitespace,
   strip rich text, smart→straight quotes, JSON pretty/minify, base64, URL decode).
   Pure string in, string out.
2. Sandbox the context: no `require`, filesystem, network, or `process`; a ~200 ms
   watchdog interrupts a runaway script.
3. Add a transform store with per-source-app auto-apply rules (match on the captured
   `sourceBundleID`).
4. Hook the engine into the paste path; run on decrypted text at paste time only,
   output never persists, the stored clip stays the original.
5. Skip credential / concealed items by default. Imported scripts start disabled.

## Needs

No new permission. `JavaScriptCore` is in-process and sandbox-safe; no shell-out.
App Store: guideline 2.5.2 applies, defused per `feature-implementation.md` §4.

## Find the detail

- `docs/feature-implementation.md` §8 (Paste transform) + the flow diagram, §4 risk
- `docs/ui/ux-design.html` #12, `docs/ui-design.md` §13
- code (new): `Transform/TransformEngine.swift`, `Transform/TransformStore.swift`;
  paste path in `Panel/HistoryPanelViewModel.swift`, `Security/PasteCoordinator.swift`

## Done when

- A transform cleans a clip on paste; history still holds the original.
- A runaway script is interrupted; credential items are never transformed.
