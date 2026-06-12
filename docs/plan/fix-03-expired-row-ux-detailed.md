# Fix 03 · Expired-row UX in an open panel + purge observability: detailed implementation plan

**Track:** Fix  **Order:** 7.8  **Status:** Done (2026-06-13)  **Depends on:** fix-02 (TTL enforcement)
**Companion to:** `docs/plan/fix-03-expired-row-ux.md` (scope + done-criteria)

This is the implementation-ready plan. It names the exact files, the clock/scheduler
seam, the hide hook that does not exist yet, the one-line paste fallback, and the
`os.Logger` for the silent purge path. One sentence frames the whole design: **the
panel learns to wake itself up exactly once, at the earliest TTL boundary it can see;
everything that decides visibility stays fix-02's query gate.** No new expiry logic,
no second predicate, no per-second timer: the scheduled reload only chooses *when* to
re-run `HistoryQuery.recent(now:)`, which already hides the expired row.

## Overview

fix-02 made TTL real: `HistoryQuery.notExpiredCondition`
(`pinned = 1 OR expires_at IS NULL OR expires_at >= ?`, `HistoryQuery.swift:49`) gates
both `recent(now:)` and `pasteRequest(for:now:)`, and `purgeExpired` runs on every
capture and every panel open. What it deliberately left for fix-03 (both flagged in
its review, neither a leak):

1. **A row that expires while the panel sits open stays rendered** until the next
   reload (capture tick, pin, delete, reopen). Its TTL badge reads 0:00, and clicking
   Paste/↩ silently no-ops: `pasteRequest` returns nil (correct), `AppDelegate.paste`
   guard-returns, nothing visible happens.
2. **A purge failure on the panel-open cadence is invisible.**
   `AppDelegate.purgeExpiredClips()` (`AppDelegate.swift:306-311`) swallows errors with
   `try?`. The capture cadence logs failures (`CaptureCoordinator.swift:186`, error
   type only); this is the only silent purge path.

Three facts shape the design and answer the open questions in the light plan:

- **`HistoryRow` already carries `expiresAt: Date?` and `pinned: Bool`**
  (`HistoryQuery.swift:9-21`), filled by `recent()` from the `items` columns. The VM
  can derive the earliest expiry from the rows it already loaded; **no Core change, no
  extra query, no schema change** is needed for scope 1.
- **`recent(limit:filter:search:now:)` already takes an injectable `now`**
  (`HistoryQuery.swift:51-56`), defaulted to `Date()`. The VM's `reload()` currently
  calls `query.recent(limit: 500)` and lets the default apply
  (`HistoryPanelViewModel.swift:212`). Threading the VM's injected clock into that
  call is what makes the whole feature testable without sleeps.
- **There is no hide hook today.** Every hide path funnels through
  `PanelWindow.hide()` (`PanelWindow.swift:70-72`): the X button and ⎋ via
  `viewModel.close()` → `onClose` → `panel?.hide()`, a successful paste
  (`AppDelegate.swift:265`), `lockNow()` (`:338`), and the click-away dismiss inside
  `PanelWindow.resignKey()` (`:79-87`), which calls `self.hide()` without the app
  delegate ever seeing it. SwiftUI's `.onDisappear` does NOT fire on `orderOut` (the
  hosting view stays installed in the window), so the hook must live on the window.
  fix-03 adds one: `PanelWindow.onHide`, wired by the app to a new
  `HistoryPanelViewModel.panelDidHide()`.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Inject the clock (`now: @MainActor () -> Date`, default `{ Date() }`) and the scheduler (`scheduleReload: ExpiryReloadScheduler`, default `systemExpiryScheduler`) as new defaulted init params after `settings:` (the established non-breaking pattern). `reload()` passes `now()` into `recent` and ends with `scheduleExpiryReload()`. New private `scheduleExpiryReload()` (cancel + re-derive), new public `panelDidHide()` (cancel), new `expiryReloadHandle: AnyCancellable?`, the `ExpiryReloadScheduler` typealias, the static `systemExpiryScheduler`, and the internal `expiryReloadSlack` constant. |
