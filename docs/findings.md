# Findings

Non-obvious things learned while working on CopyNest: tradeoffs, gotchas, and
"watch out for this" notes that aren't bugs and don't belong in a plan. Add a dated
entry when you discover something a future change would otherwise trip over. Keep
the security lens: if a finding touches clipboard data, say so.

## Findings

### The transform watchdog uses a PRIVATE JavaScriptCore symbol: a 2.5.1 distribution decision, not a code fix (2026-06-13)

feature-06's ~200 ms runaway-script abort uses `JSContextGroupSetExecutionTimeLimit`,
which is exported by the JavaScriptCore binary but declared ONLY in WebKit's private
`JSContextRefPrivate.h` (the macOS SDK doesn't ship it). CopyNest re-declares the exact
prototype in the `CJSCPrivate` C shim and links it. The shim's signature was verified
byte-for-byte against WebKit's real declaration (return type, param order, the
`bool (JSContextRef, void*)` callback), so there's no ABI risk.

The catch is distribution, not correctness: private-API use is an App Store **Guideline
2.5.1** rejection vector (Apple's static binary scan sees the undefined symbol). This is
SEPARATE from the 2.5.2 "downloaded code" concern the plan and `feature-implementation.md`
§4 already addressed. The security review surfaced it; it was a conscious call, not an
oversight.

**Recommendation (recorded, not yet actioned):** distribute as Developer ID / notarized,
which keeps the App Sandbox but isn't gated by 2.5.1 — the natural fit for a clipboard
security tool. The current watchdog is the strongest *technical* option, so keep it.
If the Mac App Store becomes a hard requirement, swap the JS watchdog for a public-API
cooperative interrupt (a `Task` timeout that abandons the JS worker thread; weaker, leaks
that thread on a true `while(true)` until process exit) BEHIND the `TransformEngine` seam
so nothing else changes. Do NOT remove the `CJSCPrivate` shim without that replacement in
place: a JS transform with no watchdog can hang the paste path.

Files: `Sources/CJSCPrivate/`, `Sources/CopyNestCore/Transform/TransformEngine.swift`,
`Package.swift`, `docs/feature-implementation.md` §4.

Security: positive (the watchdog prevents a runaway user script from hanging the app);
the only open item is the distribution-channel decision above.

### One paste-targeting test is order-dependent: `NSRunningApplication.current.processIdentifier` is -1 under `--filter` (2026-06-13)

`PasteCoordinatorTests.testOwnProcessFrontmostDoesNotClobberPreviousTarget` passes
in the full `swift test` run but FAILS when run alone via `--filter`. In a filtered
test process `NSRunningApplication.current.processIdentifier` resolves to `-1`, so
the coordinator's "don't re-activate ourselves" guard (which compares against our
own pid) misfires. Pre-existing, surfaced during ui-07 test work, not caused by it.
Not fixed (the assertions are out of that change's scope). If you touch this test:
guard the case on `NSRunningApplication.current.processIdentifier >= 0` (skip when
the env can't report a real pid) rather than trusting the comparison. Lesson: a
test that reads live process/AppKit state can pass in aggregate and fail in
isolation; don't assume `--filter` green/red matches the full-suite result.

Files: `Tests/CopyNestCoreTests/PasteCoordinatorTests.swift`,
`Sources/CopyNestCore/Security/PasteCoordinator.swift` (`rememberActiveApp` own-pid guard).

Security: none. Test-harness environment dependence only; the guard itself is correct in the real app.

### Guard security state at the data entry point, not at one caller (2026-06-13)

feature-05's review caught a near-miss: `onAppear()` guarded `!isLocked`, but
`AppDelegate.refreshPanelIfNeeded` (the capture tick) calls `reload()` directly,
so a clipboard copy during the locked pre-auth window quietly repopulated
decrypted previews behind the lock screen. The state existed, the guard existed,
but it lived at one of several callers. The fix put `guard !isLocked` at the top
of `reload()` itself, covering every present and future caller.

Rule of thumb: when a published security flag (`isLocked`,
`isMaskedForRecording`) is supposed to suppress a data operation, the guard
belongs in the method that performs the operation, not in the UI paths that
happen to trigger it today. The fix-02 expiry gate got this right by living in
the QUERY (`notExpiredCondition`); the lock guard now follows the same shape.

Files: `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` (`reload()`),
`Sources/CopyNestApp/AppDelegate.swift` (`refreshPanelIfNeeded`).

Security: directly relevant; the miss broke the "locked implies wiped"
invariant (plaintext previews in memory behind the lock screen, not rendered).

### The recording detector's heuristic has known blind spots; tune it with live evidence, not guesses (2026-06-13)

`ScreenRecordingDetector` decides "a recording is active" from `CGWindowList`
owner names AND `kCGWindowSharingState != .none`. Found during the feature-04
audit, deliberately NOT changed (loosening the AND trades false negatives for
false positives, and only a live pass can tell which way to lean):

- The hint list misses CleanShot entirely, and the Zoom hint is "ZoomShare"
  while a normal Zoom screen-share's window owner is typically "zoom.us".
- `kCGWindowSharingState` describes whether a window's content is offered to
  other apps; it is not a reliable proxy for "this app is recording". A
  recorder's own control windows can report `.none`, so the AND-condition can
  suppress a true positive.
- The detector polls every 2 s for the app's whole lifetime, even with no panel
  open. Cheap but nonzero; gating on panel visibility is a candidate
  optimization if battery ever matters.

The pure decision is now unit-testable (`detect(windows:)` seam, feature-04).
Any hint-list or condition change should come with a live QuickTime/⇧⌘5/Zoom
verification and new cases on that seam.

Files: `Sources/CopyNestCore/Security/ScreenRecordingDetector.swift`,
`Tests/CopyNestCoreTests/ScreenRecordingDetectorTests.swift`.

Security: directly relevant; a missed detection leaves clip previews visible in
a recorded/shared screen (the panel window itself is still capture-excluded via
`sharingType`, so the exposure is on OTHER capture paths the window exclusion
doesn't cover, e.g. a phone camera or a future non-excluded surface).

### The search index is a second home for clip text: every delete path must prune it (2026-06-13)

feature-03's `SearchIndex` holds decrypted (non-secret) clip text in memory. The
store's delete paths forward removals to it (capture purge/capacity via
`CaptureCoordinator`, row delete and panel-open purge via `AppDelegate`, lock via
`wipe()`), but **`ClipStore.deleteAll` (Clear History) does not** — it has zero
call sites today, so nothing is wrong yet. Whoever wires Clear History MUST also
`wipe()` the index (or forward the ids), or freshly-cleared content stays
content-searchable in memory until the next lock or relaunch. There's an inline
doc comment on `deleteAll`; this entry is the second tripwire.

General rule this locks in: the index is a cache of gated reads, never an
authority (FTS ids only ever FILTER the gated `recent(now:)` rows), so a stale
entry can't make anything visible. Pruning is memory hygiene, not visibility —
but for Clear History, the hygiene IS the feature.

Files: `Sources/CopyNestCore/Storage/SearchIndex.swift`,
`Sources/CopyNestCore/Storage/ClipStore.swift` (`deleteAll`),
`Sources/CopyNestApp/AppDelegate.swift`.

Security: directly relevant; clipboard text retention after a user asked to
clear it would break the "under the user's control" promise.

### SwiftUI `.onDisappear` does not fire when a window orders out (2026-06-13)

Hiding the panel via `orderOut(nil)` keeps the SwiftUI hosting view installed in
the window, so `.onDisappear` never fires. Any "panel just hid" reaction must hook
the window, not the view. fix-03 added `PanelWindow.onHide`, called at the end of
`hide()`; because every dismiss path funnels through `hide()` (X/⎋ via `onClose`,
paste success, `lockNow`, and the `resignKey()` click-away that never reaches
AppDelegate), one callback covers them all. Use that hook for future hide-time
cleanup instead of sprinkling per-call-site code; the click-away path is the one
everybody forgets.

Files: `Sources/CopyNestUI/Panel/PanelWindow.swift`,
`Sources/CopyNestApp/AppDelegate.swift`.

Security: indirectly relevant. fix-03 uses the hook to cancel the pending expiry
reload so no timer outlives a hidden panel.

### Scheduling work at exactly `expires_at` loops, because visibility is `>=` (2026-06-13)

fix-02's expiry gate keeps a row visible while `expires_at >= now` (paired
deliberately with `purgeExpired`'s `<` so filter and purge agree at the boundary).
So a reload scheduled for exactly `expires_at` still sees the row and re-derives
the same fire date forever. fix-03's expiry reload therefore fires at
`expires_at + expiryReloadSlack` (0.1 s), strictly past the boundary. If you ever
schedule anything off a TTL boundary, land past it; do not "fix" the loop by
flipping the predicate to `>`, which would break the locked filter/purge pairing
(`testRowExpiringExactlyNowIsStillVisible`).

Files: `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`,
`Sources/CopyNestCore/Storage/HistoryQuery.swift`.

Security: the slack only delays the row's disappearance by 0.1 s; visibility and
pasteability are still gated by the query predicate the whole time.

### `@Published` fires in willSet: never re-read the property in its own Combine sink (2026-06-12)

`@Published` publishes the new value in the property's `willSet`, before the stored
property is updated. So a subscriber that reads `self.theProperty` synchronously gets
the OLD value. This bit the category filter: a `CombineLatest(...).sink { _, _ in self.refilter() }`
where `refilter()` read `self.activeFilter` filtered by the previous value, so the
list lagged one click. See [`fixes.md`](fixes.md) for the full fix.

Rules of thumb:
- In a sink subscribed to `$x`, use the value the publisher delivers
  (`sink { x in ... }`), not `self.x`.
- A `.debounce` / `.receive(on:)` between the publisher and the sink hides this bug,
  because the deferred delivery happens after `willSet` completes. That's why the
  debounced `searchText` worked while the un-debounced `activeFilter` didn't. Don't
  rely on that accident.
- Test the live publisher path, not just the method it calls. The filtering logic was
  tested through `reload()` (which reads settled values), so the willSet bug slipped
  through. The regression test primes the pipeline, then changes the input once.

Files: `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`.

Security: none. Pure view-model state timing.

### Relative-time strings are static now, not live (2026-06-12)

`Text(date, style: .relative)` is a live timeline view: SwiftUI re-renders it on a
timer so "2 minutes ago" updates on its own. The new `RelativeTimeFormat.age` /
`.remaining` return a plain `String` computed once at render time. So row times no
longer tick. They refresh only when the view re-renders: the panel reopens, the list
refilters, or the selection moves.

This is fine for the ⌥⌘V panel because it's ephemeral (opens, you act, it closes).
If a long-lived surface ever needs the time to tick (a pinned always-on strip, say),
wrap the `Text` in a `TimelineView(.periodic(...))` and recompute inside it. Don't
reach for a per-row `Date()` timer.

Files: `Sources/CopyNestCore/Models/RelativeTimeFormat.swift`,
`Sources/CopyNestUI/Panel/HistoryRowView.swift`,
`Sources/CopyNestUI/Panel/QuickStripView.swift`.

Security: none. Formatter only reads timestamps, never clipboard content.

### Selection styling lives in three places (2026-06-12)

There is no single "selected row" style. The blue treatment is spread across:
- the 3pt left accent bar, `HistoryRowView.selectionIndicator` (removed 2026-06-12),
- the row background tint `Color.accentColor.opacity(0.12)` in `HistoryPanelView`,
- the quick-strip cell border/background `Color.accentColor.opacity(0.5)` in
  `QuickStripView`.

Anyone changing how selection looks has to touch all three or they drift. The state
itself is clean (`HistoryPanelViewModel.selectedID` → `isSelected` per row); only the
rendering is scattered. Worth centralizing into one modifier if selection styling
changes again.

### No shared time/duration formatter existed before (2026-06-12)

Until 2026-06-12 every time display used SwiftUI's built-in `.relative` style inline;
there was no shared helper. `RelativeTimeFormat` (CopyNestCore) is now the one place
that owns the format and the "ago" vs bare-countdown distinction. Route any new time
display through it instead of adding another inline formatter, so the panel doesn't
drift back to mixed styles.

### SQLCipher under GRDB 7 + SPM needs a GRDB fork; `PRAGMA key` silently no-ops otherwise (2026-06-14)

For feature-10 (whole-DB encryption). macOS's system `libsqlite3` has no
`SQLITE_HAS_CODEC`, and the standard `groue/GRDB.swift` SPM product links that system
SQLite. So `PRAGMA key` against the default build compiles AND runs but does NOTHING:
the file stays plaintext. A passing build is not proof of encryption. The only proof is
a ciphertext test: write a canary string, then confirm via `xxd`/`grep` that the on-disk
file has neither the canary nor the `SQLite format 3` header, that a wrong/no key fails
with `SQLite error 26 (file is not a database)`, and (negative control) that the stock
system-SQLite build leaves the canary visible.

A 2026-06-14 worktree spike PROVED a working path: link the official Zetetic
`sqlcipher/SQLCipher.swift` SPM package (a signed Universal XCFramework, codec +
CommonCrypto + FTS5 retained) under a GRDB fork that uncomments the maintainer's
`// GRDB+SQLCipher:` lines in GRDB's own `Package.swift` (swaps the `GRDBSQLite`
system-library target for the SQLCipher one). The fork keeps the `GRDB` product name, so
app code is a drop-in. Use the raw-key form `PRAGMA key = "x'<64 hex>'"` for the 256-bit
Keychain key (skips PBKDF2). The shared `dbQueue` means one key call covers all readers;
the in-memory `SearchIndex` is unaffected (keyless DBs stay ordinary SQLite). SE-0450
package traits will remove the fork once GRDB's upstream supports them. SQLCipher CE is
BSD-3-Clause (GPL-compatible; bundle its notice in Acknowledgements). Full recipe + the
A/B/C fork-strategy decision in `docs/plan/feature-10-sqlcipher-detailed.md`. Always add a
`validateSQLCipher()` guard so a mis-linked codec-less build fails loudly instead of
silently storing cleartext.

Files (when built): `Sources/CopyNestCore/Storage/ClipStore.swift` (the `prepareDatabase`
seam), `Package.swift`.

Security: this is the at-rest encryption of ALL metadata (schema, indexes, the dedupe
HMAC, PII/PrimaryType labels, timestamps, source app). The silent-no-op trap is the
dangerous part: without the ciphertext test you could ship believing the DB is encrypted
when it is plaintext.

### The Logs "newest row" tiebreak is a random UUID, so synchronous back-to-back events can order wrong (2026-06-28)

`LogStore` orders by `timestamp DESC, id DESC` (and `LogsViewModel.buildTimeline` /
`newestEntry` tiebreak on `id.uuidString`), where `LogEntry.id` is a random `UUID()`.
There is no monotonic insertion-order column on `app_log`. This was harmless until
fix-06: a disable notice action now emits `.action` then `.resolved` SYNCHRONOUSLY back
to back, each stamped with a fresh `Date()`. Two `Date()` calls microseconds apart almost
always differ, but if both round to the same stored `timeIntervalSince1970` Double the
tiebreak is random and the Logs pill can read Active instead of Resolved, the exact thing
fix-06 fixes. Rare, but it means any feature that emits two same-thread log events in one
synchronous call can't rely on their order. The migration-free fix is to tiebreak on the
SQLite `rowid` (insertion order); tracked as fix-07
(`docs/plan/fix-07-logstore-deterministic-order.md`). Don't assume `Date()`-stamped log
rows preserve emit order at sub-microsecond spacing.

**Resolved (2026-07-23, fix-07).** `LogStore` fetch and purge now order
`timestamp DESC, rowid DESC` through one shared `newestFirstOrder` constant, and
`LogEntry` carries the row's SQLite `rowid` back as a fetch-only field (never encoded,
`nil` for anything not read from the store). `LogsViewModel.buildTimeline`/`newestEntry`
share one `isOlder` comparator: timestamp first, then `rowid` when both entries have one,
falling back to `id.uuidString` only for in-memory-only entries. No migration, no new
logged value, metadata only. See `docs/components/logging-arch.md`.

