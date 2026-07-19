# Fix 13 · Capture single-read snapshot (TOCTOU) + marker set

**Track:** Fix  **Order:** 43  **Status:** Done* (2026-07-05; user live pass optional, this is headless-verified)  **Depends on:** none (fix-12 recommended first, same area)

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

## Detail (2026-07-05)

Verified against the working tree (line refs current as of this section; re-locate by
symbol if they drift again).

**What is actually broken vs already correct:**

- Defect 1 confirmed. `SystemPasteboardSnapshot` (`PasteboardPoller.swift:27-56`) is a
  live proxy; `handle()` (`CaptureCoordinator.swift:153`) reads `types()` at 166, gates
  at 168-191, then reads content at 195 (`string(forType:)`) and in the loop at 221-246
  (`data(forType:)` per type), each a fresh live read, with no `changeCount` check
  anywhere. Two extra live re-reads exist beyond the plan's list: the deny-skip log at
  162 calls `snapshot.types()` a second time, and `noteFailure(.storeWriteFailed,
  snapshot.types())` at 366 re-reads types after all content reads.
- Defect 2 confirmed. The 195 text read is unconditional, and `utf8PlainText` is read
  TWICE for a text clip (string at 195, data again inside the loop).
- Defect 3 half-confirmed: the marker is missing from `PasteboardMarkers.swift:9-14`,
  but `NSPasteboard.PasteboardType.transient` DOES NOT EXIST in the SDK at all. Verified
  two ways on the current MacOSX.sdk: no transient pasteboard symbol in any AppKit
  header, and a compile probe (`let t: NSPasteboard.PasteboardType = .transient`,
  target arm64-apple-macos15.0) fails with "has no member 'transient'". CLAUDE.md
  section 6 names a symbol that is not in AppKit. D4 binds the reconciliation.
- Defect 4 half-confirmed: `writeToPasteboard` (`PasteCoordinator.swift:131-155`)
  already takes `pasteboard.changeCount` synchronously after the last set call, no
  await in between, so the count itself is race-free. The window is the actor hop
  AFTER it: `await onPasteboardWrite(count)` (paste at 104, copyToClipboard at 125)
  lands on the poller actor (`AppDelegate.swift:322` wires it to
  `poller.skipChangeCount`), and the poll loop (`PasteboardPoller.run`, 113-131) runs
  on that same actor off a timer. Between the MainActor write and the poller-actor
  insert, the loop can wake, read the live count, find no skip entry, and tick. Taking
  the count synchronously post-write does NOT close this; only pre-registration does
  (D5).

The decisions below are binding.

### D1. The frozen value: `FrozenPasteboardContent`, built inside `handle()`

