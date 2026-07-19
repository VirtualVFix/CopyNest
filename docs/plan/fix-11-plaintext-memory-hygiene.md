# Fix 11 · Plaintext memory hygiene on hide/close

**Track:** Fix  **Order:** 41  **Status:** Done* (2026-07-05; user live pass pending)  **Depends on:** fix-10 (same files), feature-05

## Why

Lock wipes decrypted state correctly (`wipeInMemoryPlaintext`,
`HistoryPanelViewModel.swift:362-379`), but plain hide and popover close do not
(2026-07-04 audit, UI findings F5, F7, F8):

- `panelDidHide()` (`HistoryPanelViewModel.swift:789-800`) clears only
  `revealedContent` and cancels tasks. `detail` (full decrypted text or image
  bytes), `rows`/`allRows` previews, `imageThumbnailCache`, and `searchText` persist
  while hidden, indefinitely when idle-lock is Never (`idleLockSeconds = 0`).
- `MenuBarController` (`MenuBarController.swift:52, 105-118`) retains
  `popoverModel` and the popover's `contentViewController` after close;
  `popoverDidClose` (213-215) only drops the focus id, so the last recent-clip
  previews stay resident.
- The search needle is called sensitive at `HistoryPanelViewModel.swift:377` but
  survives hide; a reopened unlocked panel shows the previous query.

This is memory hygiene (heap-dump/swap exposure), not an on-screen leak; scope it
as such.

## Steps

1. On `panelDidHide()`: clear `detail`, the peek state, `searchText`, and the image
   thumbnail cache in addition to the current wipes. Keep `rows` if reopen latency
   needs them (they are masked-preview strings shaped by `shouldMaskPreview`);
   decide in the detail phase and document the choice.
2. On `popoverDidClose`: drop `recentClips` from the model (or nil the content view
   controller) so previews do not outlive the popover.
3. Re-run the fix-09/feature-05 invariant: a hide during in-flight reveal still
   stores nothing (do not regress the `suppressAutoHide` work if fix-09 landed
   first).

## Needs

- No new permissions. Security-adjacent (CLAUDE.md §6 concealed-by-default
  mindset).
- Test-first: hide-then-inspect asserts `detail == nil`, empty search text, empty
  thumbnail cache; popover close drops recent clips from the model.

## Find the detail

- `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift:362-379, 789-800`
- `Sources/CopyNestUI/MenuBar/MenuBarController.swift:52, 105-118, 213-215`
- fix-09 step 3 (auth keeps panel open; interacts with hide semantics)

## Done when

- After panel hide: no decrypted detail, search needle, or thumbnails in the VM.
- After popover close: no recent-clip previews retained by the controller.
- Lock-path wipe behavior unchanged; `swift build` + `swift test` green.

## Detail (2026-07-05)

Audit re-run against HEAD cc8095e (feature-17 committed in its revised
"fragments as stored metadata" shape). Stale plan facts, corrected: the line
refs moved (`wipeInMemoryPlaintext` is now `HistoryPanelViewModel.swift:367-384`,
`panelDidHide` 866-877, `popoverDidClose` `MenuBarController.swift:217-219`);
the original scope item about a VM fragment map is OBSOLETE (the map, its fetch
task, and its wipe sites were deleted; `maskHead`/`maskTail` are ordinary
`HistoryRow` columns, at-rest plaintext that belongs to feature-10/SQLCipher,
not to this fix). Findings F5/F7/F8 remain true: hide clears only
`revealedContent` and some tasks; the popover model and content controller
outlive close; the search needle survives hide.

Binding decisions. Each is executable as written; deviations need a plan change.

1. **The honesty clause (quote this, once, in the docs pass).** Swift `String`
   and `Data` are immutable copy-on-write values; clipboard plaintext also
   transits NSString bridges, classifier tokenizer buffers (NLTagger,
   NSDataDetector), GRDB/SQLite statement memory, and JavaScriptCore for
   transforms. Deterministic byte-zeroing is not achievable from this layer, so
   fix-11 binds scope (which named property may hold plaintext, and for how
   long) and triggers (what clears each holder), never zeroing. Any
   `memset_s`-style erasure of a Swift `String` is security theater and MUST
   NOT be added. Dropping the last reference and letting the allocator reclaim
   is the mechanism; the guarantee is "no *named* holder outlives its trigger,"
   best-effort beyond that.

2. **Capture-side `text` local (`CaptureCoordinator.handle()`, line 192): no
   code change.** Verified: the local lives from the decode to the index add at
   the end of the same call; it feeds `classify`, `charCount`,
   `SecretMaskPolicy.storedFragments` (line 307), and
   `SearchIndex.normalizedEntryText`, and never escapes. The `onSkip` /
   `onFailure` / `onCapture` handler signatures carry types/enums only (a
   compile-level no-content guarantee); logs are reason-and-type only;
   `scheduleOCR` deliberately captures `imageData` + id, not `item` or `text`.
   Scope-narrowing is not possible without restructuring (the last use is at
   the end), and zeroing is out per decision 1. Add ONE comment at the
   declaration: "Transient plaintext: lives to the end of this call; must never
   be captured by a handler closure, a Task, or a log line." No new test; the
   handler signatures and the existing no-content log tests already pin the
   observable surface.