### A secret's decoded thumbnail can be re-cached by an in-flight decode after Move to Secure (2026-06-28)

`HistoryPanelViewModel.moveToSecure` evicts the row's decoded thumbnail from the in-memory
`NSCache` (fix-04). But `thumbnail(for:)` decodes off the main actor and isn't held in a
cancellable handle here (unlike `wipeInMemoryPlaintext`, which cancels first), so a decode
that was mid-flight when the row became secret can `setObject` the plaintext thumbnail back
AFTER the eviction. It can never be SERVED, the `isSecretShaped` gate blocks every future
read, and it clears on the next lock/wipe, so it is not a leak as shipped, only
defense-in-depth that isn't airtight. If you want it airtight, track the decode task and
re-evict (or cancel) after `moveToSecure`. Flagged by the fix-04 review.

### The metadata byte-size line is an exact length proxy for masked rows (2026-07-22)

fix-25 removed every rendered character count for masked rows, but `row.byteSize`
(the summed plaintext payload bytes `CaptureCoordinator` stores) still renders
exactly in the row metadata and the detail pane via `ByteSizeFormat.row`, which
uses `.useBytes` under 1 KB. For the common single-representation ASCII secret,
bytes == characters, so "24 bytes" under a 16-bullet mask discloses the real
length fix-25 exists to hide, and the metadata line is not gated by the recording
mask either. Pre-existing, not introduced by fix-25; the "324 B" credential line
is deliberate in the ui-design.md mockups, so suppressing or bucketing it for
secret-shaped rows (e.g. "< 1 KB", or dropping the segment) is an owner decision.
Flagged by the fix-25 review; no plan exists yet.

### fix-14's deny check still has two known gaps: no-declared-source background copies, and case-sensitive matching (2026-07-23)

fix-14 ORs the pasteboard-declared `org.nspasteboard.source` into the deny check
alongside the frontmost-sampled bundle id, closing the case where a denied app
copies from the background while an allowed app stays frontmost. Two gaps remain,
both known going in and left as-is:

1. **No declared source, background copy.** An app that never sets
`org.nspasteboard.source` and copies while a different app is frontmost is still
attributed to, and evades the deny check under, whichever app is frontmost.
`NSPasteboard` offers no third signal here; closing it needs the copying app to
declare a source, which is outside CopyNest's control.

2. **Both arms are case-sensitive.** `deniedBundleIDs` is a `Set<String>`, and
`.contains` does an exact match on both the frontmost arm (`sourceBundleID`) and
the new declared-source arm. A bundle id differing only in case (`com.Fake.App`
vs. a deny entry `com.fake.app`) matches neither arm
(`testDenyMatchIsCaseSensitiveOnBothArms` pins the parity). Pre-existing on the
frontmost arm since the deny list shipped; fix-14 kept the new arm symmetric
rather than folding case on only one side. Whether the match should fold case is
an owner call, not addressed here.

Files: `Sources/CopyNestCore/Capture/CaptureCoordinator.swift`,
`Sources/CopyNestCore/Models/Settings.swift` (`deniedBundleIDs`).

Security: informational. Neither gap is a regression from fix-14; both are
residual limits worth knowing before treating the deny list as a hard guarantee.

