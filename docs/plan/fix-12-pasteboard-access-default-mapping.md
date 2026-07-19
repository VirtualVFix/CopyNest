# Fix 12 · Pasteboard accessBehavior .default mapping

**Track:** Fix  **Order:** 42  **Status:** Done* (2026-07-05; code complete, review SHIP; live 15.4+ accessBehavior matrix user-pending, see the Detail section table)  **Depends on:** feature-07 (accessBehavior core), ui-15 (defer gate)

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

## Detail (2026-07-05)
Binding decisions, verified against dev @ 54af78f (line refs from that tree; the
plan's own refs had drifted). The recorded product decision stands and is not
re-litigated here: proceed on `.default`.

Claim check first. Still true: `PasteboardAccess.swift:32` maps `.default` to
`.ask`, and the coordinator hard-defers `.ask` posting `clipboardAccessNeeded`
(gate now at `CaptureCoordinator.swift:183-189`, post site
`AppDelegate.swift:286`). Drifted: the "Grant access" click no longer "triggers
no OS prompt"; since ui-15 it performs one user-initiated read
(`requestClipboardAccessOnce`, `AppDelegate.swift:614-618`), which on an
enforcement system can raise the OS alert. The kill scenario survives anyway: on
a non-enforcement 15.4+ system reporting `.default`, that read succeeds
silently, `accessBehavior` stays `.default`, the mapper keeps reporting `.ask`,
and capture stays dead behind the notice. Fix-12 is still needed.

### 1. Mapping matrix, total over the SDK enum
`NSPasteboard.AccessBehavior` in the macOS 15 SDK has exactly four cases
(AppKit `NSPasteboard.h`, `API_AVAILABLE(macos(15.4))`): `default = 0`,
`ask = 1`, `alwaysAllow = 2`, `alwaysDeny = 3`. There is no `.alwaysAsk`; the
plan's step-2 spelling was wrong, the Swift name is `.ask`. The header also
documents `.default` semantics: an app that has never triggered a pasteboard
alert reports `.default`, the first programmatic access raises the OS's own
alert, and the OS itself then flips the state to `.ask`. Bind this mapping in
`PasteboardAccess.init(_:)`:

| SDK case | Internal `PasteboardAccess` | Coordinator behavior |
|----------|-----------------------------|----------------------|
| `.alwaysAllow` | `.allow` | proceed (read and store) |
| `.alwaysDeny` | `.deny` | `accessDenied` skip, before any byte read |
| `.ask` | `.ask` | ui-15 defer gate (`accessUndecided`, edge-triggered) |
| `.default` | `.systemDefault` (new case, see 2) | proceed; on enforcement systems the OS shows its own one-time alert at first read |
| `@unknown default` | `.unknown` | proceed (never degrade to `.deny`) |
| below 15.4 / conformer without the API | `.unknown` | proceed |

Availability gating, confirmed and unchanged by fix-12: the init is
`@available(macOS 15.4, *)` (`PasteboardAccess.swift:26`);
`SystemPasteboardSnapshot.pasteboardAccess` wraps the read in
`if #available(macOS 15.4, *)` and returns `.unknown` below
(`PasteboardPoller.swift:41-47`); the `PasteboardSnapshotting` protocol
extension defaults `pasteboardAccess` to `.unknown`
(`PasteboardPoller.swift:20-25`); `PermissionsViewModel.systemClipboardAccess()`
carries its own identical gate (`PermissionsViewModel.swift:178-180`).

### 2. `.default` maps to a new `.systemDefault` case, not `.unknown`
Add `case systemDefault` to `PasteboardAccess`. The coordinator gains NO new
branch and no new `SkipReason`: `handle()` keeps exactly its two access gates
(`== .deny` first statement, `== .ask` after the type-only checks), and
`.systemDefault` falls through to proceed exactly like `.allow` and `.unknown`.
Justification for deviating from the plan's `.unknown` suggestion: the
coordinator does not branch between proceed flavors, so no state is invented for
it; the case exists because `PermissionsViewModel`'s three exhaustive switches
(`clipboardStatus` / `clipboardDetail` / `clipboardLogPhrase`,
`PermissionsViewModel.swift:300-329`) already render each access state to the
user, and folding `.default` into `.unknown` would make every fresh 15.4+
install show "unavailable / Managed by macOS 15.4+", which is false there and
breaks `.unknown`'s documented pre-15.4 meaning (the honesty invariant comment
at `:298-310`).

Bind the display values: `clipboardStatus(.systemDefault)` returns `.ask` (the
existing pip; `PermissionsTab` switches on `PermissionStatus`, so it needs no
change); `clipboardDetail(.systemDefault)` returns "No choice yet. macOS may ask
when CopyNest first reads the clipboard."; `clipboardLogPhrase(.systemDefault)`
returns "not set (system default)".

### 3. Comments and existing tests to reconcile
Comments, bind exact intent (implementer words it, one tight sentence each):
- `PasteboardAccess.swift:16`: the `.ask` case comment drops "(and .default: the
  OS decides; proceed)" and states `.ask` is the undecided state the coordinator
  defers on (ui-15), never reads.
- New `case systemDefault` comment: NSPasteboardAccessBehaviorDefault, no
  per-app choice recorded yet; proceed, the OS owns any first-read alert and
  flips the state to `.ask` itself.
- `PasteboardAccess.swift:22-25` (init doc): replace "`.default` (unset /
  OS-decides) maps to `.ask`, which proceeds" with the new mapping; keep the
  "`@unknown default` degrades to `.unknown`, NEVER `.deny`" sentence.
- `CaptureCoordinator.swift:177-182` (ask-gate block comment): the fall-through
  list becomes ".allow / .systemDefault / .unknown".
