# Fix 14 · Deny-list source attribution (org.nspasteboard.source)

**Track:** Fix  **Order:** 44  **Status:** Done (2026-07-23; declared read gated to proceed paths, review findings folded)  **Depends on:** fix-13 (snapshot shape)

## Why

2026-07-04 audit, capture finding 3. Source attribution uses
`NSWorkspace.shared.frontmostApplication` sampled when the poll tick fires
(`AppDelegate.swift:1029-1043`), up to ~1s after the copy at the idle rate, and the
coordinator never consults the `org.nspasteboard.source` entry already present in
the type list (`CaptureCoordinator.swift:170-173` checks only the sampled bundle
id).

Failure scenario: a deny-listed password manager (`Settings.swift:72-79`) copies
from the background (auto-type helper, global-hotkey copy) while Safari is
frontmost, or the user Cmd-Tabs inside the poll latency. The clip passes the
`deniedBundleIDs` check, the secret is stored, and the row carries a wrong
`sourceBundleID`, which later drives per-source transform rules
(`AppDelegate.swift:864`) and the activity log.

## Steps

1. In the fix-13 snapshot, read the `org.nspasteboard.source` value (it is a
   declared type; reading it is not user-content access, but do it inside the same
   snapshot pass).
2. Deny check against BOTH the pasteboard-declared source and the
   frontmost-sampled bundle id; either match skips, before any content read.
3. When a declared source is present, prefer it for the row's `sourceBundleID` /
   `sourceAppName`; fall back to the frontmost sample otherwise. Note the residual
   limit in the doc: apps that declare no source and copy from the background can
   still be misattributed (inherent to `NSPasteboard`).

## Needs

- No new permissions. Security-critical (CLAUDE.md §6): the deny list is the
  belt-and-suspenders for managers that fail to set ConcealedType.
- Test-first: denied declared-source with a different frontmost app skips with zero
  content reads; declared source wins attribution; absent source falls back.

## Find the detail

- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:170-173`
- `Sources/CopyNestApp/AppDelegate.swift:1029-1043, 864`
- `Sources/CopyNestCore/Models/Settings.swift:72-79` (default deny list)
- nspasteboard.org convention (CLAUDE.md §6); fix-13 snapshot

## Done when

- A deny-listed app's background copy is skipped even when another app is
  frontmost; attribution prefers the declared source; both pinned by tests.
- `swift build` + `swift test` green.
