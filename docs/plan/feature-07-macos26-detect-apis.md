# Feature 07 · macOS 26 detect APIs + accessBehavior

**Track:** Feature  **Order:** 7  **Status:** Shipped (accessBehavior core; async detect deferred to feature-07b)  **Depends on:** none

## Goal

Avoid the Tahoe pasteboard-privacy alert by learning a clip's shape without reading
bytes, and reading contents only for items the user keeps.

## Steps

> **Shipped (SDK-revised).** Against the real macOS 26.2 SDK, `accessBehavior` is a
> synchronous read-only property available at **15.4** (not 26.0), and the detect APIs
> (`detectPatterns` / `detectMetadata` / `detectValues`) are all `async throws` and
> pattern-based, not a synchronous UTI list. So the gate is **`if #available(macOS 15.4, *)`**
> (26 Tahoe enforces the prompt on the same code), the synchronous `types()` funnel stays the
> no-read shape-learning channel, and the async detect APIs are deferred to feature-07b. See
> `feature-07-macos26-detect-apis-detailed.md` for the locked design.

1. Reflect `accessBehavior` through a `pasteboardAccess` member on the
   `PasteboardSnapshotting` seam; `SystemPasteboardSnapshot` reads it behind
   `if #available(macOS 15.4, *)` (`.unknown` below). *(Shipped.)*
2. Short-circuit `CaptureCoordinator.handle` on `.alwaysDeny` (the `accessDenied` skip)
   before any byte read; `allow` / `ask` / `unknown` proceed and the OS owns the ask
   prompt. *(Shipped.)*
3. Keep the synchronous `types()` funnel (markers → denied-source → classifier) as the
   no-read shape-learning channel on every macOS version. *(Unchanged, already shipped.)*
4. Adopt the async `detectPatterns` / `detectMetadata` to enrich shape-learning without a
   read; never `detectValues` on the shape path (it reads and alerts). *(Deferred —
   feature-07b.)*

## Needs

No new entitlement. AppKit detect APIs (available 15.4+, enforced on 26).

## Find the detail

- `docs/feature-implementation.md` §5 (macOS 26 detect APIs)
- `docs/design.md` §0, §2.3, §3, §5.4 (capture pipeline, detect-before-read)
- code: `Capture/CaptureCoordinator.swift`

## Done when

- On Tahoe, a normal copy triggers at most the expected one-time per-app prompt.
- A disposable ≤50 LOC prototype confirms the no-byte-read path avoids the alert.