| `Sources/CopyNestUI/Panel/PanelWindow.swift` | Add `public var onHide: (() -> Void)?`, invoked at the end of `hide()`. Covers all four hide paths, including the resignKey click-away the app never sees. |
| `Sources/CopyNestApp/AppDelegate.swift` | (a) Wire the hide hook in the build-once branch of `openPanel()`: `window.onHide = { [weak self] in self?.panelVM?.panelDidHide() }`. (b) In `paste(rowID:asPlainText:)`, the nil-`pasteRequest` guard calls `await self?.refreshPanelIfNeeded()` before returning, keeping the panel open. (c) `import os`, a static `Logger(subsystem: "ai.copynest.CopyNest", category: "maintenance")`, and a do/catch in `purgeExpiredClips()` that logs the error TYPE only. |
| `Tests/CopyNestUITests/HistoryPanelExpiryReloadTests.swift` **(new)** | The expiry-schedule contract: 7 cases over an in-memory store with a mutable clock and a scheduler spy, no real sleeps. (See Test plan.) |

No changes in `CopyNestCore`. `HistoryRow`, `recent(now:)`, `pasteRequest(for:now:)`,
and `purgeExpired(now:)` are used exactly as fix-02 shipped them.

## Implementation steps

### Step 1: the scheduler seam on `HistoryPanelViewModel`

In `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`, add the typealias (nested
in the class so it reads `HistoryPanelViewModel.ExpiryReloadScheduler`), the two
stored seams, the handle, and the slack constant:

```swift
/// Schedules one MainActor action at a wall-clock date and returns a cancellation
/// handle. Production wraps a sleeping Task (`systemExpiryScheduler`); tests inject
/// a spy that records the date and fires on command, so no test ever sleeps.
public typealias ExpiryReloadScheduler = @MainActor (
    _ fireAt: Date,
    _ action: @escaping @MainActor () async -> Void
) -> AnyCancellable

/// Clock seam. `reload()` passes this into `recent(now:)` so the expiry gate and
/// the schedule derivation read the same instant; tests move it without sleeping.
private let now: @MainActor () -> Date
private let scheduleReload: ExpiryReloadScheduler
/// The pending expiry reload, if any. Assigning a replacement (or nil) cancels the
/// previous schedule via AnyCancellable's release-cancels semantics, which is the
/// cancel-on-reschedule and cancel-on-hide rule in one mechanism.
private var expiryReloadHandle: AnyCancellable?

/// How far past the earliest expires_at the follow-up reload fires. The visibility
/// gate is `expires_at >= now` (fix-02's boundary rule), so a reload at exactly
/// expires_at would still see the row and re-schedule the same instant; landing
/// 0.1 s past the boundary hides it on the first fire. Well inside the light
/// plan's "within ~1 s" allowance. Internal so tests compute the expected date.
static let expiryReloadSlack: TimeInterval = 0.1
```

Extend the init by inserting the two new params after `settings:`, both defaulted, so
every existing call site (AppDelegate and all tests, which use labels) compiles
unchanged:

```swift
public init(
    query: HistoryQuery,
    settings: AppSettings = .default,
    now: @escaping @MainActor () -> Date = { Date() },
    scheduleReload: @escaping ExpiryReloadScheduler = HistoryPanelViewModel.systemExpiryScheduler,
    onClose: @escaping () -> Void = {},
    // ... the five existing callbacks, unchanged ...
)
```

**Why a closure-plus-token seam, not a Task with an injected sleep.** Both were on the
table in the light plan. The closure seam wins on determinism: the fake scheduler is
invoked *synchronously* inside `reload()`'s final MainActor turn, so the test can
assert the fire date the moment `await vm.reload()` returns, and it fires the pending
action by `await`-ing it directly. A Task-based seam (`Task { try await sleep(...) }`
with an injected sleep function) starts an unstructured task the test cannot await; the
test would have to spin `Task.yield()` or expectations just to know the VM reached the
sleep, which is the flakiness the done-criteria forbid. Under Swift 6 strict
concurrency the closure shape is also the cleaner one: the VM is `@MainActor`, the
typealias marks both the scheduler and the action `@MainActor`, so storing and calling
them never crosses an isolation boundary, and `AnyCancellable` (already idiomatic in
this file and in AppDelegate) is `Sendable` and gives cancel-on-replace for free. The
production Task lives only inside the default scheduler, where nothing needs to
observe it.