### fix-15's pause edges are real but production-unreachable, pinned by direct actor tests anyway (2026-07-23)

fix-15 replaced `AppDelegate.togglePause`'s racy stop()/start() Task pair with
`PasteboardPoller.setPaused`/`ScreenshotWatcher.setPaused`. Writing the actor-level
tests surfaced two edges in `PasteboardPoller` itself; neither is reachable through the
real app, but both are pinned by test so they don't resurface later as mystery reports.

1. **`stop()` doesn't clear `isPaused`.** A poller stopped while paused
(`testStopWhilePausedThenStartStaysPausedUntilResume`) comes back from a later `start()`
still paused: `stop()` only cancels the running `Task`, it never touches `isPaused`. This
is the secure direction (a restart never accidentally un-pauses into capturing), and
there is no live call site for `poller.stop()` in `Sources/` today (`AppDelegate` never
stops the poller; the only `stop()` mention there is a doc comment describing the
pre-fix-15 pause mechanism it replaced). Worth remembering if a future feature adds a
real stop/restart path: a poller born from `stop()` while paused stays paused until an
explicit `setPaused(false)`.
2. **A copy landing between two back-to-back resumes would be dropped.** `setPaused(false)`
re-syncs `lastChangeCount` to the live `changeCount` every time it runs, so calling it
twice with a real copy in between drops that copy on the second call
(`testDoubleResumeStaysCapturingAndDropsPausedClip`). Unreachable in the shipped app:
`togglePause` toggles `paused` once per call and awaits both `setPaused` calls in a
single `Task`, so nothing in `AppDelegate` can issue two `setPaused(false)` calls back
to back without an intervening `setPaused(true)`. Worth knowing if `setPaused` ever
gets a second caller.

Files: `Sources/CopyNestCore/Capture/PasteboardPoller.swift`,
`Sources/CopyNestApp/AppDelegate.swift` (`togglePause`),
`Tests/CopyNestCoreTests/PasteboardPollerTests.swift`.

Security: informational, and if anything the safer direction: the stop()-stays-paused
edge means a hypothetical restart can never accidentally un-pause, and the
double-resume edge only ever drops a clip, never captures one it shouldn't.

### `ClipStore.deleteAll(preservePinned:)` has no callers and returns no ids (2026-07-24)

fix-16's search-index ghost audit (step D) confirmed every current removal path
forwards its deleted ids to `SearchIndexing.remove`, EXCEPT `deleteAll`, which has
no call sites today (Clear History is not wired yet) and returns `Void`. Whichever
plan wires a Clear History action must either change the signature to return the
deleted ids (mirroring `enforceCapacity`/`purgeExpired`) or have the caller wipe the
whole in-memory index outright. Either is fine; silently deleting rows without
pruning the index would leave every cleared row's plaintext still matchable by
search until the next lock.

Files: `Sources/CopyNestCore/Storage/ClipStore.swift` (`deleteAll`).

Security: informational, forward-looking. Not a live leak today (no caller), but a
trap for whichever plan wires Clear History.

### `last_seen_at` was write-only since schema v1; fix-16 makes it load-bearing (2026-07-24)

The `last_seen_at` column has existed since the v1 migration and was written on
every insert (equal to `captured_at`) and by the now-removed `touchLastSeen`, but
until fix-16 nothing ever read it: `recent()` sorted by `captured_at`, and
`enforceCapacity` evicted by `captured_at` too. fix-16 C is the first code to
depend on the column's values being correct. There's no known way it could have
drifted pre-fix-16 (it was always set in lockstep with `captured_at` or by
`touchLastSeen`), but it's worth remembering that a column that used to be inert
now directly drives sort order and eviction.

Files: `Sources/CopyNestCore/Storage/ClipStore.swift`, `Sources/CopyNestCore/Storage/HistoryQuery.swift`.

Security: none. Correctness/observability note only.

### A dedupe bump overwrites a per-row custom TTL set via ui-07 Set TTL (2026-07-24)

fix-16 B's bump arm refreshes a live twin's `expires_at` from the INCOMING
capture's current category TTL, not from whatever `expires_at` the row already
had. So if a user sets a custom per-row TTL through ui-07's Set TTL action
(`ClipStore.setExpiry`) and later re-copies the same content, the bump silently
overwrites that custom TTL with the category default. This is a decided
semantic, not an oversight: a re-copy is treated as a fresh capture event that
keeps identity but carries the category TTL, the same rule fix-09 already applies
to Move to Secure's `expires_at` handling. Pinned by
`testBumpOverwritesPerRowCustomTTL`. If the owner ever wants
preserve-custom-TTL-on-bump instead, that's a follow-up toggle, not a defect in
this fix.

Files: `Sources/CopyNestCore/Storage/ClipStore.swift` (`insertOrBump`),
`Tests/CopyNestCoreTests/ClipStoreInsertOrBumpTests.swift`.

Security: none, a retention-policy decision. Worth flagging since it can surprise
a user: "I set a 30-day TTL, then re-copied it, and it reset to the default."

### Expired-but-unpurged rows keep search-index entries until a purge cadence runs (2026-07-24)

fix-16's search-index ghost audit (step D) found this pre-existing and accepted,
not something the fix needs to close: a row that expires between purge cadences
(capture and panel open) still has an in-memory search-index entry for its text,
even though `HistoryQuery.recent`/`pasteRequest`/`fullPreview` all gate visibility
on `notExpiredCondition` and would hide it from every read surface regardless. The
index contract is "narrows, never adds" (an index hit can only ever rule a row IN;
the visible-row query is what actually decides), so nothing is disclosed: a search
hit on an expired row still fails the same expiry gate before any content reaches
the UI. Recorded so a future pass doesn't mistake this window for a ghost fix-16
was supposed to close.

Files: `Sources/CopyNestCore/Storage/SearchIndex.swift`,
`Sources/CopyNestCore/Storage/HistoryQuery.swift` (`notExpiredCondition`).

Security: none, by design. The visible-row query is the real disclosure boundary,
not the index.

### `attachOCRText`'s `INSERT OR REPLACE` is not a fix-16 destroy hazard (2026-07-24)

fix-16 removed `INSERT OR REPLACE` from the `items` table because a `content_hash`
collision there could silently destroy an unrelated existing row. `ClipStore.attachOCRText`
still uses `INSERT OR REPLACE INTO payloads` on the `(item_id, uti)` primary key, but
that targets a derived payload row of the SAME item (the OCR text of an image already
in the table), not a different item's row: at most it replaces its own prior OCR-attach
attempt, and the per-id search-index upsert downstream is already delete-then-insert, so
there's no ghost either way. Recorded so fix-16's "no `OR REPLACE`" rule isn't reflexively
applied here in some future pass; it was audited during fix-16 and is fine as-is.

Files: `Sources/CopyNestCore/Storage/ClipStore.swift` (`attachOCRText`).

Security: none. Confirms an existing pattern is safe; changes nothing.

### A dedupe bump never escalates a previewable row's classification, even after a classifier upgrade (2026-07-24)

