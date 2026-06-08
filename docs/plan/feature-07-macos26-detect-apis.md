# Feature 07 · macOS 26 detect APIs + accessBehavior

**Track:** Feature  **Order:** 7  **Status:** Planned  **Depends on:** none

## Goal

Avoid the Tahoe pasteboard-privacy alert by learning a clip's shape without reading
bytes, and reading contents only for items the user keeps.

## Steps

1. Fork the read in `CaptureCoordinator` behind `if #available(macOS 26.0, *)`.
2. On 26+, call `detectPatterns` / `detectValues` to inspect types, then read
   contents only when storing an item.
3. Read `accessBehavior` to reflect the user's per-app choice.
4. Keep the legacy read on macOS 15.0–15.3.

## Needs

No new entitlement. AppKit detect APIs (available 15.4+, enforced on 26).

## Find the detail

- `docs/feature-implementation.md` §5 (macOS 26 detect APIs)
- `docs/design.md` §0, §2.3, §3, §5.4 (capture pipeline, detect-before-read)
- code: `Capture/CaptureCoordinator.swift`

## Done when

- On Tahoe, a normal copy triggers at most the expected one-time per-app prompt.
- A disposable ≤50 LOC prototype confirms the no-byte-read path avoids the alert.