### Step 2: derive and place the schedule

`reload()` changes in two places: it threads the clock, and it ends by re-deriving the
schedule in both the success and failure branches:

```swift
public func reload() async {
    do {
        allRows = try await query.recent(limit: 500, now: now())
        refilter()
    } catch {
        allRows = []
        rows = []
    }
    scheduleExpiryReload()
}

/// After every reload: cancel any pending expiry reload and re-derive ONE follow-up
/// at the earliest expires_at among the loaded UNPINNED rows. Pinned rows survive
/// TTL by design (ui-03/fix-02) and never drive a schedule; nothing is scheduled
/// when no unpinned row carries a TTL. Derived from allRows, not the filtered rows:
/// a filtered-out row still feeds the category-pill counts (`count(for:)`), so its
/// expiry also wants a reload.
private func scheduleExpiryReload() {
    expiryReloadHandle = nil // cancel-on-reschedule
    guard let earliest = allRows.filter({ !$0.pinned }).compactMap(\.expiresAt).min()
    else { return }
    expiryReloadHandle = scheduleReload(earliest.addingTimeInterval(Self.expiryReloadSlack)) { [weak self] in
        // The query gate does the hiding; this only re-runs it. reload() then
        // re-derives the NEXT earliest expiry, so a panel left open walks each
        // TTL boundary with exactly one pending schedule at a time.
        await self?.reload()
    }
}
```

Notes the implementer should not second-guess:

- **`allRows`, not `rows`.** `rows` is the search/category-filtered view. A
  filtered-out unpinned row still counts in the pills and reappears when the filter
  clears, so its expiry must also trigger the reload. `rows ⊆ allRows`, so the
  earliest over `allRows` is never later than over `rows`.
- **The empty/failure path schedules nothing.** The `catch` branch clears `allRows`,
  so `scheduleExpiryReload()` finds no candidate and the assignment to nil has already
  cancelled any pending schedule. One call site, both branches covered.
- **Every reload path re-derives.** `onAppear()` (panel open), `refreshPanelIfNeeded()`
  (capture tick, pin, delete, paste fallback), and the scheduled fire itself all end in
  `reload()`, so the schedule always reflects the freshest row set. `refilter()` alone
  (typing in search, clicking a pill) does not touch `allRows` and correctly does not
  re-schedule.
- **The fire-at-boundary loop is designed out.** Firing exactly at `expires_at` would
  leave the row visible (`>=`) and re-derive the same date forever. The slack puts the
  reload strictly past the boundary. Do not "fix" this by changing the predicate;
  fix-02 locked `>=` against `purgeExpired`'s `<` deliberately
  (`testRowExpiringExactlyNowIsStillVisible`).

### Step 3: the production scheduler

A static on the VM, the default for the init param:

```swift
/// Production scheduler: one cancellable Task that sleeps until `fireAt`, then runs
/// the action on the MainActor. Cancellation (re-schedule or panel hide) aborts the
/// sleep via CancellationError; a cancel that lands between sleep-end and the action
/// is caught by the isCancelled check.
@MainActor
public static func systemExpiryScheduler(
    fireAt: Date,
    action: @escaping @MainActor () async -> Void
) -> AnyCancellable {
    let task = Task { @MainActor in
        let interval = fireAt.timeIntervalSinceNow
        if interval > 0 {
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        await action()
    }
    return AnyCancellable { task.cancel() }
}
```

`Task.sleep(for:)` is fine at the macOS 15 floor. The default scheduler reads the real
clock (`timeIntervalSinceNow`); that is correct because the seams pair: production uses
the real clock for both `now` and the sleep, tests inject both. State this pairing rule
in the init doc comment so nobody injects one without the other.

### Step 4: the hide hook

`Sources/CopyNestUI/Panel/PanelWindow.swift`:

```swift
/// Fired after the panel orders out, whatever initiated the hide: the X/⎋ close
/// (onClose), a successful paste, lockNow, or the resignKey click-away that never
/// reaches the app delegate. The app wires this to the VM's panelDidHide() so the
/// pending expiry reload dies with the panel's visibility.
public var onHide: (() -> Void)?

public func hide() {
    orderOut(nil)
    onHide?()
}
```

`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`:

