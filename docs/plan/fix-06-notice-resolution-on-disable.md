# Fix 06 · Notice resolution on a disable action (Logs pill must update)

**Track:** Fix  **Order:** 38  **Status:** Done (2026-06-28; test-first, reviewed SHIP; 777 tests green). Review found a downstream LogStore tiebreak gap that can rarely defeat the pill update, tracked as fix-07.  **Depends on:** fix-04 (lands the screen-recording grant/resolution it pairs with), feature-15 (notice engine), feature-16 (log store), ui-19 (Logs section)

## Why

"Issues fix details" item 4: **notifications in Logs never update.** After the user
takes an action on a notice, the Logs view doesn't reflect that the choice was made.
The screen-recording GRANT path was fixed in the in-flight batch (fix-04:
`applicationDidBecomeActive` + `requestOrOpenScreenRecording` resolve on a real grant;
turning the mask off resolves too). The DISABLE path was not, so it's the remaining
gap. The item asks two questions; answer them, then fix.

> **(a) Why does the notification stay active after the user has already made a
> selection?** Because the terminal disable actions log only an `.action` transition,
> never a `.resolved` one. `NoticeCenter.disableFolderWatching()` and
> `disableClipboardImageCapture()` call `removeAndLog(where:as:)` with `as:
> .action(.disableFolderWatching)` / `.action(.disableCapture)` — one `.action` event,
> no `.resolved`. `LogsViewModel.pill(for:)` only reads `.resolved` from a logged
> "Resolved notice:" row; an `.action` that isn't `.later`/`.dismiss` falls through to
> `.active`. So the Logs thread stays pilled "Active" even though the live notice was
> removed. (Contrast `stopWatchingFolder` / `grantFolderAccess`, which resolve via
> AppDelegate and DO read Resolved.)
>
> **(b) Why is the other action button still clickable after a selection?**
> `LogsViewModel.state(for:in:)` enables any action whenever the thread has a
> `liveNotice` and the pill is `.active`/`.snoozed`; only the pressed action goes
> `.used`. There is no "one action retires the moot siblings" rule. For the DISABLE
> actions this is mostly masked — `removeAndLog` drops the live entry, so `liveNotice`
> becomes nil and the siblings fall to `.notApplicable` anyway. It is visible on a
> still-live permission notice (e.g. clicking "Review permissions…" leaves "Grant
> access…" enabled), which is arguably correct: the permission is not granted yet, and
> fix-04 resolves that notice the moment the OS reports the grant. So the real defect
> is (a) — the disable pill — and (b) is acceptable as-is, with an optional tightening
> noted below.

## Root cause

`Sources/CopyNestCore/Notifications/NoticeCenter.swift`:
- `disableClipboardImageCapture()` → `removeAndLog(where: { $0.kind == .oversizedImageSkipped || ... }, as: .action(.disableCapture))`
- `disableFolderWatching()` → `removeAndLog(where: { $0.kind == .watchedFolderAccessLost }, as: .action(.disableFolderWatching))`
- `removeAndLog(...)` emits the single `.action` transition and removes the entry; it
  never emits `.resolved`. So no Resolved row reaches the Logs, and `pill(for:)` reads
  `.active`.

## Change

- Make the two disable terminal actions emit BOTH the `.action` (the audit record of
  the user's click) AND a `.resolved` transition for each removed entry — the same
  log shape the stop/grant paths already produce. Either add a
  `removeResolveAndLog(where:action:)` helper next to `removeAndLog`, or have the two
  callers `emit(notice, .action(...))` then `emit(notice, .resolved)` before removal.
  Keep removal of the live entry (the disable IS a resolution: the user turned the
  feature off, so the underlying condition is gone).
- Result: the Logs thread pill reads **Resolved**, the clicked button reads `.used`,
  and the siblings fall to `.notApplicable` (live entry already gone). The badge, menu,
  history banner, and popover inbox already react to the entry removal via
  `$entries`; this only fixes the Logs audit pill.
- (Optional, only if the review wants it) add the "terminal/used action retires the
  other functional actions" rule to `LogsViewModel.state(for:in:)` so a still-live
  permission notice greys out the bypassed siblings without resolving. Not required for
  item 4 and must NOT resolve/suppress a permission notice (CLAUDE.md §6).

## Test-first (security-relevant: notice lifecycle)

Red before green:
- Disabling folder-watch from a notice emits a `.resolved` transition (assert the
  `onLog`/`LogStore` sees a Resolved event for that notice id) and removes the live
  entry; `LogsViewModel.pill(for:)` for that thread now returns `.resolved` (was
  `.active`). Same for `disableClipboardImageCapture`.
- A permission notice is still never suppressed by this path (the suppress guard is
  untouched); `.resolved` is not `.muted`.
- Metadata only: the emitted events carry `UserNotice` metadata (kind, source, folder),
  never clipboard content.

## Done when

- `swift build` + `swift test` green (new lifecycle cases).
- Disabling screen capture / folder-watch from a notice clears it everywhere AND the
  Logs thread reads **Resolved** (not Active); the action buttons are no longer live.
- Permission kinds still can't be suppressed; nothing logs content.

## Find the detail

- code: `Sources/CopyNestCore/Notifications/NoticeCenter.swift`
  (`disableFolderWatching`, `disableClipboardImageCapture`, `removeAndLog`, `emit`,
  `resolve`), `Sources/CopyNestUI/Settings/LogsViewModel.swift` (`pill(for:)`,
  `state(for:in:)` — read; change only for the optional tightening).
- plans: fix-04 (the grant-resolution half), feature-15, feature-16, ui-19.
- `CLAUDE.md` §6 (metadata-only notices/logs; permission kinds never suppressed).
