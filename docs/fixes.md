# Fixes log

Running record of fixes and small corrective changes to CopyNest. This is the
human-readable history of "what we changed and why" for bug fixes and tweaks that
don't get their own plan in [`plan/`](plan/). Larger planned work lives in
[`plan/PROGRESS.md`](plan/PROGRESS.md); this file is for the rest.

## Rules for logging a fix

These apply to every fix. Fill them in for all of them, no exceptions.

1. **Log it here.** Any fix or corrective change gets an entry in this file, even
   a one-liner. If it changes behavior, it belongs in the log.
2. **Add an index row** to the table below: date, area, one-line summary, verified.
3. **Add a detailed entry** under "Entries" using the template. Keep it short and
   factual: what was wrong, why, what changed.
4. **Each entry must contain:**
   - **Problem** - the user-visible symptom or the gap being closed.
   - **Root cause** - why it happened (skip only if it's a pure enhancement with no bug).
   - **Change** - what was actually done.
   - **Files** - the touched files (and any new ones).
   - **Verification** - the exact commands run and their result.
   - **Security / risk** - the clipboard-security implication, or "none" with a
     one-line reason. CopyNest's spec is security first, so every entry states this.
5. **Verification bar.** `swift build` and `swift test` must be green before an
   entry is marked verified. Note the test count.
6. **Dates are absolute** (`YYYY-MM-DD`), never "today" or "last week".
7. **Writing style.** Plain and direct, no em dashes, no marketing words. Match the
   rest of `docs/`.

### Entry template

```
### <short title> (<YYYY-MM-DD>)

**Problem.** ...
**Root cause.** ...
**Change.** ...
**Files.** ...
**Verification.** swift build + swift test (<N> tests) green.
**Security / risk.** ...
```

## Index

| Date | Area | Fix | Verified |
|---|---|---|---|
| 2026-06-13 | History panel / maintenance | fix-03: expired rows drop live from an open panel; dead paste refreshes; purge failures logged | yes |
| 2026-06-12 | History panel | Category filter applied one click late (`@Published` willSet staleness) | yes |
| 2026-06-12 | History panel | Relocate size, coarse time strings, drop the blue selection bar | yes |
| 2026-06-11* | Capture / panel | fix-01: panel show / hotkey / paste / capture wiring | partial (see [plan/fix-01](plan/fix-01-panel-show-paste-capture.md)) |
| 2026-06-09* | Capture | Mask credential rows instead of showing "(empty)" (commit `f30dff7`) | yes |

\* Pre-existing fixes recorded for completeness; detail lives in their plan doc or
commit. Dates are approximate (from git history). New fixes from here on get a full
entry below.

## Entries

### fix-03: expired-row UX in an open panel + purge observability (2026-06-13)

Planned fix; the full design and ledger entry live in
[`plan/fix-03-expired-row-ux-detailed.md`](plan/fix-03-expired-row-ux-detailed.md)
and [`plan/PROGRESS.md`](plan/PROGRESS.md). Summary here per the log rules.

**Problem.** Two fix-02 review follow-ups. (1) A row whose TTL elapsed while the
panel sat open stayed rendered with a 0:00 badge, and clicking Paste/↩ on it
silently no-oped. (2) A `purgeExpired` failure on the panel-open cadence was
invisible (`try?`), leaving expired ciphertext on disk with no trace.

**Root cause.** fix-02's expiry gate runs at query time only, so a stale row
dropped only on the next reload; and `purgeExpiredClips()` swallowed errors while
only the capture cadence logged them.

**Change.** `HistoryPanelViewModel` schedules one follow-up reload at the earliest
unpinned `expiresAt` + 0.1 s slack after every reload (injected `now`/`scheduleReload`
seams, `AnyCancellable` handle, cancelled via the new `PanelWindow.onHide` →
`panelDidHide()` hook). `AppDelegate.paste`'s nil-`pasteRequest` guard now refreshes
the panel so the dead row drops (the disappearance is the feedback). `purgeExpiredClips()`
logs failures, error type only, on a new `maintenance` os.Logger category.

**Files.** `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`,
`Sources/CopyNestUI/Panel/PanelWindow.swift`, `Sources/CopyNestApp/AppDelegate.swift`;
new `Tests/CopyNestUITests/HistoryPanelExpiryReloadTests.swift`.

**Verification.** swift build + swift test (166 tests, 159 → 166) green; independent
review (copynest-review-changes) SHIP with no findings.

**Security / risk.** Positive: an expired row now leaves the visible panel at its
boundary instead of lingering, and a failed ciphertext purge is observable. No new
read/decrypt/log surface: the schedule reads only `pinned`/`expiresAt` metadata,
visibility stays gated solely by fix-02's `notExpiredCondition`, pinned rows still
survive TTL everywhere, and the one new log line carries the error type name only.

### Category filter applied one click late (2026-06-12)

**Problem.** Clicking a category pill (Text / Image / Code / Secrets) didn't filter
the list on the first click. You had to click the same pill twice, or click one pill
then another, before the rows updated. The pill highlighted immediately, but the list
lagged a click behind.

**Root cause.** `HistoryPanelViewModel` refilters from a Combine pipeline:
`CombineLatest($searchText.debounce(...), $activeFilter).sink { _, _ in self.refilter() }`.
The sink ignored the values the publishers delivered and re-read `self.activeFilter`
inside `refilter()`. `@Published` sends its new value in the property's `willSet`,
before the stored property is updated, so when a pill set `activeFilter` the sink ran
synchronously and `refilter()` read the previous value. `searchText` didn't hit this
because its `.debounce` defers the read past `willSet`; `activeFilter` has no debounce,
so it read stale. The live pill path had no test (filter tests went through `reload()`,
which reads the already-settled value), so it shipped.

**Change.** The sink now passes the delivered values straight through:
`sink { search, filter in self.refilter(searchText: search, filter: filter) }`, and
`refilter` takes those as parameters. The no-arg `refilter()` (used by `reload()`,
which runs async after `willSet` settles) reads `self` as before. Nothing in the sink
reads `self` for an input it's subscribed to.

**Files.** `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`;
test `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift`
(`testCategoryFilterAppliesOnFirstChange`, plus an `insertImageItem` helper).

**Verification.** `swift build` clean; `swift test` green, 149 tests. The new test
primes the pipeline (lets the debounced searchText emit while the filter is `.all`),
then sets `activeFilter` once and asserts the list filters on that single change. It
fails on the old code (rows stay at 2) and passes on the fix (rows = 1).

**Security / risk.** None. View-model filtering over already-loaded metadata. No change
to capture, encryption, the skip/classify path, or the mask gate.

**See also.** [`findings.md`](findings.md) for the `@Published` willSet gotcha.

### History panel: relocate size, coarse time strings, drop the selection bar (2026-06-12)

**Problem.** The history rows were noisy and imprecise to scan. Byte size sat in a
separate far-right column away from the rest of the metadata; capture time and the
TTL countdown used SwiftUI's `.relative` style, which renders verbose locale strings
("2 minutes ago", "in 5 minutes"); and the selected row carried a 3pt blue accent
bar on its left edge that the design no longer wanted.

**Root cause.** Enhancement, not a bug. The row layout and time rendering predated
the tighter design direction.

**Change.** Four parts:
- Moved byte size off the right edge onto the metadata (second) line, next to time
  and expiration: `source · time · size · ⏱ expiry`. Compact single-line rows show
  `· size` too, so size isn't lost.
- Added `RelativeTimeFormat` (new, UI-free helper in `CopyNestCore`). `age(of:)`
  returns a coarse single unit `Ns ago` / `Nm ago` / `Nh ago` / `Nd ago`; floored
  at `1s`, capped at `99d`. Replaced `.relative` at all three call sites (standard
  rows, compact rows, quick-strip).
- Expiry now uses `RelativeTimeFormat.remaining(until:)`, the bare countdown
  `Ns` / `Nm` / `Nh` / `Nd` (no "ago"/"in"), kept inside the orange timer label.
- Removed the blue selection bar (`selectionIndicator`). The faint background tint
  stays so the selected row and keyboard nav are still visible.
- Updated `docs/ui-design.md`: dropped the `▌` legend entry, stripped `▌` from every
  mockup, switched mockup time strings to the new format, and rewrote the row notes.
- Cleanup pass: extracted a `separatorDot` helper to remove the repeated
  `Text("·").foregroundStyle(.tertiary)`.

**Files.**
- New: `Sources/CopyNestCore/Models/RelativeTimeFormat.swift`,
  `Tests/CopyNestCoreTests/RelativeTimeFormatTests.swift`.
- Changed: `Sources/CopyNestUI/Panel/HistoryRowView.swift`,
  `Sources/CopyNestUI/Panel/QuickStripView.swift`, `docs/ui-design.md`.

**Verification.** `swift build` clean; `swift test` green, 148 tests (7 new for the
formatter covering every bucket boundary plus floor/clamp edge cases).

**Security / risk.** None. The change is presentation only. The formatter reads
`capturedAt` / `expiresAt` / `byteSize` (already non-sensitive metadata) and never
touches `preview` or any decrypted content. The masking path (`maskedDisplay`) is
unchanged, so credential rows still render masked.

**Note.** `.relative` auto-ticked; the new strings are static and recompute on each
render (panel reopen, refilter, selection move). Fine for the ephemeral popover. See
[`findings.md`](findings.md) for the detail.
