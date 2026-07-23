# Fix 15 · Pause semantics (resume backlog + folder watch)

**Track:** Fix  **Order:** 45  **Status:** Done (2026-07-23; poller+watcher setPaused, resume re-sync, item-7 stop/start race fixed; review SHIP)  **Depends on:** none (touches the poller fix-13 refactors; run after it)

## Why

2026-07-04 audit, capture findings 5 and 10. "Paused" does not mean what the user
thinks:

1. **Resume captures what was copied while paused.** `togglePause`
   (`AppDelegate.swift:1076-1086`) cancels the poll task, but `lastChangeCount` is
   only set in `init` and inside the loop (`PasteboardPoller.swift:113-128`). The
   first tick after resume sees `current != lastChangeCount` and stores the last
   thing copied during the pause, which is exactly what the user paused to keep off
   the record. Launch already gets this right by ignoring pre-launch content
   (`PasteboardPoller.swift:73`).
2. **Folder watch ignores pause.** While the menu says Paused, `ScreenshotWatcher`
   keeps ingesting new screenshots from watched folders into history.

Note: `docs/prompts/prompts.md` "New issue" item 7 ("pause can't be resumed") is a
separate, untriaged report; if it reproduces, fold its root cause into this plan's
detail phase.

## Steps

1. On resume, re-sync `lastChangeCount` to the current pasteboard `changeCount`
   before the first tick (mirror the launch behavior). The clip on the pasteboard
   at resume time is not captured; the next real copy is.
2. Make pause suspend `ScreenshotWatcher` ingestion too (pause/resume the watcher
   alongside the poller), and make an in-flight `awaitStableSize` ingest re-check
   the paused state before storing (overlaps the disable-race item in fix-22; keep
   one recheck implementation).
3. Reflect the widened meaning in the pause UI copy if the menu text implies
   clipboard-only.

## Needs

- No new permissions. Security-relevant (CLAUDE.md §6 concealed-by-default): pause
  is a user consent boundary.
- Test-first: copy-during-pause is not stored after resume (poller fake with
  changeCount advanced while paused); watcher ingests nothing while paused;
  mid-flight ingest aborted by pause.

## Find the detail

- `Sources/CopyNestCore/Capture/PasteboardPoller.swift:73, 101-128`
- `Sources/CopyNestApp/AppDelegate.swift:1076-1086`
- `Sources/CopyNestCore/Capture/ScreenshotWatcher.swift:204-235`
- fix-22 (watcher disable race), docs/prompts/prompts.md "New issue" item 7

## Done when

- Nothing copied during a pause enters history after resume; folder watch is
  silent while paused; both pinned by tests.
- `swift build` + `swift test` green.
