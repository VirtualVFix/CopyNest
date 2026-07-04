# Fix 11 · Plaintext memory hygiene on hide/close

**Track:** Fix  **Order:** 41  **Status:** Planned  **Depends on:** fix-10 (same files), feature-05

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
