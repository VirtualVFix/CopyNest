# Fix 07 · Deterministic LogStore ordering (insertion-order tiebreak)

**Track:** Fix  **Order:** 39  **Status:** Done (2026-07-23; rowid tiebreak shipped, review SHIP)  **Depends on:** fix-06 (the path that first exposes it), feature-16 (log store), ui-19 (Logs view; satisfied in substance by the fix-04/05/06 Logs surface)

## Why

fix-06 made a disable notice action emit `.resolved` so the Logs lifecycle pill reads
Resolved. But whether the pill ACTUALLY flips depends on the newest log row being the
`.resolved` event, and the "newest" pick is not fully deterministic. The disable path is
the first place two same-thread notice events (`.action` then `.resolved`) are emitted
**synchronously back to back**. Each is stamped with a fresh `Date()` and stored as a
`timeIntervalSince1970` Double. If both stamps round to the same stored Double, the
tiebreak is a **random UUID** and the pill can still read **Active** — the exact symptom
fix-06 targets. It is rare (two `Date()` calls microseconds apart almost always differ),
but it undermines the fix's reliability, and a clipboard security app's audit log should
report state correctly every time.

## Root cause

There is no monotonic insertion-order column on `app_log`. The "newest" determination
tiebreaks on the random `id`:
- `Sources/CopyNestCore/Logging/LogStore.swift` — fetch `ORDER BY timestamp DESC, id DESC`
  (~line 103) and the purge `ORDER BY timestamp DESC, id DESC` (~line 120); `id` is the
  random `LogEntry.id` UUID.
- `Sources/CopyNestUI/Settings/LogsViewModel.swift` — `buildTimeline` (~line 173-176) and
  `newestEntry` (~line 278-282) tiebreak on `id.uuidString`.
- `LogEntry.id` defaults to `UUID()` (`Sources/CopyNestCore/Logging/LogEntry.swift:14,26`),
  so it carries no insertion order.

## Change (recommended: rowid tiebreak, no migration)

Every normal SQLite table has an implicit, autoincrementing `rowid` that reflects
insertion order. Use it as the final tiebreak, so no schema migration is needed:
- LogStore fetch: `SELECT rowid, id, timestamp, ... ORDER BY timestamp DESC, rowid DESC`.
- LogStore purge: `... ORDER BY timestamp DESC, rowid DESC`.
- Carry the `rowid` into `LogEntry` as a FETCH-ONLY field (not part of the Codable
  persistence — it's a DB artifact, decode it from the row, default nil for in-memory
  entries) and tiebreak on it in `buildTimeline` / `newestEntry`, falling back to the
  current `id` compare when rowid is absent.

Alternatives (note the trade-offs, don't silently pick): a strictly-monotonic emit stamp
(`max(now, last + epsilon)` in the append/emit path — simplest but nudges displayed
times), or an explicit autoincrement `seq` column (a v-next migration on `app_log` —
cleanest model, but a schema change). The rowid tiebreak gets determinism with the
smallest, migration-free change.

## Test-first

- Two log entries with the SAME timestamp, appended action-then-resolved, order
  resolved-newest deterministically (the fetch and `newestEntry`/`buildTimeline` both put
  the later-inserted row first), so `LogsViewModel.pill(for:)` reads `.resolved` even on a
  timestamp collision. Drive it with two identical timestamps to force the old random path
  to fail first.
- Existing log ordering tests still pass (no regression in normal newest-first order).

## Security

Metadata only (the log carries no clipboard content); ordering changes nothing about what
is stored or shown. No new surface.

## Done when

- `swift build` + `swift test` green (new same-timestamp ordering case).
- An action-then-resolved pair with identical timestamps always pills **Resolved**, never
  Active; normal newest-first ordering is unchanged.

## Find the detail

- code: `Sources/CopyNestCore/Logging/LogStore.swift` (fetch + purge SQL, `makeEntry`),
  `Sources/CopyNestCore/Logging/LogEntry.swift` (fetch-only rowid),
  `Sources/CopyNestUI/Settings/LogsViewModel.swift` (`buildTimeline`, `newestEntry`).
- plans: fix-06, feature-16, ui-19. The fix-06 review (2026-06-28) for the full trace.
- `CLAUDE.md` §6 (metadata-only logs).
