# UI 07 · Row action context menu

**Track:** UI  **Order:** 7  **Status:** Done* (2026-06-13, 9 wired / 5 hidden; user live pass pending, see PROGRESS.md)  **Depends on:** none (some entries need later features)

## Goal

The long tail of per-row actions, off the fast path. Right-click / ⌃click and the
⌘. binding. Today the panel has only a tap-to-select gesture.

## Steps

1. Add a `.contextMenu` on the row and bind ⌘. to open it for the selected row.
2. Entries: Paste, Paste as plain text, Copy without pasting, Pin, Add tag, Set TTL,
   Move to Secure, Edit before paste, Paste with transform (F6), Save to file,
   Open URL, Never capture from this app, Show details, Delete.
3. Stub or hide entries whose backing feature is not built yet (tags, edit,
   secure store).

## Needs

No permission. "Paste with transform" reuses F6; the deny-list entry reuses the
existing `deniedBundleIDs`.

## Find the detail

- `docs/feature-implementation.md` §7 (Row action menu)
- `docs/ui/ux-design.html` #6, `docs/ui-design.md` §6.4
- code: `Panel/HistoryRowView.swift`, `Panel/HistoryPanelViewModel.swift`

## Done when

- ⌃click and ⌘. open the menu; the wired actions work, the rest are clearly pending.