3. **`ClipStore.reclassifyAsCredential`: no change.** Verified correct: the
   backfill decrypt (`HistoryQuery.decryptPreviewText`) runs at most once,
   inside the single write transaction, only when `needsDecrypt`; the result is
   confined to closure locals (`text`, `newCharCount`, `fragments`), written
   only through the `COALESCE` UPDATE, never logged, never returned. The
   app-side log line stays "Reclassified a clip to Secret" with no id.

4. **`panelDidHide()` becomes a content wipe; one shared list.** Extract a
   private `wipeTransientContent()` on the VM that, in order: cancels
   `detailTask`, `searchTask`, `revealTask`, `openURLTask`, `pasteGateTask`;
   then sets `detail = nil`, `peekedID = nil`, `revealedContent = [:]`,
   `searchText = ""`, and `imageThumbnailCache.removeAllObjects()`.
   `wipeInMemoryPlaintext()` (lock) = `wipeTransientContent()` + the lock
   extras it already has (`unlockTask` cancel+nil, `rows`/`allRows`/
   `searchMatchedRows` empty, `selectedID = nil`, `lastTransformID = nil`).
   `panelDidHide()` = `expiryReloadHandle = nil` + `unlockTask?.cancel()` +
   `wipeTransientContent()` + the existing idle-lock arming. This closes two
   holes the plan missed: hide now cancels `detailTask` (a hide mid-load can no
   longer land plaintext into a hidden panel) and `searchTask` (the old
   "deliberately NOT cancelled" comment is superseded because the needle is now
   dropped on hide; delete that comment). `selectedID` survives hide on
   purpose: it is metadata, and the pane re-derives its detail on reopen
   through the gated `loadDetail`.