fix-16's bump arm deliberately never touches `primary_type`, `redacted`, or
`labels_json`, so a row stored previewable by an older classifier keeps its
previewable label, keeps its index entry, and only gets a `.text`-category TTL
refresh when the same content is re-copied after a classifier upgrade (fix-18's
entropy detection is queued). The fix-18 plan must decide whether a
more-protective incoming classification should escalate the row on bump, or
whether the current behavior is accepted and documented as-is. Pinned today by
`testBumpLeavesEveryImmutableColumnUntouched`; the less-disclosure mirror (a
secured row's mask columns NULLed by bump) is already documented.

Files: `Sources/CopyNestCore/Storage/ClipStore.swift` (`insertOrBump`),
`Tests/CopyNestCoreTests/ClipStoreInsertOrBumpTests.swift`.

Security: informational, forward-looking. Not a live leak today (the fix-18
entropy detector doesn't exist yet), but the reason fix-18 must decide the
escalate-on-bump question explicitly rather than silently inheriting fix-16's
accept-and-document choice.

### fix-17's audit premise about Move to Secure was stale; the live defect was capture's hardcoded 60s (2026-07-24)

The 2026-07-04 audit line behind fix-17 step 3 read: "capture hardcodes `ttl = 60` for
`.shortTTL` while Move-to-Secure honors `categoryTTLs[.credential]`
(`AppDelegate.swift:961`)". That was already inaccurate by the time fix-17 landed:
`ClipStore.reclassifyAsCredential` (feature-14) does NOT read `categoryTTLs[.credential]`
at all, and hasn't since fix-09 (2026-07-04, the same day as the audit) deliberately
removed that recompute so escalating an already-stored clip keeps its original expiry,
pinned or not, instead of being cut down to the credential TTL the instant it's
protected. `docs/plan/fix-09-secrets-reveal-ux.md` and `move-to-secure-arch.md` both
already record this as intentional, not a defect.

So the two-numbers-for-one-category problem the audit described was really
one-numbers-vs-none: capture had a real, live hardcoded 60s (now fixed by fix-17 reading
`categoryTTLs[.credential]` at capture time), and Move to Secure had no TTL logic to
disagree with it. The fix as shipped is still correct and closes the real defect (capture
ignoring the user's setting); only the plan's stated premise needed this correction.

**Open question, not decided here:** whether Move to Secure should ALSO adopt
`categoryTTLs[.credential]` when it escalates a clip (recreating the pre-fix-09 behavior,
just reading the current setting instead of a stale one) is a product decision for
whoever owns that feature next, not something fix-17 changes. The current, deliberate
behavior is: capture assigns the credential TTL at capture time; Move to Secure never
touches `expires_at`.

Files: `docs/plan/fix-17-ttl-settings-resilience.md`, `docs/plan/fix-09-secrets-reveal-ux.md`,
`Sources/CopyNestCore/Storage/ClipStore.swift` (`reclassifyAsCredential`),
`Sources/CopyNestCore/Capture/CaptureCoordinator.swift`.

Security: none. A planning-accuracy note; the shipped code (both fix-09's and fix-17's
halves) already reflects the intended, documented behavior.

### The odd-length `categoryTTLs` dangling-key arm was silently unreported; the fix-17 review caught it before this landed (2026-07-24)

`Settings.decodeCategoryTTLs` walks the wire-format alternating key/value array one
element at a time. An odd-length array -- a trailing category key with no paired value,
e.g. a write cut short mid-object -- hits the malformed-pair guard and `break`s: every
complete pair before the dangling key still decodes, and the dangling category itself
keeps whatever value it was seeded with from `AppSettings.default.categoryTTLs`. That
seeded value is always an explicit entry, never a `nil`/keep-forever one -- but it is not
always finite (`.color`'s seeded default is `.forever` by design), so the safety property
fix-17 guarantees is "never absent," not "always finite." That property holds for this
arm exactly like every other one.

What didn't hold, when this finding was first written, was observability: unlike a
present-but-CORRUPT value at the same array position (which calls
`box?.record(CodingKeys.categoryTTLs.stringValue)` and so shows up in the fallback report
and, if security-relevant, the `settingsReset` notice), the dangling-key `break` recorded
nothing. A structurally truncated `categoryTTLs` blob self-healed with no visible trace
while a same-position wrong-TYPE value was reported -- an inconsistency this document
first proposed leaving alone as an accepted, observability-only gap. The fix-17 review
disagreed and treated it as a real defect: silence on a security-relevant corruption path
is not something to accept just because the safety property still holds.

The fix: `decodeCategoryTTLs` now sets the same `corrupted` flag on the malformed-pair
`break` that the corrupt-VALUE branch already sets, so a dangling key and a mid-array
non-string key both report identically to a corrupt value. Pinned by the updated
`testOddLengthCategoryTTLArrayStopsAtDanglingKeyKeepsSafeDefault` (now asserts the report
names `categoryTTLs` instead of asserting it stays empty) and the new
`testMidArrayCorruptCategoryTTLKeyIsReportedAndLaterPairsCovered`.

Files: `Sources/CopyNestCore/Models/Settings.swift` (`decodeCategoryTTLs`),
`Tests/CopyNestCoreTests/SettingsResilienceTests.swift`.

Security: closed. Every `categoryTTLs` corruption shape -- corrupt value, non-array
container, and now the malformed-pair/dangling-key break -- reports identically, so none
of them can silently reset a retention setting without the `settingsReset` notice firing.

### fix-16's S1 escalate-on-bump question is decided for fix-18: accept-and-document (2026-07-24)

fix-16 left one question open (S1 in its ledger fold): a dedupe bump never touches
`primary_type`/`redacted`/`labels_json`, so a row stored previewable under an older
classifier keeps its previewable classification even after a later classifier upgrade
makes the same content detectable, and stays that way until it ages out or the user
Moves it to Secure. fix-18 is exactly that kind of upgrade (it makes single-case
hex >= 32 chars detectable for the first time), so the question is live now, not
hypothetical. The decision: **accept and document, don't escalate on bump.**

Rows stored between fix-16 and fix-18 that hold a now-detectable hex secret and get
re-copied keep their existing `.text` classification; the bump arm only refreshes
`last_seen_at`, `expires_at`, and the mask columns, never the classification. Reasons
this is acceptable rather than a defect:

- The affected window is narrow: only rows captured before fix-18 shipped, whose
  content happens to be single-case hex >= 32 characters, that get re-copied before
  they age out.
- The row ages out on its own `.text` category TTL regardless; nothing is retained
  forever.
- The user has an explicit escape hatch: Move to Secure (feature-14) reclassifies any
  stored row to `.credential` in place, one click, and works exactly the same on a
  pre-fix-18 hex row as on anything else.
- Escalating classification on bump is a bigger, separate design question (it would
  mean re-running the classifier against every incoming re-copy even when the
  fingerprint already matches, and deciding what happens to a row's existing
  `mask_head`/`mask_tail`/`char_count` when its category changes after the fact) that
  deserves its own plan, not a side effect bolted onto fix-18's shape rule.

**Still an owner decision, not resolved here:** whether a future fix should make
`insertOrBump` re-classify and escalate a bumped row when the incoming capture's
classification is strictly more protective than the stored one. Proposed for the
fix-22 triage discussion (listed in the fix-22 plan's proposed-candidates section;
owner decides).

Files: `Sources/CopyNestCore/Storage/ClipStore.swift` (`insertOrBump`),
`Sources/CopyNestCore/Classifier/Classifier.swift` (`hexSecretMatch`),
`Tests/CopyNestCoreTests/ClipStoreInsertOrBumpTests.swift`
(`testBumpLeavesEveryImmutableColumnUntouched`).

Security: informational, accepted residual. A previously-.text hex secret that gets
re-copied inside the narrow pre-fix-18-to-re-copy window stays previewable and indexed
until it ages out or the user manually secures it; every row captured fresh after
fix-18 shipped is protected immediately.

### Hex-secret precedence over IBAN: the structural justification and the collision odds (2026-07-24)

fix-18's `hexSecretMatch` runs after `FormatMatcher` and normally never overrides a
format hit. The one exception: when `FormatMatcher` returns exactly `[.iban]` and the
hex rule also fires on the same text, `.hexSecret` wins over `.iban`. The trade: masking
a real IBAN as a credential costs the user nothing but an extra reveal click (IBANs are
already not sensitive enough to need a mask, so this is a minor annoyance, not a
disclosure), while missing a real hex secret because IBAN's format layer claimed it
first would ship a live credential previewable and full-text indexed.

**Why the exception can't eat real IBANs.** IBAN's regex requires 2 letters, 2 digits,
then 1-30 more alphanumerics (34 chars max). The hex-secret floor is 32 chars. A
genuine IBAN whose letters happen to be confined to hex's A-F range (so it could also
read as hex-only) tops out far below that floor: Germany's published example
(`DE89370400440532013000`) is 22 characters, Andorra 24, UAE 23, Belgium 16. So the
window where both rules could even see the same candidate is exactly uppercase,
hex-only, 32-34 characters -- a length band no real hex-only IBAN reaches. Below 32,
`hexSecretMatch` can't fire at all, so `.iban` always wins; the 22-char DE example is
pinned as a regression guard for exactly this boundary.

**How often would the two shapes collide by chance?** For a uniformly random single-case
uppercase hex string, IBAN's regex only constrains the first four characters (the
`[A-Z0-9]{1,30}` tail already matches anything hex-only, since hex's alphabet is a
subset of `A-Z0-9`): the first two characters must both be letters (`A`-`F`, 6 of hex's
16 symbols) and the next two must be digits (`0`-`9`, 10 of the 16).

```
P(first four chars look like an IBAN prefix) = (6/16)^2 * (10/16)^2 ~= 5.5%
```

Roughly one in eighteen random 32-34-char uppercase hex tokens would shape-collide with
IBAN's prefix pattern by chance alone. That is common enough that leaving the collision
unresolved (letting IBAN's format-layer precedence silently win) would have meant a
non-trivial fraction of real hex secrets in that length-and-case band shipping
previewable instead of masked -- which is why the fix picks the protective direction
instead of accepting the collision as noise.

Files: `Sources/CopyNestCore/Classifier/Classifier.swift` (the `formatLabels == [.iban]`
scoped exception, `hexSecretMatch`), `Sources/CopyNestCore/Classifier/FormatMatcher.swift`
(the IBAN pattern), `Tests/CopyNestCoreTests/ClassifierHexEntropyTests.swift`
(`testHexSecretWinsOverIbanShapedUppercaseHex`, `testGenuineHexOnlyIbanUnder32StaysIban`).

Security: directly relevant, protective direction. The exception only ever moves a
candidate from tag-only (`.iban`) to masked (`.hexSecret`); it never removes protection
from anything, and it is scoped tightly enough (`formatLabels == [.iban]` exactly) that
no other format rule's precedence is affected.

### fix-19's empty-refs arm order: the never-suppressible failure deliberately outranks the muteable advisory (2026-07-24)

`CaptureCoordinator`'s phase-2 payload loop now drops an oversized representation per
sibling instead of aborting the whole capture (fix-19), so the empty-refs branch only
runs when NOTHING at all fit. Two of its conditions can be true at the same time: an
advertised image type produced no usable bytes (`.unreadableImage`, a `CaptureFailure`)
AND a non-image sibling was oversized (`.oversizedText`, a `SkipReason`). The arms run
in a fixed order -- `.oversizedImage` first, then `.unreadableImage`, then
`.oversizedText`, then `.empty` -- so when both are true, `.unreadableImage` wins and no
`.oversizedText` skip fires at all.

The decision: keep it that way. `.unreadableImage` maps to `clipboardCaptureFailed`, an
action-needed permission notice that can never be suppressed; `.oversizedText` maps to
the new advisory `oversizedTextSkipped`, which the user can mute. Firing the louder,
non-suppressible notice first is the protective direction -- the user is told the image
specifically couldn't be read, rather than shown a muteable "copy not saved" that a
prior "Don't show again" click could have silenced, leaving them to wonder why a copy
silently vanished. Pinned by
`testUnreadableImageWinsOverOversizedNonImageSibling` (`CaptureCoordinatorTests.swift`)
so a future reordering has to be a deliberate choice, not drift.

Files: `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` (the empty-refs branch),
`Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift`.

Security: protective, no open item. The ordering never hides a failure behind an
advisory; it only ever picks the louder of two true conditions.

### The `captureClipboardImages`-off gate still drops a fitting text sibling in full, and that's judged correct (2026-07-24)

Coverage for fix-19 turned up a second gate whose behavior doesn't match the new
per-representation policy, and it's upstream of it entirely. The clipboard-image
disable gate (fix-13 D2) is TYPE-ONLY and runs before phase 1: if `captureClipboardImages`
is off and the advertised type list includes ANY image type, the whole clip skips as
`.clipboardImageDisabled` right there. With a mixed clip -- a small plain text that
would fit `maxInlineTextBytes` next to an image, oversized or not -- the text is not
stored either, even though fix-19's own payload loop would have kept it if the gate had
let the clip through.

Judged intentional, not a fix-19 regression to close. The gate's whole point is to
decide "capture this or not" without reading any content (the same no-read discipline
CLAUDE.md §5/§6 require of every gate ahead of the phase-1 text read); to keep the text
selectively it would have to read the text to know it fits, which defeats the gate's
no-read property for the sake of a narrower drop. Between "drop more, stay no-read" and
"read a little to drop less," dropping more is the conservative, protective choice for a
gate that exists to enforce a user's explicit opt-out. Pinned by
`testImageDisabledGateDropsMixedImageTextClipWithoutStoringText`
(`CaptureCoordinatorTests.swift`), which documents the actual (conservative) behavior
rather than the theoretically-nicer one.

A surgical "keep the fitting text when the gate fires" change is possible (split the
gate to read text-only types up front, still without reading the image), but it is a
separate production change with its own trade-offs to weigh -- not something to fold
into fix-19's data-loss fix. Left as the owner's call.

Files: `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` (the
`captureClipboardImages`-off gate, before phase 1),
`Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift`.

Security: informational, accepted trade-off. The gate drops strictly more than a
content-aware version would, never less, so nothing that should be blocked slips
through; the only cost is a fitting text representation the user might have expected to
keep.

### "AAD continuity" was the wrong invariant name; key-material continuity is what opens rows (2026-07-24)

Detailing fix-20 (master key store hardening) surfaced an imprecise premise carried in
both `CLAUDE.md` §6 and `docs/design.md` §6.2: text describing the feature-11 SE-wrap
migration as preserving "AAD continuity." The AAD passed to `CryptoBox.seal`/`open` is
`item.id.uuidString + ref.uti` (`ClipStore.swift`, the `insertRow` payload loop) -- the
keyID is not part of any AAD, and never has been. What actually keeps an existing sealed
row opening after a migration is byte-identical key MATERIAL: `AES.GCM.SealedBox.open`
only needs the right key, and the AAD it checks never changed in the first place.

keyID preservation still matters, for two separate reasons that have nothing to do with
AAD: the `key_id` column has to stay truthful so fix-21's planned mismatch classification
(is this row's stored `key_id` the key that decrypted it) means something, and both
`CLAUDE.md` §6 and `docs/design.md` §6.2 state keyID preservation as an explicit migration
invariant in its own right. fix-20 preserves both key bytes and keyID through every path
(software-to-SE-wrap, legacy-to-DP-keychain, and the composite of both) and proves each
separately -- but the two are independent invariants, not one. Naming them correctly
matters because a future change could preserve one and silently drop the other while
"AAD continuity" reads as satisfied either way.

Files: `Sources/CopyNestCore/Storage/ClipStore.swift` (the AAD construction),
`Sources/CopyNestCore/Security/KeychainItemEngine.swift` (byte-verify migration),
`docs/plan/fix-20-master-key-store-hardening-detailed.md` (Current state, precision notes).

Security: informational, no defect. The actual behavior was already correct (key
material and keyID were both preserved before fix-20's detailing pass); this closes an
imprecise description of why, so the next change doesn't reason from the wrong invariant.

### The light plan's raw-only cell would have made feature-11's migration permanently unreachable (2026-07-24)

`docs/plan/fix-20-master-key-store-hardening.md` (the light plan) states the factory's
raw-only cell as "software item present and no wrapped blob -> software store." Read
literally, that routes every machine with an existing raw key straight to
`KeychainMasterKeyStore` and never again to `SecureEnclaveMasterKeyStore` -- the class
that owns the entire raw-to-SE-wrap migration logic. On real hardware nothing would ever
migrate again; the migration arm feature-11 shipped would be dead code from the moment
fix-20 landed, on every existing install.

The detailed plan (section A) assigns the raw-only cell to the SE store instead. This
costs nothing on any hardware: SE-capable signed runs migrate as designed, and everything
else (Intel, unsigned processes) degrades through the existing `-34018`/`errSecUnimplemented`
fallback-status recognition to the same raw load the software store would have done. The
light plan's actual INTENT -- committed state must never let a probe blip mint a new key --
is preserved exactly; only the specific cell assignment was corrected.

Files: `docs/plan/fix-20-master-key-store-hardening.md` (step 1, the raw-only cell as
originally stated), `docs/plan/fix-20-master-key-store-hardening-detailed.md` (section A,
the corrected table and the "light-plan refinement" note),
`Sources/CopyNestCore/Security/MasterKeyStoreFactory.swift`.

Security: protective, caught before landing. Had the literal light-plan wording shipped,
every future SE-capable install with a pre-existing raw key would stay on the software
store forever, silently losing the SE hardware-wrap protection feature-11 promised.

### `.keychain(status)` no longer triggers the SE store's software fallback, and that's a deliberate tightening (2026-07-24)

Before fix-20, the SE store's fallback recognition (`isSoftwareFallbackError`) was
scoped by exclusion and could be read as covering any wrap-path error. fix-20's version
recognizes exactly two statuses -- `errSecMissingEntitlement` and `errSecUnimplemented`,
the two shapes that mean "this binary cannot use the permanent SE key" -- and deliberately
does NOT match `.keychain(status)` (a Keychain-item read fault) or `.corruptItem` (a
present-but-unparseable item). A `.keychain`/`.corruptItem` error reaching
`loadOrCreate()`'s outer catch now propagates loud instead of falling back to a legacy
load that could mint a NEW key over history the wrapped item still points at -- the same
orphaning shape finding 1 closes, reachable through a different error type if the match
had stayed broad.

This is a green-step deviation from a literal reading of the light plan (which did not
itemize the fallback-match set this precisely) rather than a correction of a stated
decision; it tightens a boundary the light plan left implicit. Pinned by the
fallback-matrix tests so a future broadening of the match set has to be a deliberate,
reviewed choice.

Files: `Sources/CopyNestCore/Security/SecureEnclaveMasterKeyStore.swift`
(`isSoftwareFallbackError`), `Tests/CopyNestCoreTests/SecureEnclaveFallbackMatrixTests.swift`.

Security: protective. Narrowing the fallback match set closes a door that could have let
a transient or corrupt Keychain read silently degrade to a fresh key mint.

### The migration tombstone is also written on a direct-DP create, protecting fresh signed installs too (2026-07-24)

The tombstone (`<service>.dpMigrated`) was designed as a migration side effect (C decision
5): a legacy item that moves into the data-protection keychain leaves a tombstone behind
so a later unsigned run can tell "committed state exists here that I can't read" apart
from "nothing here yet." fix-20's implementation also writes the tombstone on a **direct
DP create** -- a fresh signed install that never had a legacy item at all
(`KeychainItemEngine.create`, the DP-domain branch). Without that, a fresh signed install
followed by an unsigned `make run` would see no tombstone, read "DP unreachable, nothing
committed," and mint a duplicate key over a real signed installation's history -- the
orphaning defect surfacing on a fresh-install path the migration-only design didn't cover.

Green-step deviation, protective: it extends section C's stated guarantee (an unsigned
run after ANY DP-committed state fails loud) to a case the written decision described only
for the migration path. Pinned by
`testSignedFreshInstallWritesToDataProtectionDomain`-adjacent coverage in
`MasterKeyDataProtectionMigrationTests.swift`.

Files: `Sources/CopyNestCore/Security/KeychainItemEngine.swift` (`create`, the DP-domain
tombstone write), `Tests/CopyNestCoreTests/MasterKeyDataProtectionMigrationTests.swift`.

Security: protective, closes a gap the written decision didn't explicitly cover.

**Amended (2026-07-25), following an empirical audit.** The mechanism above was still
incomplete: the tombstone was consulted only inside the DP `.error`-shaped arm. A
probe-binary audit found an unsigned process's DP presence/fetch reads actually return
`errSecItemNotFound`, which the real client maps to `.absent`, not `.error(errSecMissingEntitlement)`;
only a DP ADD returns `-34018`. So a real unsigned run over a DP-migrated machine hit the
`.absent` arm, which never checked the tombstone at all, and silently minted a duplicate
key, finding 1 reborn at the DP door in production. `KeychainItemEngine.resolve()`/
`peekAcrossDomains()` and `MasterKeyStoreFactory.combinedPresence()` now consult the
tombstone whenever DP fails to answer `.present`, covering both the `.absent` and
`.error`-34018 shapes; the DP-present arm also now repairs a missing tombstone
(presence-gated). See the next entry for the full empirical writeup.

### fix-20's accepted residuals, recorded so they aren't rediscovered as bugs (2026-07-24)

From the detailed plan's scope fences (section F), carried here as a single dated entry
rather than five separate ones since none is independently actionable without a new
plan:

- **Unsigned runs (`swift test`, `make run`) stay on the legacy file keychain**, where
  `ThisDeviceOnly` accessibility is stored but not enforced. The shipping posture is the
  signed `.app`; this is the same accepted gap feature-11 already carried for the SE wrap.
- **Real DP-keychain acceptance is manual-pass-only.** `swift test` cannot prove real
  securityd's behavior on the exact DP attribute dictionaries from a sandboxed signed app,
  the real `-34018` shapes, the access-group default, or the SE+DP composite on real
  hardware. These extend the existing feature-11 manual checklist.
- **The tombstone discloses that a DP-migrated key exists, plus its keyID.** This is
  metadata of the same class as today's item attributes (never key material); the keyID
  is not a secret.
- **A cross-domain byte mismatch is handled conservatively, not auto-healed.** If a future
  bug ever left DP and legacy copies diverging, the migration code deletes nothing and
  keeps legacy authoritative rather than guessing which copy is right. This code path
  cannot arise from fix-20's own logic (nothing rewrites a committed item after section B),
  so the conservative branch is a defensive backstop, not a known-reachable state.
- **The duplicate-then-vanished creation cell throws loud rather than retrying.** A
  `SecItemAdd` duplicate whose winner then disappears before the re-fetch is a
  theoretical window, real only if something outside this code still issues production
  deletes (nothing does, post-fix-20).

Files: `docs/plan/fix-20-master-key-store-hardening-detailed.md` (section F).

Security: informational. Each residual was a deliberate scope decision weighed against
the "never mint over committed state" invariant, not an oversight; recorded here so a
future audit doesn't re-flag them as unaddressed findings.

### An unsigned process's DP presence/fetch reads return .absent, not .error: empirically probed, and it changed where the tombstone check had to live (2026-07-25)

fix-20 shipped on an unverified assumption: that `errSecMissingEntitlement` (-34018) is
what an unsigned process gets from EVERY data-protection-keychain `SecItem*` call,
including reads. A follow-up review tested this empirically with an ad-hoc-signed probe
binary (unsigned/dev-loop shaped, same signing posture as `swift test`/`make run`) that
called `SecItemCopyMatching` (presence and fetch) and `SecItemAdd` against
`kSecUseDataProtectionKeychain` items directly. The observed statuses:

- DP presence check, unsigned: `errSecItemNotFound` (-25300), not `errSecMissingEntitlement`.
- DP fetch, unsigned: `errSecItemNotFound` (-25300), same as above.
- DP `SecItemAdd`, unsigned: `errSecMissingEntitlement` (-34018), as originally assumed.

Only the ADD path matches the original assumption. `SystemKeychainItemClient.presence`/
`fetch` map `errSecItemNotFound` to `.absent`, so an unsigned process reading a
DP-migrated coordinate gets a clean `.absent`, never `.error`. The shipped tombstone guard
(`KeychainItemEngine.resolve()`/`peekAcrossDomains()`, `MasterKeyStoreFactory.combinedPresence()`)
consulted the tombstone only inside the `.error(status)`-plus-`isDataProtectionUnreachable`
arm, which made it dead code in the exact scenario it was built for: after a signed app
migrates an item to DP, a `make run` launch sees DP `.absent`, never reaches the tombstone
check, and silently mints a duplicate legacy key. The next signed launch's
`cleanupAcrossBothDomains()` then deletes that duplicate as a "stray legacy copy" once DP
resolves again, orphaning every row sealed under it in between: finding 1 (the original
fix-20 audit target), reborn through the DP door the fix was supposed to close.

**What changed.** `resolveLegacyOnly()`/`peekLegacyOnly()` now consult the tombstone
whenever the legacy domain is also empty, regardless of which DP shape (`.absent` or
`.error`) got them there; `MasterKeyStoreFactory.combinedPresence()`'s `.absent` arm falls
through to the tombstone the same way its `.error` arm already did; a tombstone presence
read that itself returns `.error` now fails loud too (it was previously read the same as
absent, silently). The `.error`-34018 arm is kept, not removed: it is harmless, and may be
the real shape on some OS version this audit didn't probe. `KeychainItemEngine.create()`'s
legacy-fallback arm also gained a defense-in-depth tombstone check before adding, closing
the race window between a resolve-time check and a later create-time add (theoretical,
since `resolve()` already fails loud first on every production path, but cheap to close).
Every new/extended test scripts the `.absent` shape with NOTHING overridden on the DP
coordinate (the fake's un-seeded default already IS `.absent`), matching the real client;
the existing `.error`-34018 tests are kept unmodified as the secondary-shape pin.

**LOW 5, same review: an unwrap failure after a successful `wrappedEngine.create` commit
must fail loud, not fall back to software.** `SecureEnclaveMasterKeyStore.loadOrCreate()`'s
create/migrate arm used to run `wrap.unwrap(stored.value)` INSIDE the same `do` block whose
`catch` falls back to the software store on a capability-shaped wrap error. But by the time
`wrappedEngine.create` has returned, the wrapped item is already durable in the Keychain;
falling back from there mints a second, different key while the just-committed wrapped item
sits unwrappable, and a later launch that CAN unwrap it returns the ORIGINAL key and cleans
up the raw coordinate, orphaning everything sealed under the fallback key in between --
finding 1 through the unwrap-error door. The unwrap (and the `validate` after it) now run
OUTSIDE the fallback-guarded `do`/`catch`, so every unwrap failure fails loud, whether on
the steady-state (already-wrapped) arm or the create/migrate arm; only pre-commit `wrap()`
failures (the probe/keyCreate/wrap shapes) still fall back. `SecureEnclaveFallbackMatrixTests.
testUnwrapFailedOnCreateArmFallsBackToSoftware` pinned the wrong direction and is flipped to
`testUnwrapFailedAfterCreateCommitFailsLoudNoSecondMint`.

Also fixed in the same pass (audit MEDIUM 3): the DEBUG-only production-Keychain guard
(`KeychainGuard.isForbiddenTestConstruction`) only ever backed the production-identifier
CONVENIENCE inits; the client-injecting inits both stores also expose carried no guard at
all, so `MasterKeyStoreFactory.make(isAvailable:)` (real `SystemKeychainItemClient()` at
production coordinates, reachable from a test) went completely unguarded -- exactly the
finding-3 bug class fix-20 was supposed to have closed structurally. A new
`KeychainGuard.assertNotForbidden(client:coordinates:)` fires the same DEBUG-only
precondition whenever a REAL `SystemKeychainItemClient` meets a production coordinate under
XCTest, now called from both client-injecting inits; `make(isAvailable:)` (which existed
only to route around this) is deleted. Note for future verification: this guard's real
trigger condition is unreachable under `swift test` itself, SwiftPM's own test runner does
not set `XCTestConfigurationFilePath`/`XCTestBundlePath` in the process environment (verified
directly this session), so the trap can only fire under `xcodebuild test`. This matches the
plan's own stated design ("the trap itself is enforcement, deliberately untestable"); it is
not a gap introduced by this fix.

**Deferred.** The detailed plan's step 8 promised a "one metadata-only log line" on the
`-34018`/DP-add failure path (section C, decision 4). No logging call exists yet anywhere in
`KeychainItemEngine`/`MasterKeyStoreFactory` (grep-verified, matching the module's existing
no-log discipline for this surface). Surfacing failures, including this log line, is fix-21's
stated boundary (`docs/plan/fix-21-decrypt-failure-surfacing.md`); this fold does not build
it, consistent with fix-20's own section F scope fence ("fix-21's surface, untouched").

Files: `Sources/CopyNestCore/Security/KeychainItemEngine.swift` (`resolve`, `peekAcrossDomains`,
`resolveLegacyOnly`/`peekLegacyOnly`, `create`, the new `tombstoneBlocksFallthrough`/
`failIfTombstoned`/`repairTombstoneIfAbsent` helpers, `KeychainGuard.assertNotForbidden`),
`Sources/CopyNestCore/Security/MasterKeyStoreFactory.swift` (`combinedPresence`,
`legacyThenTombstonePresence`, non-optional `wrappedCoordinates`/`rawCoordinates`,
`make(isAvailable:)` removed), `Sources/CopyNestCore/Security/MasterKeyStore.swift` and
`SecureEnclaveMasterKeyStore.swift` (the guard call in both client-injecting inits;
`loadOrCreate()`'s restructured commit-then-unwrap ordering),
`Tests/CopyNestCoreTests/MasterKeyDataProtectionMigrationTests.swift`,
`MasterKeyMigrationFailureTests.swift`, `MasterKeyFactoryErrorArmTests.swift` (the
`.absent`-shaped twin tests), `SecureEnclaveFallbackMatrixTests.swift` (the flipped test).

Security: MAJOR, protective. This closes finding 1 at the DP door for real: the shipped
guard was dead code on the exact path (an unsigned run over a DP-migrated machine) it
existed to protect. Every fix in this entry is a "never mint / never fork a second key"
tightening; none weakens an existing pin except the two explicitly flipped (the LOW-5 test
above) or extended (the crash-convergence test now also asserting tombstone repair) as part
of this same pass.

### fix-21's light plan cited a log line that no longer existed; the shipped line it was standing in for was actively wrong, not just missing (2026-07-25)

The light plan (`docs/plan/fix-21-decrypt-failure-surfacing.md`) framed F6 as "promote a quiet
info log line to a notice," citing `SecureEnclaveMasterKeyStore.swift:64-68` for the line and
`AppDelegate.swift:169` for where it should become a notice. Verifying against HEAD at
detailing time found both citations stale, in a way that changed the shape of the fix, not
just its line numbers. Post-fix-20 the SE store's software-fallback arm logs NOTHING at all
(the citation's source line is gone); the `AppDelegate` line that WOULD have been the natural
promotion target moved to `:234-236` and now reads `keyStore is SecureEnclaveMasterKeyStore ?
"Master key unwrapped (Secure Enclave)" : "... (software)"` -- a check against the FACTORY's
pick, not against what `loadOrCreate()` actually did. Because the factory still returns a
`SecureEnclaveMasterKeyStore` instance on a launch whose create/migrate half degraded to the
legacy software store inside its own `catch`, that launch logs "(Secure Enclave)" while the
key sits in the Keychain unwrapped. Not a quiet gap the light plan could promote; an
affirmatively wrong signal on exactly the launch a signing regression most needs a truthful
one. The detailed plan's fix (C3/C4/F6) is therefore "build a provenance signal that doesn't
exist today" (`MasterKeyStoring.loadOrCreateReporting()` returning a `KeyProvenance` derived
from which arm actually ran), not "wire an existing line to the notice center."

Lesson for future detailing passes: when a light plan cites a specific log line as a
promotion target, re-verify the line exists AND says something true before designing around
it -- a moved-and-now-wrong line needs a different fix than a moved-and-still-right one.

Files: `Sources/CopyNestCore/Security/{MasterKeyStore,SecureEnclaveMasterKeyStore}.swift`,
`Sources/CopyNestApp/AppDelegate.swift` (`bootstrap()`), `docs/plan/fix-21-decrypt-failure-surfacing.md`
(the light plan's F6), `docs/plan/fix-21-decrypt-failure-surfacing-detailed.md` ("Current state"
section, stale-premise item 3).

Security: informational, but the underlying shipped behavior (before this fix) was actively
misleading, not merely silent -- worth flagging distinctly from an ordinary missing-log gap.

### CryptoKit AES-GCM error shapes, empirically probed: only the stored key_id separates a wrong-key open from tamper (2026-07-25)

fix-21 needed to know exactly which `CryptoKitError` cases a corrupted `AES.GCM.SealedBox`
open can throw, to build a taxonomy that never claims more than the primitive can prove. A
probe compiled and run this session against real CryptoKit (macOS host) found:

- Wrong key, tampered ciphertext byte, tampered tag byte, wrong AAD, and right-length random
  garbage ALL throw the exact same `CryptoKitError.authenticationFailure`. GCM's authentication
  tag cannot distinguish "opened with the wrong key" from "opened with the right key but the
  bytes were altered" -- by design, an AEAD tag proves integrity-under-a-key, not which key was
  used. The `key_id` column CopyNest already stores per row is the ONLY available signal that
  can separate the two cases, and even that only when the row's `key_id` disagrees with the
  active key; two rows sealed under DIFFERENT foreign keys, opened with the current key, both
  throw the identical error.
- A truncated or empty nonce throws `CryptoKitError.incorrectParameterSize` at
  `AES.GCM.Nonce(data:)` construction time, before any AES work runs; a wrong-length tag throws
  the same error at `AES.GCM.SealedBox(nonce:ciphertext:tag:)` construction. Both fire inside
  `CryptoBox.open` ahead of the actual `AES.GCM.open` call.
- `AES.GCM.SealedBox(combined:)` (the single-blob nonce+ciphertext+tag format) is not
  CopyNest's storage shape at all -- the `payloads` table stores `ciphertext`/`nonce`/`tag` as
  three separate columns -- so the "truncated combined blob" failure mode some other clipboard
  managers guard against doesn't apply here; the equivalent corruption surfaces as a per-field
  length mismatch, covered by the `incorrectParameterSize` case above.
- Empty ciphertext with a structurally valid (16-byte) tag is LEGAL GCM: an empty plaintext
  seals and opens without error. It is not a corruption signal and must not be classified as
  one.

This is why `DecryptFailureClass` has exactly three cases (`keyMismatch` needs the `key_id`
comparison to exist; `authFailure` is everything else `authenticationFailure` covers;
`corruptPayload` is the structural-shape family) rather than a finer breakdown a naive reading
of "detect tamper vs wrong-key" might suggest is possible from the error alone.

Files: `Sources/CopyNestCore/Security/{DecryptFailure,CryptoBox}.swift`,
`Tests/CopyNestCoreTests/DecryptFailureClassifierTests.swift`
(`testClassifyMatrixAcrossErrorShapesAndKeyIDs`), `docs/plan/fix-21-decrypt-failure-surfacing-detailed.md`
("Current state," the empirical CryptoKit error shapes bullet).

Security: informational, foundational to a correct taxonomy -- classifying finer than the
primitive can prove would have been an over-claim (`docs/design.md` and `CLAUDE.md §6`'s
"never invent an API or a guarantee" spirit applied to a crypto claim specifically).

### A real Swift/GRDB segfault, bisected and reverted: don't wrap `dbQueue.read` in a generic tracking helper (2026-07-25)

While simplifying fix-21's per-pass event-collection code (five near-identical `dbQueue.read {
... } ; reportFailures(...)` blocks across `recent`/`pasteRequest`/`fullPreview`/`imagePayload`/
`indexableEntries`/`revealContentBypassingMask`), an attempt to fold the repeated shape into one
generic helper -- roughly `func tracked<T>(_ body: (Database, inout [DecryptFailureEvent], inout
Set<UUID>) throws -> T) async throws -> T` wrapping the `dbQueue.read` call and the
`reportFailures` call together -- produced a real SEGFAULT in the test process, reproducible
across multiple runs, not a Swift-level compile error or a logic bug. Bisected by reverting the
generic wrapper back to the five explicit call sites (each with its own local `passEvents`/
`passStaleKeyIDs` and its own `dbQueue.read { ... }` block), which built and ran clean. Not
pursued further this session: the crash is in the GRDB/Swift-concurrency interaction around a
generic closure capturing `inout` collections across an `actor`-isolated `async` boundary, and
diagnosing the exact trigger (a generic-specialization + inout-capture + actor-hop combination)
was out of scope for a simplify pass.

**If this is retried**, use a different construction than a generic function taking `inout`
parameters across the `dbQueue.read` closure boundary -- e.g. a small non-generic struct
collector passed by reference semantics (a class), or accepting the five-site duplication as
the safer shape -- and add a minimal crash-repro regression check (a dedicated small test that
exercises the exact generic-wrapper shape) before trusting a refactor in this area again. The
duplication that shipped instead is intentional, not an oversight: five call sites with the
same three-line pattern, not a shared generic that segfaults.

Files: `Sources/CopyNestCore/Storage/HistoryQuery.swift` (the five `dbQueue.read` call sites,
kept explicit), `docs/plan/fix-21-decrypt-failure-surfacing-detailed.md` (step G7, the simplify
pass).

Security: none directly (a build-time/test-time crash, not a shipped behavior change), but
recorded so a future refactor attempt doesn't waste time rediscovering the same crash from
scratch, and doesn't accidentally ship a segfault-prone construction in a security-critical
read path.

### fix-21's decided semantics, recorded so they aren't relitigated as bugs (2026-07-25)

Four judgment calls from the detailed plan, worth a single dated entry since each is a
deliberate decision rather than an oversight:

- **A `NULL`/absent `key_id` classifies as `authFailure`, never `keyMismatch`.**
  `DecryptFailureClass.classify` only returns `.keyMismatch` when `rowKeyID != nil &&
  rowKeyID != activeKeyID`; a row with no readable `key_id` (shouldn't happen post-fix-20, since
  the column is `NOT NULL`, but `HistoryQuery` falls back to `crypto.keyID` when the string
  fails to parse) can never be positively claimed a mismatch on absent evidence -- the taxonomy
  never over-claims what it can't prove.
- **A fresh `HistoryQuery` instance (a restart) re-notifies for a still-broken row.** The
  `DecryptFailureLedger` is per-instance, in-memory, not persisted. This is deliberate, not a
  missed opportunity to add a `suppressedNotices`-style mute: a persisted "already complained
  about this broken row" would let one launch's dismissal hide a growing corruption problem
  silently across months, the wrong direction for a security signal. A user who wants quiet
  already has the ordinary "Don't show again" on the coalescing `decryptFailure` advisory itself
  (which persists); the per-session ledger only controls how OFTEN a still-broken row re-earns a
  place in that count, not whether the advisory can be muted.
- **An anomaly-only pass (only `staleKeyIDMetadata`, no failure events) never posts a notice.**
  `DecryptFailureSummary.build` returns nil only when BOTH `newEvents` and `newStaleKeyIDs` are
  empty -- so a stale-key-id-only pass DOES build a summary and DOES reach the sink, but
  `AppDelegate`'s wiring only posts `.decryptFailure` `if summary.newRowCount > 0`, which is
  zero for an anomaly-only pass. The `appLog.error` line still fires either way (it renders
  `staleKeyIDMetadata` alongside the per-class counts), so the anomaly is never silent, just
  never a user-facing card, since a decrypt that SUCCEEDED needs no user attention.
- **`DetailPaneView`'s `.unreadable` switch arm is deliberately unreachable in production.**
  `RowDisplayText` is an exhaustive enum shared by every row-rendering surface, so the detail
  pane's switch needs an `.unreadable` case to compile, but `fullPreview`'s `ItemDetail.Body`
  has no unreadable case (a broken non-secret row's body degrades to `.text("")` instead) --
  E3's accepted residual. The arm exists as dead code with a comment explaining why, not a bug
  to chase; a dedicated detail-pane treatment is deferred to a later UI plan.

Files: `Sources/CopyNestCore/Security/DecryptFailure.swift` (`classify`, `DecryptFailureLedger`,
`DecryptFailureSummary.build`), `Sources/CopyNestApp/AppDelegate.swift` (the `setFailureSink`
wiring), `Sources/CopyNestUI/Panel/DetailPaneView.swift` (the `.unreadable` arm),
`docs/plan/fix-21-decrypt-failure-surfacing-detailed.md` (sections A, B, E).

Security: informational. Each is a deliberate scope decision weighed against "never over-claim,
never persist a mute of a security signal, never let visibility silently become gating" --
recorded so a future audit doesn't re-flag them as unaddressed findings.

### The stored `key_id` column is forgeable: an attacker with DB write access can relabel a tamper as a mismatch (2026-07-25)

`DecryptFailureClass.classify` (fix-21 section A) reads the row's `key_id` column to tell
`.keyMismatch` (sealed under a different key: benign, e.g. a restored database) apart from
`.authFailure` (the ciphertext or tag was altered under a key that still matches: the tamper
signal the AAD exists to catch). But `key_id` is a PLAIN, unauthenticated column --
`CryptoBox`'s AAD covers only `itemID + uti` (`HistoryQuery`'s `aad` construction at every
seal/open call site), never `key_id` -- so anyone with write access to the SQLite file can flip
a row's `key_id` to a foreign UUID and turn a genuine `.authFailure` (evidence of tampering)
into the strictly more reassuring `.keyMismatch` story (evidence of nothing worse than an old
key). The `key_id` comparison never gates the decrypt itself (section A2), so this downgrade
changes only which class label and log line a tamper gets, never whether the row opens.

Accepted within the existing threat model: an attacker with DB write access is already outside
what fix-20 defends against (its guarantee is "never mint a duplicate key over committed
state," not "the DB file is tamper-evident to a local attacker with disk access"), and `key_id`
was already unauthenticated metadata before fix-21 -- unread by any prior code path. fix-21
reads it back for the first time; it does not change its trust level. Same acceptance as
fix-20's tombstone-keyID residual (above, 2026-07-24: "The tombstone discloses that a
DP-migrated key exists, plus its keyID... not a secret"). The systemic fix is full-database
encryption (SQLCipher, the tracked feature-10 follow-up already named in `CLAUDE.md` §6 and
`docs/components/storage-arch.md`), which would make the entire `items` table -- `key_id`
included -- unreadable and unwritable without the database key.

Files: `Sources/CopyNestCore/Security/DecryptFailure.swift` (`DecryptFailureClass.classify`),
`Sources/CopyNestCore/Storage/HistoryQuery.swift` (the `aad` construction),
`docs/components/storage-arch.md` (accepted residuals),
`docs/plan/fix-21-decrypt-failure-surfacing-detailed.md` (section A).

Security: informational, accepted residual. Requires DB write access, already outside the
threat model fix-20 defends (see the tombstone-keyID residual above); recorded so a future
audit doesn't re-flag it as an unaddressed finding rather than a known, scoped one.

### Three narrow spots from the Fable review of fix-21, noted rather than built (2026-07-25)

Cheap enough to fix outright were folded into this pass; these three are shape-narrowing or
stringly-typed nits with no attached security cost, so they're recorded here rather than
churning code for them:

- **`KeychainItemEngine.onEvent` fires only for a `KeychainClientError.status` fault**, narrower
  than plan section C3's general "a log line on the DP-add failure path" promise.
  `migrateToDataProtection`'s catch only calls `onEvent?(.dpMigrationDeferred(...))` when the
  caught error pattern-matches `KeychainClientError.status(let status)`; `SystemKeychainItemClient
  .add` always throws exactly that case (verified), so this is not reachable in production, but
  the `KeychainItemClient` protocol's `add` is untyped `throws`, so a future conforming client
  that throws a different error type would silently lose the deferred-migration event with no
  compiler signal.
- **`LogsViewModel.reconstruct`'s `.decryptFailure` case returns `count: 1`**, a placeholder that
  follows the same precedent as the existing `.oversizedImage(limitBytes: 0)`/`.oversizedText
  (limitBytes: 0)` cases: the historical-thread reconstruction only needs the notice's action list
  and icon (the row's own message line already renders from the stored log-entry metadata
  string), so the synthesized value is never actually displayed or dispatched.
- **`KeychainItemEngine.role` stays a plain `String`** (`"raw"`/`"wrapped"`), not a typed enum.
  Two call sites set it as a literal; a typo would compile and silently mislabel a
  `dpMigrationDeferred` event's role field.

Files: `Sources/CopyNestCore/Security/KeychainItemEngine.swift` (`onEvent`, `role`,
`migrateToDataProtection`), `Sources/CopyNestCore/Security/KeychainItemClient.swift`
(`SystemKeychainItemClient.add`), `Sources/CopyNestUI/Settings/LogsViewModel.swift`
(`reconstruct`), `docs/plan/fix-21-decrypt-failure-surfacing-detailed.md` (section C3).

Security: informational, no attached risk today (each is either unreachable with the current
concrete client or cosmetic); recorded so a future pass doesn't rediscover them as unaddressed
findings.

### ScreenshotWatcher's disable recheck is level-triggered, and captureEnabledSinceLastUpdate starts permissive for the directURL test seam (2026-07-25)

fix-22 item 3(b) closes the same race fix-15's pause recheck already closed, for a mid-flight
capture-disable instead of a mid-flight pause: `ingest`'s single post-`awaitStableSize` recheck
now reads `guard !isPaused, captureEnabledSinceLastUpdate else { return }`. The semantics are
level-triggered, not edge-triggered -- the guard reads whatever the flag holds AT the recheck
instant, not a snapshot taken when the ingest started. A disable landing mid-flight aborts the
ingest (`testMidFlightIngestAbortsWhenCaptureDisabledDuringStableWait`); a disable immediately
followed by a re-enable, both landing before the recheck fires, lets the SAME ingest proceed
(`testMidFlightDisableThenReEnableIngests`) -- last-writer-wins, the same direction `isPaused`
already behaved in. The two guards are independent: a restored enable flag does not override an
active pause landing after it (`testMidFlightReEnableButPausedStillAborts`).

The flag itself starts `true` and is written ONLY by `updateSettings`, deliberately never seeded
from the constructor's initial `settings.screenshotAutoCaptureEnabled`. This is a test-seam
accommodation, not a production concern: the `directURL` init exists to bypass security-scoped
bookmarks and hand `ingest` a `settings` snapshot directly, which also bypasses the
`start()`/`isStarted` gate that keeps production `ingest` calls from ever running against
disabled settings in the first place. The pre-existing pause-harness fixtures construct watchers
this way with capture off in `settings` and still expect `pumpForTesting` to ingest; seeding the
flag from that initial value would have broken every one of those tests over a scenario
production can't reach anyway (production never calls `ingest` on a watcher whose capture was
never enabled).

One consequence worth knowing: because the flag always starts permissive regardless of what
`settings` the `directURL` seam was constructed with, the seam can't exercise "constructed
already-disabled, later explicitly re-enabled via `updateSettings`, then an in-flight ingest
proceeds" as a scenario distinct from "constructed enabled, ingest proceeds normally" -- both
read `true` at the recheck until an explicit `updateSettings(disabled)` call first flips it
false. `ScreenshotWatcherDisableTests`'s re-enable test therefore always disables first, then
re-enables, to exercise the re-enable arm at all. A "never explicitly disabled, always was
permissive" re-enable path isn't reachable through this seam, and doesn't need to be: production's
`start()`/`isStarted` gate makes the same scenario moot there too.

Files: `Sources/CopyNestCore/Capture/ScreenshotWatcher.swift` (`captureEnabledSinceLastUpdate`,
`updateSettings`, `ingest`, the `directURL` init), `Tests/CopyNestCoreTests/ScreenshotWatcherDisableTests.swift`,
`docs/plan/fix-22-low-priority-hardening.md`.

Security: informational. The level-triggered choice is the same direction fix-15's pause recheck
already took (a resume-then-disable-before-recheck would also abort, not ingest); recorded so a
future reader doesn't mistake the permissive test-seam default for a production gap.

### fix-22's os_log UTI allowlist is exact-match, and the internal ocr-text UTI is deliberately included (2026-07-25)

`CaptureCoordinator.loggableTypes(_:)` reduces an advertised UTI list to a count plus only the
well-known UTIs in `knownLoggableUTIs`, so a third-party/custom UTI is counted but never named in
an os_log line. The allowlist match is EXACT, not prefix or case-insensitive:
`testNearMissStringsAreNeverNamed` pins that a superstring (`"public.utf8-plain-text2"`), a
prefix (`"public.pn"`), a case variant (`"PUBLIC.PNG"`), or a whitespace-padded form
(`"public.png "`) of a known UTI is rejected. Exact match was the deliberate choice over a
prefix/contains check: a contains-style match on, say, `"public."` would have let a crafted
third-party UTI like `"public.png-secret-token"` ride into the log by embedding a known prefix,
defeating the point of the allowlist.

`knownLoggableUTIs` includes `PasteboardUTI.ocrText` (`"ai.copynest.ocr-text"`), CopyNest's own
internal derivative UTI (the feature-09 OCR-recognized-text payload, never a real pasteboard type
a user's clipboard advertises) alongside the genuine public UTIs and the nspasteboard.org marker
constants. It is allowlisted deliberately: it is a CopyNest-controlled constant, not
third-party-controlled, so naming it in a skip/failure log line carries the same "app decides its
own vocabulary" property every other allowlist entry has. Nothing in the capture path advertises
it on a pasteboard today (`ClipStore.attachOCRText` writes it directly as a second payload row),
so its presence in the allowlist is forward cover for a future log line, not dead weight tied to
a currently-reachable one.

Files: `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` (`knownLoggableUTIs`,
`loggableTypes`), `Sources/CopyNestCore/Models/PasteboardMarkers.swift` (`PasteboardUTI.ocrText`),
`Tests/CopyNestCoreTests/CaptureCoordinatorLogRedactionTests.swift`.

Security: informational, the safer direction (exact match closes a near-miss leak class a looser
match would have opened); recorded so the ocrText allowlist entry isn't mistaken for an oversight
in a later audit.
