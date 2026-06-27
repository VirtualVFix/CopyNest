# UI 02 · Quick numbers + minimal chrome

**Track:** UI  **Order:** 2  **Status:** Done* (2026-06-09; filter-fold step deferred; user live pass pending; see PROGRESS.md)  **Depends on:** none

## Goal

Speed up the high-frequency path (grab one of the newest few clips). Ships in the
default panel, not a toggle. Highest value-to-cost change in the panel.

## Steps

1. Draw a slim `1`–`9` index on the first nine rows.
2. A local key monitor (while the panel is key) binds ⌘1–9, and bare 1–9 when
   search is empty, to paste that row.
3. Minimal chrome: fold the filter into the search header, collapse the footer to
   one line + ⌘.

## Needs

No permission.

## Find the detail

- `docs/feature-implementation.md` §7 (Quick numbers 1–9)
- `docs/ui/ux-design.html` #3, `docs/ui-design.md` §12
- code: `Panel/HistoryPanelView.swift` (key handling + layout), `HistoryRowView.swift`

## Done when

- ⌘1–9 (and bare 1–9 with empty search) paste the matching row.
- The panel shows two more rows of content from the tighter chrome.
