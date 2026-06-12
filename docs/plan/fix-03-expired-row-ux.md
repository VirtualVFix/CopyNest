# Fix 03 · Expired-row UX in an open panel + purge observability

**Track:** Fix  **Order:** 7.8 (inserted after fix-02)  **Status:** Done (2026-06-13, see PROGRESS.md)  **Depends on:** fix-02 (TTL enforcement)

## Why

Two follow-ups from the fix-02 security review (both noted in its PROGRESS.md
entry; neither is a leak, both are tracked polish):

1. **A row that expires while the panel sits open stays rendered.** fix-02's
   expiry gate runs at query time, so the stale row only drops on the next
   reload (capture tick, pin, delete, reopen). Until then its TTL badge reads
   0:00 and clicking Paste/↩ silently no-ops: `pasteRequest` returns nil (the
   fix-02 gate, correct), `AppDelegate.paste` guard-returns, the panel stays
   open with no feedback. The data is unpasteable and credential rows are
   masked regardless, so the harm is a dead click and a row that claims to
   exist past its TTL — confusing, and it invites a "paste is broken" report.
2. **A purge failure on the panel-open cadence is invisible.**
   `AppDelegate.purgeExpiredClips()` swallows errors (`try?`, matching the
   pin/delete pattern). A failing purge leaves expired ciphertext on disk with
   no trace. The capture cadence does log (`CaptureCoordinator`'s catch,
   "store write failed", error type only), so this is the only silent path.

## Scope

1. **Live expiry in the open panel.** After every `reload()`, the view model
   schedules ONE follow-up reload at the earliest `expiresAt` among the loaded
   unpinned rows (no per-second timer; nothing scheduled when no row carries a
   TTL). The expired row then disappears at its expiry instant via the existing
   query gate — no new filtering logic. Cancel the scheduled task when the
   panel hides and on every re-schedule. Inject a clock/scheduler seam into
   `HistoryPanelViewModel` so tests drive it without real sleeps.
2. **Paste feedback for a just-expired row.** In `AppDelegate.paste`, when
   `query.pasteRequest` returns nil, call `refreshPanelIfNeeded()` so the stale
   row drops immediately and keep the panel open. The row vanishing is the
   feedback; no alert. (With scope 1 in place this is a belt-and-suspenders
   path for the race between expiry and the scheduled reload.)
3. **Purge observability.** Log a purge failure in `purgeExpiredClips()` —
   error TYPE only, never content or `localizedDescription` (CLAUDE.md §6
   telemetry rule; same rationale as the coordinator's catch). Needs a small
   `os.Logger` on `AppDelegate` (subsystem `ai.copynest.CopyNest`).

Non-goals: no schema change, no background timer while the panel is hidden
(the capture and panel-open purge cadences from fix-02 stay as they are), no
new permissions.

## Needs

- No new entitlements or permissions.
- Key APIs: a cancellable `Task` with `Task.sleep(until:)` (or an injected
  scheduler closure) on the MainActor view model; existing
  `HistoryPanelViewModel.reload()` and `HistoryQuery.recent(now:)`.

## Done when

- A row whose TTL elapses while the panel is open disappears without any user
  action, at (or within ~1 s of) its expiry instant. Pinned rows are untouched.
  Locked by a VM unit test with an injected clock — no real sleeps.
- The scheduled reload is cancelled when the panel hides, and re-derived after
  every reload (test: changing the row set re-targets the schedule; an
  all-pinned or no-TTL row set schedules nothing).
- Pasting a row that expired moments earlier never silently no-ops: the row is
  removed from the panel and no decrypt occurs (the nil-`pasteRequest` path is
  already locked by fix-02's `testPasteRequestReturnsNilForExpiredUnpinnedRow`).
- A `purgeExpired` failure on the panel-open cadence produces a log line with
  the error type only.
- `swift build` + `swift test` green.
