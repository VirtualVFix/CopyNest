# Feature 16 · Notice + app log store

**Track:** Feature  **Order:** 16  **Status:** Done (2026-06-27; LogStore + app_log v3 migration + AppLog instrumentation + onLog wiring, 641 tests green, reviewed SHIP; Logs view is ui-19)  **Depends on:** F15 (the generic engine emits the notice + action events this records)

## Goal

Persist a metadata-only activity log — the most important app actions (clipboard
captures and pastes, expiries, security events, behavior-changing settings,
startup with version) plus every notice that fired and the action the user took on
it — to back the Settings ▸ Logs view (ui-19). Core, UI-free, unit-testable.
**No clipboard content ever reaches it:** a capture/paste line carries the source
app, type, byte size, and (for files) filenames only, never the payload — the same
invariant a notice carries, extended to persistence.

## Steps

1. **Log model.** `LogEntry` (Sendable, Identifiable, Codable):
   `{ id, timestamp, level: LogLevel(.debug/.info/.warning/.error), category: String,
   source: LogSource(.notice/.app), kind: NoticeKind?, action: NoticeAction?,
   message: String }`. The `message` is a content-free string (folder name,
   source app name, cap bytes), matching the privacy-annotated style the existing
   `os.Logger` lines already use. `.debug` is the verbose tier and is only recorded
   in DEBUG builds (see step 2's level floor); `.info/.warning/.error` map the
   codebase's current `os.Logger` levels.
2. **Store (resolves open question 2).** `LogStore` over a new GRDB table
   `app_log` in the existing DB, via an additive migration (the established
   `decodeIfPresent` / migration discipline). Plaintext at rest, NOT separately
   encrypted: every entry is metadata only and carries nothing sensitive (folder
   names and bundle ids already live unencrypted in `AppSettings`/`os.log`), so a
   second key buys nothing; and because the table lives in the same DB, feature-10
   SQLCipher encrypts it for free when that lands. **Retention + level floor are
   build-keyed** (`LogRetentionPolicy`): DEBUG keeps ~2,000 entries / 90 days and
   records every level down to `.debug`; RELEASE keeps ~500 / 30 days and floors at
   `.info` (a `.debug` entry is dropped at write time, never persisted). The store
   enforces the count/age ring-buffer AND the min-level at write, and purges on the
   existing capture / panel-open cadence (`purgeExpired` neighbours). Append-only
   writes, newest-first reads.
3. **Notice recording — every action (req 4).** `NoticeCenter` (F15) emits an entry
   on `post` (kind + "fired", or "re-triggered" when it re-arms a snoozed/closed
   notice) and on EVERY lifecycle transition and action the user takes:
   `snooze` ("Later"), `dismiss` (✕ close), `suppress` ("Don't show again"),
   `resolve`, and each dispatched functional action (`Stop watching FOLDER`,
   `Change limit`, `Grant Access…`, `Disable capture`, …). Opening a notice (the
   click → popover) is recorded too, so the Logs show the full trail. Wire through an
   injected sink closure (`onLog`) so Core stays decoupled and headless-testable —
   `NoticeCenter` does not import the store; `AppDelegate` wires
   `noticeCenter.onLog = logStore.append`. Each line is metadata only (kind +
   action token, never content).
4. **App-action sink (resolves open question 3).** A thin `AppLog` shim the
   existing diagnostic call sites AND the capture / security / lifecycle paths write
   to, so the log records the **most important app actions**, not just failures. No
   `OSLogStore` read-back (entitlement churn, other-process noise); we emit our own
   content-free lines in the `privacy:`-safe style. **Every line is metadata only —
   a copy / capture / paste line carries the source app, the `PrimaryType`, the byte
   size, and (for files) the filename(s); NEVER the clipboard payload, preview, or
   image bytes** (the no-content invariant, extended to the log). What to record:
   - **Clipboard I/O (capture + paste)** — `.info`, `.debug` for the noisy paths:
     each stored clip, e.g. `Copied 4 bytes from VS Code · text`,
     `Copied 2 files from Finder · report.pdf, notes.txt`,
     `Detected new screenshot image.png in ~/Desktop`,
     `Captured image from Shottr · 240 KB · png`, and pastes
     `Pasted text to VS Code · 4 bytes`. Skips too:
     `Skipped copy from 1Password · concealed marker`,
     `Skipped copy from Terminal · source on deny list`,
     `Skipped image · over 10 MB cap`, plus `.debug` dedupe/ignore lines.
   - **Retention / store** — `.info` / `.error`: `Purged 12 expired clips (TTL)`,
     store-write failures, and a one-line `Migrated store to vN` when a migration runs.
   - **Security** — `.info` / `.warning`: `Locked (idle 5m)`, `Unlocked via Touch ID`,
     `Revealed a credential (Touch ID)` (no content), `Reclassified a row to Secret`,
     masked-recording engaged/cleared, `Panic: history cleared` (`.warning`), and key
     unwrap `Master key unwrapped (Secure Enclave)` / `(software)`.
   - **Every settings change** — `.info`: log EVERY toggle / setting change, not only
     the capture-affecting ones, as `Setting changed: <name> <old> to <new>` (metadata
     only: the field name and the new value, e.g. `Clipboard image capture turned off`,
     `History limit 200 to 500`, a category TTL change, deny-list edit, watched folder
     added/removed). A single observer on the `AppSettings` publish/persist path is the
     one place to emit these, so nothing is missed.
   - **Lifecycle** — `.info`: startup with the app version on every launch,
     `Launched v0.3.1 (build 412)`, suffixed ` · debug` in a DEBUG build. In a DEBUG
     build that launch line is immediately followed by a `.debug` line listing the
     active debug flags (screen-capture opt-in, pasteboard-privacy developer preview,
     any test-only store / capture-bypass), so a debug session records exactly which
     escape hatches were live. Plus quit and wake-from-sleep.
   - **Notices** (step 3): every notice that fires and every action taken.

   Levels map the codebase's current `os.Logger` use: `.info`→Info, `.error`→Error,
   add `.warning` for non-fatal degradations and `.debug` for the verbose capture
   paths (DEBUG-only; dropped at write in RELEASE per step 2).
5. **Maintenance hooks.** Expose `clear()` and an `export()` that produces a
   metadata-only snapshot (JSON/text) for ui-19's Clear / Export… controls.

## Needs

No permission, on-device. New GRDB table via additive migration (existing
back-compat pattern). Security (CLAUDE.md §6): the log is METADATA ONLY — never
clipboard content, never a secret. The persisted message strings carry only
kind / action / level / category / folder / source app / byte cap / `PrimaryType`
and, for file copies, the filename(s) — never the copied text, an image, or a
preview. A capture line names the source and shape of a copy ("4 bytes from VS
Code · text"); it never duplicates the history payload. Plaintext at rest is
acceptable (no entry is sensitive); SQLCipher (feature-10) covers it later for
free. The suppress guard is unaffected (recording an action is not suppression).

## Find the detail

- code (new): `CopyNestCore/Logging/{LogEntry,LogStore,AppLog,LogRetentionPolicy}.swift`
- code (edit): `CopyNestCore/Notifications/NoticeCenter.swift` (emit on
  post/transition via `onLog`); the capture/paste paths
  `CopyNestCore/Capture/{CaptureCoordinator,ScreenshotWatcher}.swift` (the stored /
  skipped / pasted metadata line); the security paths (lock/unlock, panic, reveal,
  move-to-secure, key unwrap); behavior-changing settings writes; startup +
  version in `CopyNestApp/AppDelegate.swift` (`maintenance`,
  `folder-access`/`grant`); the GRDB migration pattern in `CopyNestCore/Storage/`
- `docs/design.md` §7.7 (the in-app activity-log note), `docs/ui/ux-design.html`
  §16 (the chosen Timeline), `docs/feature-implementation.md`

## Done when

- The important app actions (captures/pastes, skips, expiries, security events,
  behavior-changing settings, startup-with-version) and every notice + action taken
  are recorded as metadata-only entries that survive relaunch; retention and the
  level floor are build-keyed (DEBUG ~2,000/90d down to `.debug`; RELEASE ~500/30d
  floored at `.info`) and purge on the existing cadence.
- A unit test pins the no-content invariant: capturing or pasting a secret produces
  a log entry carrying only source / type / size (and filenames for files) — never
  the payload, preview, or image bytes.
- A unit test pins the level floor: a `.debug` line is persisted under DEBUG and
  dropped under RELEASE.
- A unit test pins the notice trail: post, snooze ("Later"), dismiss (✕), suppress,
  resolve, re-trigger, and each dispatched action each write a distinct entry, so
  the Logs reconstruct the full sequence of what the user did with a notice.
- `clear()` empties the store; `export()` writes a metadata-only file.
- `swift build` and `swift test` green.