1. New internal struct `FrozenPasteboardContent` declared in
   `Sources/CopyNestCore/Capture/CaptureCoordinator.swift`, above the actor:
   `changeCount: Int` (the value captured as the first statement of `handle()`),
   `types: [String]` (the ONE `types()` read, advertised order preserved),
   `payloads: [String: Data]` (each advertised type's bytes, read at most once,
   non-empty payloads only, matching today's `!payload.isEmpty` ref guard).
2. It is constructed by `handle()`, NOT by the poller. The poller must never pre-read
   payloads: that would read secret bytes before the marker gate and break the pinned
   zero-reads-before-gate tests (`testConcealedMarkerSkippedWithoutRead` and friends).
   The poller keeps passing the live `PasteboardSnapshotting` into the tick unchanged.
3. The `PasteboardSnapshotting` protocol and `SystemPasteboardSnapshot` stay as they
   are. The frozen struct wraps a single read pass over the injected snapshot; it does
   not replace the live proxy and does not conform to the protocol (nothing downstream
   needs the protocol shape).
4. Do NOT reuse `InMemoryPasteboardSnapshot` as the frozen type: its `types()` is
   `payload.keys` (unordered, would scramble `hashInput` order and so the dedupe MAC
   between two identical copies) and it cannot carry advertised types that have no
   data (the markers). It stays as the ScreenshotWatcher ingestion shim, unchanged.
5. After the struct is sealed, everything downstream consumes ONLY frozen fields plus
   the `text` local (D2.7); the only later `snapshot.` access is the D3 recheck. The
   `noteFailure(.storeWriteFailed, snapshot.types())` call maps to `frozen.types`.

### D2. Exact order in `handle()` (gate, then read once, then seal)

1. `let changeCount0 = snapshot.changeCount` as the FIRST statement.
2. `let types = snapshot.types()` exactly once; every later use, including every skip
   log, uses this list (kills the second `types()` read on the deny path).
3. No-read gates, current relative order kept: `.deny` access gate, marker gate,
   denied-source gate, `.ask` gate (+ `clearClipboardBlockIfNeeded` fall-through),
   then the `clipboardImageDisabled` gate MOVED UP here (it is type-only; today it
   sits after the text read and the classifier). Precedence change, intentional: a
   clip that is both classifier-droppable and image-disabled now skips as
   `.clipboardImageDisabled`, not `.classifierDrop`, and an image-disabled skip now
   costs zero content reads (today it costs one). Update any test pinning the old
   order deliberately.
4. Phase-1 read, gated (fixes defect 2): only if
   `types.contains(PasteboardUTI.utf8PlainText)`, read
   `snapshot.data(forType: utf8PlainText)` ONCE and decode with
   `String(data:encoding:.utf8)`. No `string(forType:)` call in the capture path
   anymore. For `public.utf8-plain-text` the decode is byte-equivalent to
   `string(forType:)` (the type's contract is UTF-8; invalid bytes yield nil either
   way), and the test `FakePasteboard.string` already decodes exactly this way.
   Empty data decodes to an empty string (matching today's `string()` result); the
   payload map stores non-empty data only (matching today's ref guard).
5. `classifier.classify(text:types:)` and the `.drop` check, same position as today
   (after the text read, before the other payload reads). Correction to this plan's
   step 1 wording: the classifier is NOT a no-read gate in current code, it takes the
   text; it stays a content gate. Running it before phase 2 keeps the dropped-clip
   read count at today's level (D6); consistency between what it judged and what is
   stored is guaranteed by the D3 recheck, and same-representation identity by
   read-once.
6. Phase-2 read loop: iterate `types` in advertised order exactly as today, with the
   same inline size policy (per-representation image oversize skip, whole-capture
   `.oversizedText` abort). For `utf8PlainText` reuse the phase-1 bytes from the map,
   never re-read (kills the double utf8 read). Every other advertised type gets ONE
   `data(forType:)` read. `refs`, `hashInput` (advertised order, so the dedupe MAC is
   byte-identical to today for identical content), `totalBytes`, `primary` are built
   from these same bytes.
7. Seal `FrozenPasteboardContent(changeCount: changeCount0, types: types,
   payloads: <the map>)`. The single `text` local (fix-11 D2 comment stays) is the
   one decode from phase 1; it feeds the classifier, `charCount`, `isSecretShaped`'s
   fragments, and the index (D-interactions below).
8. D3 recheck, immediately after the loop, BEFORE the empty/oversizedImage/
   unreadableImage evaluation and before the first await (`recentHash`). So a stale
   capture can post neither the req-3 advisory nor the req-4 action-needed notice.
   The mid-loop `.oversizedText` return stays where it is: it stores nothing and logs
   metadata only, so it needs no recheck.
9. Everything from the empty-check to `onCapture` runs unchanged, on frozen data.

### D3. changeCount re-validation and why it closes the window

1. Recheck: `guard snapshot.changeCount == changeCount0 else { ... }` on the LIVE
   injected snapshot (in production that is `NSPasteboard.general`; never
   `frozen.changeCount`, which is by definition the captured value). On mismatch:
   discard the ENTIRE capture. Store nothing, index nothing, post no notice, fire no
   `onCapture`; the next tick handles the new content.
2. Discard surfacing: add `case staleRead` to `SkipReason` and call
   `noteSkip(.staleRead, frozen.types, app: sourceAppName)`. This is metadata-only
   logging plus the `onSkip` hook; `AppDelegate`'s `onSkip` switch (283-288) hits
   `default: break`, so no notice can result, by construction. Add the `.staleRead`
   arm to the `LogMessage.skip` switch (`LogMessage.swift:82-99`, it is exhaustive)
   in the `.debug` group.
3. The window argument, for the reviewer: every supported mutation of an NSPasteboard
   (clearContents / writeObjects / a new declareTypes generation) increments
   `changeCount`, so content under one changeCount is immutable for honest writers.
   `changeCount0` is captured before the types read; the recheck runs after the last
   payload read. If any writer replaced the pasteboard anywhere in that span
   (marker-bearing secret included), the count differs and the whole capture is
   discarded, so the internal gap between the types read and the payload reads on the
   live proxy is fully closed by the single recheck at the end.
4. Residuals, stated so nobody oversells this: (a) Apple documents `changeCount` as
   incrementing on ownership change and "the first time" `addTypes` is called, so a
   same-owner SECOND `addTypes` that sneaks a marker in late may not bump the count.
   The nspasteboard.org convention requires markers to be written with the content,
   and real password managers do; a writer that marks late is out of contract and
   undetectable by any manager. (b) A lying lazy-data provider can serve different
   bytes per read under one changeCount. Read-once closes the part we own: the bytes
   the classifier judged ARE the stored bytes, because each representation is read
   exactly once and never re-read.
5. ScreenshotWatcher's `InMemoryPasteboardSnapshot` has a constant `changeCount`, so
   the recheck passes trivially on the ingest path. No change there.

### D4. Native transient marker: reconcile the docs, add no code

1. Do NOT add a native transient case: the symbol does not exist in AppKit (verified
   above), and inventing a raw string would be a fabricated skip type. The
   `org.nspasteboard.TransientType` case already in the enum is the only transient
   convention; no third-party raw strings are added in this fix.
2. Bind the explicit reconciliation instead of silent divergence: update CLAUDE.md
   section 6 (the marker bullet list and the `shouldStore` sample's
   `types.contains(.transient)` line) to record that `NSPasteboard.PasteboardType
   .transient` is not AppKit API (compile-verified against the macOS 15 target on the
   current SDK) and that the community TransientType is the transient marker. Mirror
   the same one-line correction in `docs/design.md` if it repeats the claim. This is
   the one place this fix touches docs outside `docs/plan/`.

### D5. Self-write race: pre-register, write, confirm

1. `PasteboardPoller` gains `beginSelfWrite()` (increments a new
   `selfWritesInFlight: Int`) and `endSelfWrite(_ count: Int)` (inserts `count` into
   `skipChangeCounts`, then decrements with a floor of zero so a bare registration,
   as in the existing poller test, stays valid). `skipChangeCount(_:)` is renamed to
   `endSelfWrite(_:)`; update the two call sites (`AppDelegate.swift:322`,
   `PasteboardPollerTests.swift:28`).
2. Poll loop change: right after the sleep, `if selfWritesInFlight > 0 { continue }`
   BEFORE reading `snapshot.changeCount`; `lastChangeCount` is not advanced during
   the window. The existing skip-set pruning stays as is.
3. `PasteCoordinator` gains an `onBeforePasteboardWrite: () async -> Void` init seam
   (default no-op, mirroring `onPasteboardWrite`). Both `paste()` and
   `copyToClipboard()` run: `await onBeforePasteboardWrite()`, then the synchronous
   `writeToPasteboard` (unchanged, count still taken in the same synchronous
   stretch), then `await onPasteboardWrite(count)` as the confirm. There is no throw
   or suspension between begin and end besides the end call itself, so the counter
   cannot leak; a counter (not a Bool) is used so two interleaved pastes cannot
   reopen the window when the first confirm lands.
4. `AppDelegate` wires `onBeforePasteboardWrite` to `poller.beginSelfWrite()` and
   `onPasteboardWrite` to `poller.endSelfWrite(count)`.
5. Why this shape: the preemption window is real (D-verification above), because
   registration needs a hop onto the poller actor while its timer loop runs
   concurrently with the MainActor write. Pre-registering the intent makes the loop
   refuse to tick across the write, and the confirm resolves exactly which count is
   ours: a real user copy that lands after our write bumps past the registered count
   and still ticks. Cost: capture is deferred by at most the duration of one paste
   write. Rejected alternatives: registering `changeCount + 1` before the write
   (assumes the write is exactly one increment and no interleaving writer), and
   stamping a CopyNest self-write pasteboard type (adds a nonstandard type other
   apps see, when the existing seams already reach the poller).

### D6. Read-count invariant (CLAUDE.md section 5)

1. Binding invariant: for every path, total content reads per changeCount must be
   less than or equal to today's, and each advertised representation is read at most
   once, and no unadvertised type is ever read. Expected counts, N = advertised
   representation count:
   text clip stored: today N+1 (string + N data, utf8 twice), new N.
   image-only clip stored: today N+1 (ungated utf8 string + N data), new N.
   classifier drop: today 1, new 1 (0 when utf8 is not advertised; today it was
   still 1).
   image-disabled skip: today 1 (the pre-gate text read), new 0.
   marker / deny / ask / denied-source skips: 0 today, 0 new.
2. A test pins the exact `contentReads` sequences (D7.4); the "at most one expected
   OS prompt per app" property holds a fortiori since reads only decrease and all
   reads for a tick stay within one changeCount generation.

### D7. Required tests (red first, each seen to fail)

All headless. The mutating fake goes in `CaptureCoordinatorTests.swift` next to the
existing fakes (1632-1675); poller tests in `PasteboardPollerTests.swift`; paste
ordering in `PasteCoordinatorTests.swift`. There is no PasteboardMarkersTests file;
marker behavior is pinned in `CaptureCoordinatorTests.swift` (no new marker test is
needed, D4 adds no code).

1. New `MutatingPasteboard` fake: settable types/data/changeCount plus an
   after-N-content-reads mutation hook. Test (a) marker-appears-late: starts as a
   plain utf8 clip, after the first content read swaps to a ConcealedType-marked
   secret and bumps changeCount; assert zero inserts, zero index adds, zero
   failures, last skip is `.staleRead`. Test (b) content-swap-late: same but types
   unchanged, bytes swapped, count bumped; same assertions. These are THE fix-13
   security pins.
2. Classified-equals-stored: a fake whose `data(forType:)` returns different bytes
   on every call WITHOUT bumping changeCount (the lying-provider case), plus a
   recording `ClassifierProtocol` fake; assert the text the classifier received
   equals the stored ref bytes (read-once makes them the same single read).
3. Zero reads before gates: extend the existing `ContentReadRecordingPasteboard`
   cases to cover the moved image-disabled gate (`contentReads == []`) alongside the
   existing marker/deny/ask pins.
4. Read-count pin (D6): `ContentReadRecordingPasteboard` grown to serve real bytes;
   assert exact sequences: `["data(utf8)", "data(rtf)"]` for a stored two-rep text
   clip (no `string(...)` entry, utf8 once), no utf8 read for an image-only clip,
   `["data(utf8)"]` for a classifier drop.
5. Native-transient: no test (no code change; D4 is docs).
6. Self-write never re-captured: in `PasteboardPollerTests.swift`, with
   `MutableSnapshot`: `beginSelfWrite()`, bump the count (the write landing while
   the loop is awake), assert no tick across the window (inverted expectation);
   `endSelfWrite(newCount)`, still no tick for that count; a further bump ticks.
   In `PasteCoordinatorTests.swift`, extend the `EventRecorder` ordering tests:
   `["begin", "write", "end", "hide", "keystroke"]` for paste,
   `["begin", "write", "end"]` for copyToClipboard, and the existing
   `ChangeCountRecorder` test asserts begin preceded the recorded count.
7. Stale discard is silent: assert `onFailure` never fires and `onCapture` never
   fires for a discarded capture (folded into test 1 assertions).

### Interactions and downstream notes

- fix-11 / feature-17: the single `text` local (decoded once from the frozen utf8
  bytes) is what feeds `classify`, `charCount`, `SecretMaskPolicy.storedFragments`
  (both the dedupe-bump and fresh-insert paths, the F2b post-suspension recompute
  unchanged), and `SearchIndex.normalizedEntryText` for the index add. After this
  fix there is no second source of text anywhere in `handle()`, which is exactly the
  fix-11 invariant made structural.
- OCR: `ocrCandidate` already reads bytes from the stored refs (frozen bytes); no
  change.
- fix-14 (deny-source): its gate already runs in the D2.3 no-read block; the frozen
  shape is unaffected.
- fix-15 (pause): gate the whole tick before D2.1 (or stop the poller); no reads, no
  frozen value built while paused. Shape unaffected.
- fix-16 (dedupe): the MAC input is assembled from `frozen.payloads` in
  `frozen.types` order; any dedupe rework consumes `FrozenPasteboardContent` and
  must not add re-reads.
- fix-19 (oversized-sibling): the per-representation size policy lives inside the
  D2.6 read loop; sibling-selection changes adjust which reps enter the frozen map,
  keeping reads bounded at one per representation. The struct shape needs no change
  for any of these.