5. **What hide deliberately keeps: `rows`/`allRows`/`searchMatchedRows` and
   `lastTransformID`.** The row arrays hold only mask-gated preview strings
   (empty for every secret-shaped row, 140-char capped otherwise), the same
   exposure class the popover model carries. Clearing them on every hide would
   blank the list on every reopen (hide fires on every paste), for no secret
   gained. The structural wipe for them is lock, and the idle auto-lock
   (default 300 s after hide; 0 = Never is the user's explicit choice) is the
   backstop that converts "hidden and idle" into "locked and wiped". Pin this
   with a test (decision 13) so a later refactor changes it deliberately.

6. **Accepted residue: retained SwiftUI view state.** The panel window is
   built once and hidden with `orderOut`, so `HistoryRowView` /
   `QuickStripCell` `@State thumbnail: NSImage?` survives a plain hide even
   after the VM cache clears (`onDisappear` does not fire in a hidden retained
   hierarchy). Lock clears it structurally: `rows = []` destroys the row view
   identities and their `@State`. Do NOT add per-view hacks (no onDisappear
   listeners, no generation tokens). Consequence to accept: after hide+reopen,
   visible image rows re-decrypt their thumbnails once (the VM cache was
   cleared); 192 px, async, fine. `DetailPaneView` holds no state (plain `let
   detail` re-derived per render).

7. **`revealedContent` triggers: one real gap, recording start.** Verified
   already-correct (do not redo): hide (test 15), lock (test 1), panel close
   (every close funnels `PanelWindow.hide()` -> `onHide` -> `panelDidHide`,
   wired in `buildPanelIfNeeded`), move-to-secure
   (`HistoryPanelViewModel.moveToSecure`, with the thumbnail + shown-detail
   drop), expiry/deletion (reload prune, test 17; the expiry scheduler re-runs
   reload at each TTL boundary). The GAP: `isMaskedForRecording = true` only
   masks the display (precedence, test 19); the revealed plaintext stays in
   the slot and would re-appear on screen when recording ends. Bind: a
   `didSet` on `isMaskedForRecording` that, on a false->true flip, clears
   `revealedContent` and cancels `revealTask` (an in-flight reveal resolving
   during a recording must not store fresh plaintext; today nothing on that
   path checks the flag). Recording end changes nothing; the user re-reveals
   with fresh consent. `detail` is NOT cleared by recording: the shims already
   mask it on-air, and recording is an on-screen event, not a heap event; the
   reveal slot is special only because it exists solely by explicit consent.

8. **Search needle and haystack.** Needle: `searchText` drops on hide
   (decision 4); the trimmed/lowercased copies and the FTS `MATCH` pattern are
   call-scoped locals; `SearchIndex.degrade` logs the error type only, never
   the needle (verified). Haystack: the in-memory FTS5 database (non-secret,
   mask-gated, 16 K/row) survives hide BY DESIGN and dies on lock
   (`lockNow` -> `searchIndex.wipe()`, rebuild gated behind auth). Bind:
   unchanged; the docs sentence is "the needle drops on hide because it may
   itself be a secret being typed; the indexed text is already gated
   non-secret content, so it lives until lock."

9. **Popover, two changes (the re-feed makes a close-only wipe theater).**
   Today `refreshMenuBarCount` decrypts `menuRecentItemCount` previews into
   `MenuBarController.popoverModel` on EVERY capture, popover open or not, and
   close keeps both the model and the `contentViewController`. Bind:
   (a) extend the pure policy to
   `PopoverLockPolicy.recentFetchLimit(isLocked:popoverVisible:configured:)`
   returning 0 unless `popoverVisible` (locked still wins); add
   `MenuBarController.isPopoverShown` (`popover.isShown`) and a
   `refreshMenuBarCount(popoverOpening: Bool = false)` parameter that
   `onPopoverWillShow` passes as `true` (isShown is still false at will-show
   time); `popoverVisible = popoverOpening || menuBar?.isPopoverShown == true`.
   Net effect: while the popover is closed, every feed carries
   `recentClips: []`, so captures stop decrypting previews into a surface
   nobody is viewing; while shown, live refresh behaves exactly as today.
   (b) `popoverDidClose` additionally resets `popoverModel` to an
   empty-`recentClips` copy and nils `popover.contentViewController`, dropping
   the retained hosting-view tree. Accepted UX: on open, the recent block
   appears one async hop after the popover (the will-show feed is a Task);
   `recentBlockState` already renders `.hidden` for the empty frame.

10. **Paste path: no change (verified clean).** `PasteCoordinator` retains
    nothing after a paste except `capturedActiveApp` (an app handle, no
    content); the `PasteRequest` is task-scoped in `AppDelegate.paste` and
    released when it completes; `LogMessage.paste`/`copyToClipboard` are
    metadata-only, and a concealed request logs no byte count.
    `TransformEngine.transformedPaste` returns a fresh request and caches
    nothing (JSC internals fall under decision 1). The system pasteboard
    keeping the pasted plaintext IS the paste, ConcealedType-stamped for
    secrets; out of scope.

11. **Exhaustive holder inventory (the audit result; anything not listed and
    not transient found later is a bug in this plan).** VM: `rows`/`allRows`/
    `searchMatchedRows` (kept on hide, decision 5), `detail`, peek,
    `revealedContent`, `imageThumbnailCache`, `searchText`, the five task
    handles. Views: the `@State` thumbnails (decision 6); nothing else.
    MenuBar: `popoverModel.recentClips` + the popover content controller
    (decision 9). Core: the FTS index (decision 8), `CaptureCoordinator.handle`
    locals incl. `refs`/`hashInput`/`item` (call-scoped, decision 2), the OCR
    task's `imageData`/`recognized` (task-scoped, bounded, drops
    credential-shaped text pre-store), `HistoryQuery`/`ClipStore` decrypts
    (closure-scoped). AppDelegate, NoticeCenter, LogStore: metadata only.

12. **Tests: extend, no new files.** `HistoryPanelLockTests` gains a
    `MARK: - fix-11: hide wipes content` section (the harness, insert helpers,
    scheduler spy, and the `cachedThumbnail` seam are already there):
    hide clears detail+peek+searchText (pane-on and peek variants); hide
    cancels an in-flight detail load and the late result stays nil (mirror of
    test 2 via `panelDidHide`); hide clears the thumbnail cache (seed via
    `await vm.thumbnail(for:)` with the existing tiny-PNG fixture, assert
    `cachedThumbnail == nil` after hide); hide KEEPS rows (pins decision 5);
    recording start clears `revealedContent` and cancels an in-flight reveal
    (`BlockingAuthGate`, flip the flag while parked, release, assert empty).
    `PopoverLockPolicyTests` (CopyNestCoreTests) gains the
    visible-by-locked limit matrix. `MenuBarController.popoverDidClose` is not
    constructible under `swift test` (the window-server abort documented in
    MenuBarPopoverModelTests), so its two-line wipe is review + live-pass
    verified; keep it two lines.

13. **Seams: exactly two, both trivial.** `MenuBarController.isPopoverShown`
    (read-only) and the `refreshMenuBarCount(popoverOpening:)` parameter. The
    VM needs none (its holders are already inspectable, `cachedThumbnail`
    exists). Do not expose the thumbnail cache publicly and do not add a
    wipe-notification hook; widening visibility to test a wipe is how the next
    plaintext path gets built.

14. **Docs (for the docs pass, not this implementation).** One paragraph in
    `design.md` §6: hide clears the consent-and-content tier (detail, peek,
    reveal slot, needle, thumbnail cache), lock clears everything including
    rows and the search index, idle-lock converts hidden into locked, plus the
    decision-1 sentence and the decision-6 residue note verbatim.