```swift
/// The app calls this when the panel window hides. Cancels the pending expiry
/// reload so no timer survives a hidden panel; the next open's onAppear -> reload
/// re-derives it from fresh rows. Idempotent.
public func panelDidHide() {
    expiryReloadHandle = nil
}
```

`Sources/CopyNestApp/AppDelegate.swift`, in the build-once branch of `openPanel()`
right after `self.panel = window`:

```swift
window.onHide = { [weak self] in self?.panelVM?.panelDidHide() }
```

**Why this hook and not the alternatives.** `hide()` is already the single funnel:
AppDelegate's three `panel?.hide()` call sites and `resignKey()`'s `self.hide()` all
go through it, so one callback covers every dismiss including click-away. Rejected:
(a) calling `panelDidHide()` at each AppDelegate `hide()` call site misses the
click-away path entirely (it lives inside `PanelWindow`); (b) SwiftUI
`.onDisappear` does not fire on `orderOut` because the hosting view stays in the
window's view hierarchy; (c) overriding `orderOut(_:)` would also catch
system-initiated order-outs but overrides more NSWindow machinery than this needs,
and `resignKey()` already set the precedent of explicit, narrow hooks on this class.
`hide()` on an already-hidden panel (e.g. `lockNow()` with the panel closed) fires the
callback redundantly; `panelDidHide()` is a nil assignment, so that is harmless.

### Step 5: paste feedback for a just-expired row

`Sources/CopyNestApp/AppDelegate.swift`, in `paste(rowID:asPlainText:)`, the existing
guard grows an else body (this is the whole change):

```swift
guard let request = try? await query.pasteRequest(for: rowID) else {
    // The row stopped being pasteable between render and click, usually a TTL
    // boundary (fix-02's gate returns nil rather than decrypting an expired row).
    // Reload so the stale row drops; the panel stays open and the disappearance
    // IS the feedback. No alert, no decrypt.
    await self?.refreshPanelIfNeeded()
    return
}
```

The reload runs through `recent(now:)`, the gate hides the row, and `refilter()`
repoints the selection to the first surviving row (the ui-03 behavior). The panel does
not hide on this path; only a successful paste hides it. Two notes:

- With scope 1 in place this branch is a race-window fallback (a click landing inside
  the slack, or between expiry and the scheduled fire). It also catches the other nil
  causes (row deleted elsewhere, no decryptable payload); a refresh is the right
  response to those too, so no case analysis is needed.
- No decrypt occurs on this path by construction: `pasteRequest` returned nil before
  reaching `crypto.open` (the fix-02 ordering, already locked by
  `testPasteRequestReturnsNilForExpiredUnpinnedRow`).

### Step 6: purge observability

`Sources/CopyNestApp/AppDelegate.swift`. Add `import os` and a logger matching
`CaptureCoordinator`'s pattern (`CaptureCoordinator.swift:48`): a private static
`Logger` on the same subsystem, its own category:

```swift
/// Maintenance logging (the panel-open purge cadence). Same discipline as the
/// capture logger: error TYPE only, never content or localizedDescription
/// (CLAUDE.md §6 telemetry rule; a GRDB description can embed SQL and bound args).
private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "maintenance")
```

Category choice: `capture` belongs to the coordinator's cadence (which already logs
its own purge failures inside the shared `catch` at `CaptureCoordinator.swift:181-187`)
and `login-item` is taken. `maintenance` names the surface (store upkeep driven by the
app shell) and gives `log stream --predicate 'category == "maintenance"'` a clean
channel; future AppDelegate store-upkeep logging (capacity, deleteAll) goes here too.

`purgeExpiredClips()` replaces `try?` with do/catch:

```swift
private func purgeExpiredClips() {
    guard let store else { return }
    Task {
        do {
            try await store.purgeExpired(now: Date())
        } catch {
            // A failed purge leaves expired ciphertext on disk with no other trace
            // (rows stay invisible via the query gate, so nothing looks wrong).
            Self.log.error("purgeExpired failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
```

The interpolation contains only the error's *type name*, so the message structurally
cannot carry clipboard content, SQL, or bound arguments. Do not add
`localizedDescription`, `String(describing: error)`, or the error itself.

## Security invariants (fix-02 rules this plan must not break)

