# Feature 16 · Notice + app log store

**Track:** Feature  **Order:** 16  **Status:** Planned  **Depends on:** F15 (the generic engine emits the notice + action events this records)

## Goal

Persist a metadata-only audit trail of every notice that fired and the action the
user took on it, plus selected app log messages and errors, to back the
Settings ▸ Logs view (ui-19). Core, UI-free, unit-testable. No clipboard content
ever reaches it (the same invariant a notice carries, extended to persistence).

## Steps

1. **Log model.** `LogEntry` (Sendable, Identifiable, Codable):
   `{ id, timestamp, level: LogLevel(.info/.warning/.error), category: String,
   source: LogSource(.notice/.app), kind: NoticeKind?, action: NoticeAction?,
   message: String }`. The `message` is a content-free string (folder name,
   source app name, cap bytes), matching the privacy-annotated style the existing
   `os.Logger` lines already use.
2. **Store (resolves open question 2).** `LogStore` over a new GRDB table
   `notice_log` in the existing DB, via an additive migration (the established
   `decodeIfPresent` / migration discipline). Plaintext at rest, NOT separately
   encrypted: every entry is metadata only and carries nothing sensitive (folder
   names and bundle ids already live unencrypted in `AppSettings`/`os.log`), so a
   second key buys nothing; and because the table lives in the same DB, feature-10
   SQLCipher encrypts it for free when that lands. Ring-buffer retention: cap by
   count (recommend 500) AND age (recommend 90 days); purge on the existing
   capture / panel-open cadence (`purgeExpired` neighbours). Append-only writes,
   newest-first reads.
3. **Notice recording.** `NoticeCenter` (F15) emits an entry on `post` (kind +
   "fired") and on each transition (`acknowledge` / `suppress` / `resolve` / a
   dispatched action). Wire through an injected sink closure (`onLog`) so Core
   stays decoupled and headless-testable — `NoticeCenter` does not import the
   store; `AppDelegate` wires `noticeCenter.onLog = logStore.append`.
4. **App-log sink (resolves open question 3).** A thin `AppLog` shim that the
   existing diagnostic call sites also write to (capture failure, folder-access
   error, purge failure) at `.info` / `.warning` / `.error`, mirroring the
   `os.Logger` lines they already emit. Do NOT read back `OSLogStore` (entitlement
   churn, other-process noise). Three levels only — map the codebase's current
   `.info`→Info and `.error`→Error, add `.warning` for non-fatal degradations.
   Content-free, reusing the `privacy:`-safe message style.
5. **Maintenance hooks.** Expose `clear()` and an `export()` that produces a
   metadata-only snapshot (JSON/text) for ui-19's Clear / Export… controls.

## Needs

No permission, on-device. New GRDB table via additive migration (existing
back-compat pattern). Security (CLAUDE.md §6): the log is METADATA ONLY — never
clipboard content, never a secret. The persisted message strings carry only
kind / action / folder / source / cap, the fields a notice already exposes.
Plaintext at rest is acceptable (no entry is sensitive); SQLCipher (feature-10)
covers it later for free. The suppress guard is unaffected (recording an action
is not suppression).

## Find the detail

- code (new): `CopyNestCore/Logging/{LogEntry,LogStore,AppLog}.swift`
- code (edit): `CopyNestCore/Notifications/NoticeCenter.swift` (emit on
  post/transition via `onLog`); existing `os.Logger` call sites —
  `CopyNestApp/AppDelegate.swift` (`maintenance`, `folder-access`/`grant`),
  `CopyNestCore/Capture/{CaptureCoordinator,ScreenshotWatcher}.swift`; the GRDB
  migration pattern in `CopyNestCore/Storage/`
- `docs/design.md` §6 (new Logs note), `docs/feature-implementation.md`

## Done when

- Every notice that fires and every action taken is recorded as a metadata-only
  entry that survives relaunch; retention caps by count + age and purges on the
  existing cadence.
- A unit test pins the no-content invariant: capturing or pasting a secret
  produces a log entry with kind/action/metadata only and never the payload.
- `clear()` empties the store; `export()` writes a metadata-only file.
- `swift build` and `swift test` green.