- `CaptureCoordinator.swift:92-94` (`AccessResolvedHandler` doc) and
  `AppDelegate.swift:298-299`: mention that a flip to any proceed state
  (including `.systemDefault`) resolves, not just "granted".
- `AppDelegate.swift:344` stays `== .ask` (the "Started dormant" launch log is
  for a genuine ask state only); no change.

Tests, bind exact assertions (`Tests/CopyNestCoreTests/PasteboardAccessTests.swift`):
- `testMapsAllFourBehaviors`: `.alwaysAllow` gives `.allow`, `.ask` gives
  `.ask`, `.alwaysDeny` gives `.deny`, `.default` gives `.systemDefault`.
- Replace `testDefaultProceedsNotDeny` with
  `testDefaultIsDistinctFromAskAndDeny`: `PasteboardAccess(.default)` equals
  `.systemDefault`, is not `.ask` (the fix-12 regression pin: the defer gate
  must never swallow `.default` again), and is not `.deny`.
- `testEnumEquatableForDenyAndUnknown`: add `.systemDefault` is not `.deny` and
  not `.ask`.

### 4. Stuck-notice resolution: already built, the remap alone fixes it
Verified end to end; fix-12 adds NO new hook. The mechanism (ui-15, the same
edge-trigger family as fix-06): `clipboardAccessBlocked`
(`CaptureCoordinator.swift:109-111`) is set when the ask gate posts once
(`:183-189`); `clearClipboardBlockIfNeeded()` (`:437-441`) clears it and fires
`onClipboardAccessResolved` once, on the deny path (`:160`) and on the proceed
path (`:190`). `AppDelegate` maps that to
`resolvePermissionNotice(.clipboardAccessNeeded, ...)` (`AppDelegate.swift:
300-304`), which guards on `contains(kind:)` and calls
`NoticeCenter.resolvePermission(id: kind.rawValue)` (`AppDelegate.swift:838-842`,
`NoticeCenter.swift:122-126`, idempotent no-op for an absent id). After the
remap, a behavior change from `.ask` to any proceed state reaches the `:190`
clear on the next capture tick and resolves the notice. Bind: the trigger stays
the next capture tick (the poller only ticks on a `changeCount` change,
`PasteboardPoller.swift:113-130`); no new observation channel. No persistence
concern: `NoticeCenter.entries` is in-memory only (`NoticeCenter.swift:22`), so
a stale notice cannot survive relaunch, and a fixed build on a `.default`
machine never posts one.

### 5. Detect-then-read discipline: ordering untouched
Current order in `handle()`, verified: `.deny` gate is the first statement
(`:157-163`, before anything), then `types()` (`:165`), marker skips
(`:167-170`), denied-source (`:172-175`), the `.ask` defer gate (`:183-189`),
and only then the first content read (`:194`, the classifier's string read;
payload `data(forType:)` reads start at `:221`). Bind: fix-12 changes only the
mapping in `PasteboardAccess.init(_:)` plus the comment and display sites named
above; no statement in `handle()` moves. `.alwaysDeny` must remain evaluated
before any byte read, and the ask gate must remain after the type-only checks
and before `:194`. Read-order changes belong to fix-13, not here.

### 6. Live observation matrix (user-pending fill-in)
For the user to complete on a live 15.4+ machine; neither the implementer nor
any agent drives the live app or invents these values. The mapping in section 1
is total over the enum, so the code is correct whichever case each row reports;
this table only records which case reality hits.

| # | OS build (sw_vers) | EnablePasteboardPrivacyDeveloperPreview | Reported accessBehavior | Observed capture behavior |
|---|--------------------|------------------------------------------|-------------------------|---------------------------|
| 1 |                    | off (stock)                              |                         |                           |
| 2 |                    | on                                       |                         |                           |
| 3 |                    | macOS 26, if available                   |                         |                           |

### 7. Required tests, all headless
- `Tests/CopyNestCoreTests/PasteboardAccessTests.swift`: the mapping matrix and
  distinctness pins from section 3.
- `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift`, add:
  - `testAccessStateActionMatrix`: parameterized over all five internal states,
    fresh coordinator and `FakeStore` per state; `.allow`, `.systemDefault`,
    `.unknown` store one item with no skip; `.ask` skips as `.accessUndecided`;
    `.deny` skips as `.accessDenied`.
  - `testAskThenSystemDefaultResolvesPendingBlockOnce`: mirror of
    `testAskThenAllowResolvesOnce` (`:698`) with `.systemDefault` as the second
    tick; the pending block resolves exactly once and the item stores.
  - Keep unchanged and green (they pin invariants fix-12 must not move):
    `testAccessDenyShortCircuitsWithoutAnyContentRead` (`:571`),
    `testDenyStillHardStopsBeforeAnyRead` (`:764`),
    `testAskDefersWithoutContentRead` (`:619`), `testAskIsEdgeTriggered`
    (`:724`), `testConcealedUnderAskSkipsForMarkerNotPermission` (`:788`),
    `testDenyFlipResolvesPendingClipboardBlock` (`:809`), and
    `testAccessUnknownProceeds` (`:644`, the sub-15.4 / protocol-default pin).
- `Tests/CopyNestUITests/PermissionsViewModelTests.swift`: extend
  `testClipboardStatusMapsEachPasteboardAccess` (`:114`) with `.systemDefault`
  giving `PermissionStatus.ask`; add `testSystemDefaultDetailAndLogPhrase`
  pinning the two strings from section 2.
- `Tests/CopyNestCoreTests/NoticeCenterTests.swift`: no change;
  `testPostThenResolveClipboardAccessNeededClears` (`:118`) already pins the
  center side of section 4.