- **`HistoryQuery.notExpiredCondition` stays the one expiry predicate.** This plan
  adds zero filtering logic. The scheduled reload, the paste fallback, and the purge
  log all defer to the existing gate; no code compares `expiresAt` to decide
  visibility (the schedule derivation compares dates only to pick a *wake-up time*).
- **Pinned rows survive TTL everywhere.** Visibility, purge, and capacity already
  exempt them; the schedule derivation excludes them too (`!$0.pinned`), so an
  all-pinned panel schedules nothing and a pinned row is never reloaded away.
  Unpinning a stale row goes through `pin(rowID:)` → `refreshPanelIfNeeded()` →
  `reload()`, where the gate and the re-derived schedule pick it up immediately.
- **Never log content.** The only new log line interpolates
  `String(describing: type(of: error))`, mirroring the capture catch. The scheduler,
  the hide hook, and the schedule derivation never touch `preview`, payloads, or any
  decrypted value. No `localizedDescription` anywhere.
- **Purge cadences are unchanged.** Capture (before `enforceCapacity`) and panel open
  remain the only ciphertext-deletion points. The scheduled reload is a *query*
  refresh: an expired row vanishes from the panel at its boundary, and its ciphertext
  is deleted at the next cadence exactly as fix-02 documented.
- **The mask gates are untouched.** `maskedDisplay`, `shouldMaskPreview`, and the
  recording mask are not on any code path this plan modifies.
- **No new decrypt surface.** The expiry schedule reads two metadata fields the rows
  already carry; the paste fallback runs only after `pasteRequest` declined to
  decrypt.

## Non-goals

- **No schema change.** No `items_expires_at_idx`, no new columns. fix-02 already
  deferred the index until profiling demands it.
- **No background timer while the panel is hidden.** The schedule exists only between
  a reload and the next hide. An idle app still retains expired ciphertext until the
  next purge cadence; rows are never visible or pasteable meanwhile (the gate).
- **No per-second timer, no `Timer.publish`, no TTL-badge countdown rework.** One
  shot at the earliest boundary; the badge text is out of scope.
- **No alert, toast, or banner for the dead paste.** The row vanishing is the
  feedback, per the light plan.
- **No purge from the scheduled reload** (would change the fix-02 cadence contract).
- **No new entitlements or permissions.**

## Test plan

XCTest, no real sleeps anywhere. New file
`Tests/CopyNestUITests/HistoryPanelExpiryReloadTests.swift`, `@MainActor`, over an
in-memory `ClipStore` + `HistoryQuery` like `HistoryPanelViewModelTests`. It carries
its own slim harness (that file's helpers are private, and the Core
`ClipStoreTestCase` is not importable from the UI test target; duplicating the insert
helper is the established precedent, see `HistoryPanelViewModelTests.swift:70-90`).
The insert helper mirrors `ClipStoreTestCase.insertTextItem`'s `expiresAt:`/`pinned:`
params, which `ClipItem` already accepts.

Harness pieces:

```swift
@MainActor
final class MutableClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
final class ExpirySchedulerSpy {
    private(set) var scheduledDates: [Date] = []
    private(set) var cancelCount = 0
    private var pending: (@MainActor () async -> Void)?
    var hasPending: Bool { pending != nil }

    func schedule(_ fireAt: Date, _ action: @escaping @MainActor () async -> Void) -> AnyCancellable {
        scheduledDates.append(fireAt)
        pending = action
        return AnyCancellable { [weak self] in
            // Cancellation always happens on the MainActor here (the VM assigns the
            // handle from MainActor methods); assumeIsolated bridges AnyCancellable's
            // non-isolated cancel closure under strict concurrency.
            MainActor.assumeIsolated { self?.cancelCount += 1 }
        }
    }

    func fire() async {
        guard let action = pending else { return XCTFail("nothing scheduled") }
        pending = nil
        await action()
    }
}
```

The VM is built with `now: { clock.now }` and
`scheduleReload: { spy.schedule($0, $1) }`. Use a fixed past epoch for the base, the
same one `HistoryQueryExpiryTests` uses:

