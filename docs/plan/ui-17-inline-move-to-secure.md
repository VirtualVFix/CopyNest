# UI 17 · Inline Move to Secure + Secrets-filter follow

**Track:** UI  **Order:** 17  **Status:** Done* (2026-06-28; inline `lock.shield` button + ⌘. menu entry, both gated to non-secret rows, routing to `HistoryPanelViewModel.moveToSecure`; Secrets-filter follow after the guard; thin layer over F14, no store/crypto/log path; 742 tests green, reviewed approve; user live UI pass pending)  **Depends on:** U3 (inline actions), U7 (row menu), F14 (reclassify core)

## Goal

A per-row inline action that marks any item as a secret, plus the filter behavior that
keeps the just-hidden row visible. Also un-hides the previously-hidden "Move to Secure"
row-menu item, so the inline button and the ⌘. item are one intent.

## Steps

1. **Inline shield.** Add a shield button to the inline action cluster in
   `HistoryRowView` (Paste · Pin · **Secure** · Delete). Non-destructive, so it takes
   the standard accent hover (only Delete stays red). Hidden on rows that are already
   `.credential` (reuse `isSecretShaped`).
2. **Wire the intent.** Both the inline button and the ui-07 row-menu "Move to Secure"
   item call `viewModel.moveToSecure(rowID:)` (F14).
3. **Reclassify in place.** The row keeps its position; never promoted to the top
   (F14 reloads by `captured_at`, so order is preserved).
4. **Keep it visible.** If `activeFilter` is neither `.all` nor `.credential`, set
   `activeFilter = .credential` so the row stays on screen under the Secrets pill. If
   it is already All or Secrets, leave the filter alone.
5. The row re-renders masked through the existing `maskedDisplay` gate — no new mask path.

## Needs

No permission. Depends on F14 (the `moveToSecure` intent + store write). Reuses the
ui-03 inline cluster and the shipped `activeFilter` → `refilter()` pipeline.

## Find the detail

- `docs/ui-design.md` §6.1 (inline cluster), §6.4 (row menu)
- `docs/ui/ux-design.html` #2 (inline shield) and #6 (menu)
- `docs/ui/gallery.html` #affordances (variant B, the chosen design)
- code: `Panel/HistoryRowView.swift` (shield button), `Panel/HistoryPanelViewModel.swift`
  (`moveToSecure`, `activeFilter`), `Panel/RowMenuModel.swift` (un-hide the menu item)

## Logging (feature-16)

- The inline shield and the ⌘. row-menu item both call `moveToSecure(rowID:)`, so
  the activity-log entry is feature-14's single `security` `AppLog` line
  (`Reclassified a clip to Secret`). This plan wires no logging of its own.
- The filter-follow (switching to the Secrets pill) is a view change, not a
  settings write, so it logs nothing, and nothing content-bearing leaves the row UI.

## Done when

- The inline shield reclassifies the row to Secrets in place and masks it.
- From a non-All/Secrets filter the panel switches to Secrets and the row stays visible;
  from All or Secrets the filter is unchanged.
- The shield is absent on already-secret rows; the ⌘. "Move to Secure" item does the same.
