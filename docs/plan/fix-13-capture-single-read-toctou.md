# Fix 13 · Capture single-read snapshot (TOCTOU) + marker set

**Track:** Fix  **Order:** 43  **Status:** Planned  **Depends on:** none (fix-12 recommended first, same area)

## Why

2026-07-04 audit, capture findings 1, 4, 8, 9. `SystemPasteboardSnapshot` is a live
proxy, not a snapshot: every `types()`/`string()`/`data()` call re-reads
`NSPasteboard.general`. `CaptureCoordinator.handle()` checks markers against one
`types()` read (`CaptureCoordinator.swift:163`), then reads content at lines 190
and 217 with no `changeCount` re-validation:

1. **TOCTOU:** a password manager writing a ConcealedType-marked secret between the
   marker check and the content read gets its secret stored as a normal previewable,
   indexed row. The classifier can also judge different text than what is stored.
2. **Ungated read:** `snapshot.string(forType: utf8PlainText)` at line 190 is
   issued even when the type list does not advertise plain text (extra content
   access, wider race window).
3. **Missing marker:** Apple's native `NSPasteboard.PasteboardType.transient` is
   not in the skip set (`PasteboardMarkers.swift:9-14`); CLAUDE.md §6 requires it.
4. **Self-write race:** `PasteCoordinator` registers `skipChangeCount` after the
   pasteboard write (`PasteCoordinator.swift:84-89`); a poll tick in between
   re-captures the re-placed clip.

## Steps

1. Capture `changeCount` at tick time. Gather `types()` once, run all no-read gates
   (markers, denied source, access behavior, classifier-on-types) against that one
   list.
2. Read each advertised payload exactly once into an immutable in-memory snapshot;
   classification and storage use the same bytes. Gate the plain-text read on the
   advertised type list.
3. After the reads, compare the pasteboard's `changeCount` to the captured value;
   on mismatch, discard the whole capture (the next tick handles the new content).
4. Add the native `.transient` type to `PasteboardMarker` (confirm the SDK constant
   at the macOS 15 target; if unavailable, reconcile CLAUDE.md §6 explicitly
   instead of silently diverging).
5. Close the self-write race: register `skipChangeCount` atomically with the write
   (take the post-write `changeCount` inside the same pasteboard transaction, or
   pre-register and confirm), so a tick between write and registration cannot
   re-capture.

## Needs

- No new permissions. This is THE capture skip path (CLAUDE.md §6): secret-safety
  tests first, and the red step must be seen to fail.
- Test-first: a fake pasteboard that mutates types/content between calls proves the
  stale capture is discarded; zero content reads before gates (existing
  read-recording fake, `CaptureCoordinatorTests.swift:12-53`, extended); native
  transient skip; one read per representation per changeCount.
- Keep the "at most one expected OS prompt per app" property (§5): total reads per
  change must not increase.

## Find the detail

- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:151-258`
- `Sources/CopyNestCore/Capture/PasteboardPoller.swift:27-55, 101-128`
- `Sources/CopyNestCore/Models/PasteboardMarkers.swift`
- `Sources/CopyNestCore/Security/PasteCoordinator.swift:84-89`
- CLAUDE.md §5 (detect-then-read), §6 (markers)

## Done when

- A mid-handle pasteboard change can never store content that skipped the gates
  (pinned by the mutating-fake test); classification and stored bytes are the same
  snapshot.
- Native transient marker skips; self-write is never re-captured.
- `swift build` + `swift test` green.