```swift
// Past-epoch base ON PURPOSE: if reload() ever stops threading the injected clock
// into recent(now:), every row expiring after `base` is already expired against the
// real wall clock and the first visibility assertion of each test fails loudly.
private let base = Date(timeIntervalSince1970: 1_750_000_000)
```

Assert fire dates with
`XCTAssertEqual(date.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)`
rather than `Date` equality, computing `expected` as
`expiresAt.addingTimeInterval(HistoryPanelViewModel.expiryReloadSlack)` (dodges
floating-point identity questions). One spy-semantics note for the implementer: a
token that already fired still counts a cancel when the next reload releases it
(harmless in production, a no-op cancel of a finished Task), so cancel-count
assertions belong only in tests that never fire.

### `HistoryPanelExpiryReloadTests.swift` (new, 7 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testReloadSchedulesAtEarliestUnpinnedExpiryPlusSlack` | Seed: unpinned rows expiring `base+100` and `base+50`, a PINNED row expiring `base+30`, and a no-TTL row. `clock.now = base`; `await vm.reload()`. One schedule, at `base+50 + slack`: the earliest *unpinned* expiry wins and the pinned row's earlier date is ignored (pinned rows are excluded from scheduling entirely). |
| 2 | `testNoTTLRowsScheduleNothing` | Seed only nil-`expiresAt` rows; reload. `spy.scheduledDates` is empty and `hasPending` is false: a TTL-free panel runs no timer. |
| 3 | `testAllPinnedTTLRowsScheduleNothing` | Seed only pinned rows with TTLs; reload. Nothing scheduled: pinning is the explicit keep, so an all-pinned panel never wakes itself. |
| 4 | `testFireDropsExpiredRowAndSchedulesNothingFurther` | Seed unpinned `base+50` and a no-TTL row; reload at `base` shows 2 rows (this assertion is also the clock-threading proof, see the base comment). Set `clock.now = base + 51`; `await spy.fire()`. The expired row is gone from `rows`, the no-TTL row remains, selection is valid, and `scheduledDates.count` is still 1 (no TTL left, nothing re-scheduled). |
| 5 | `testFireReschedulesForNextEarliestExpiry` | Seed unpinned `base+50` and `base+100`; reload at `base` (schedule at `50+slack`). Advance to `base+51`, fire. First row gone, and a NEW schedule exists at `base+100 + slack` (`scheduledDates.count == 2`): an open panel walks each boundary one shot at a time. |
| 6 | `testReloadRetargetsScheduleWhenRowSetChanges` | Seed unpinned `base+100`; reload (schedule at `100+slack`). Insert unpinned `base+40`; `await vm.reload()` again. `cancelCount == 1` (the stale schedule died) and the latest scheduled date is `base+40 + slack`: every reload cancels and re-derives, so the schedule always tracks the freshest earliest expiry. |
| 7 | `testPanelDidHideCancelsPendingSchedule` | Seed unpinned `base+50`; reload (one pending). `vm.panelDidHide()`. `cancelCount == 1`, `hasPending` false, and `scheduledDates.count` stays 1 (no sneaky re-schedule on hide). The hidden panel runs no timer. |

Suite count: 159 → 166.

### What is verified by review and manual check, not unit test

- **The AppDelegate wiring** (the `onHide` assignment, the nil-`pasteRequest` refresh,
  the purge do/catch) has no unit harness; AppDelegate builds the whole app graph.
  This matches fix-01/fix-02 precedent (their AppDelegate edits were review-verified;
  the extracted logic, like `PanelShowPolicy`, got the tests). The load-bearing logic
  here lives in the VM and is fully unit-tested; each AppDelegate change is one line
  plus a catch block.
- **The nil-paste no-decrypt property** is already locked in Core by fix-02's
  `testPasteRequestReturnsNilForExpiredUnpinnedRow` /
  `testPasteRequestStillWorksForExpiredPinnedRow`; this plan adds no decrypt path.
- **The purge log line**: confirm once manually with
  `log stream --predicate 'subsystem == "ai.copynest.CopyNest" AND category == "maintenance"'`
  (a forced failure is awkward to stage; the structural guarantee is that the
  interpolation contains only the type name). Reviewer should re-read the line for
  any content-bearing interpolation.
- **The live disappearance** (a 60 s credential vanishing from an open panel) is a
  nice-to-see in the next live pass but the behavior is fully covered by tests 4-5
  with the injected clock; do not block on it. Ask the user before running the
  `copynest-ui-automation` live pass, per the standing preference.

## Done-criteria checklist

Restated from `fix-03-expired-row-ux.md` "Done when", each with its verification:

- [ ] **A row whose TTL elapses while the panel is open disappears without user
      action, at (or within ~1 s of) its expiry instant; pinned rows untouched.**
      The slack is 0.1 s. *Verify:* tests 1, 4, 5 (injected clock, no sleeps); pinned
      exclusion in tests 1 and 3.
- [ ] **The scheduled reload is cancelled when the panel hides and re-derived after
      every reload; all-pinned or no-TTL row sets schedule nothing.** *Verify:* tests
      2, 3, 6, 7; the `onHide` funnel by code review (all four hide paths reach
      `PanelWindow.hide()`).
- [ ] **Pasting a just-expired row never silently no-ops: the row is removed and no
      decrypt occurs.** *Verify:* code review of the guard's else branch; the
      no-decrypt half is fix-02's `testPasteRequestReturnsNilForExpiredUnpinnedRow`.
- [ ] **A `purgeExpired` failure on the panel-open cadence produces a log line with
      the error type only.** *Verify:* code review of the catch (type-only
      interpolation, `privacy: .public`) + the manual `log stream` check above.
- [ ] **`swift build` and `swift test` green** (166 expected).

## Risks / open questions

1. **Slack value (0.1 s).** Any value in (0, ~0.9] satisfies the done-criterion. 0.1 s
   keeps the disappearance visually "at" the boundary. It is one internal constant;
   tune live if the row visibly lingers, no design change required.
2. **`AnyCancellable` as the schedule token.** Its release-cancels semantics is what
   gives cancel-on-reschedule for free, but it also means an accidentally dropped
   handle cancels the schedule silently. The handle is a single private property with
   two writers (`scheduleExpiryReload`, `panelDidHide`), so the risk is contained;
   flagged so a future refactor does not move it into a collection casually.
3. **A fire racing a hide.** If the production task wakes between `hide()` and the
   cancel taking effect, it reloads a hidden panel's VM: harmless (fresh data, no
   window work, next open reloads anyway). The `isCancelled` check narrows the window;
   it cannot be closed entirely and does not need to be.
4. **Log category `maintenance`.** Chosen over reusing `capture` (that channel is the
   coordinator's; its purge failures already log there inside the shared catch) and
   over a one-off `purge` (too narrow for future store-upkeep lines). Rename is a
   one-string change if the orchestrator prefers `store`.
5. **The TTL badge while waiting.** Until the scheduled fire, a row inside its last
   minute still shows its live countdown via `RelativeTimeFormat`; at the boundary the
   row now vanishes instead of sitting at 0:00. No badge work is in scope; if a later
   plan wants a "fading" treatment, the schedule seam built here is where it would
   hook.

---
*Generated: 2026-06-13*
*Based: docs/plan/fix-03-expired-row-ux.md, docs/plan/PROGRESS.md (fix-02 invariants: notExpiredCondition, purge cadences, pinned-survive-TTL; fix-01 logging precedent), docs/plan/ui-06-quick-strip-mode-detailed.md + ui-05-preview-pane-peek-detailed.md (format model), CLAUDE.md §6/§7, Sources/CopyNestUI/Panel/{HistoryPanelViewModel.swift,HistoryPanelView.swift,PanelWindow.swift}, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Storage/HistoryQuery.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift (logger pattern), Tests/CopyNestCoreTests/{HistoryQueryExpiryTests.swift,ClipStoreTestCase.swift}, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift*
*Prompt: Expand the fix-03 light plan into an implementation-ready plan: a one-shot expiry reload scheduled at the earliest unpinned expiresAt after every reload (clock + scheduler closures injected into HistoryPanelViewModel, AnyCancellable token, 0.1 s boundary slack, cancel on hide via a new PanelWindow.onHide -> panelDidHide hook), the nil-pasteRequest refresh in AppDelegate.paste keeping the panel open, and type-only purge-failure logging on a new ai.copynest.CopyNest/maintenance os.Logger, with a 7-case sleep-free VM test plan, fix-02 invariants, and non-goals.*
