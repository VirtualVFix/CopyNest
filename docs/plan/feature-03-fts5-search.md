# Feature 03 · FTS5 search

**Track:** Feature  **Order:** 3  **Status:** Done (2026-06-13, see PROGRESS.md)  **Depends on:** F1 (decrypted preview)

## Goal

Search clip content, not just the source app name. Today search is a substring
`LIKE` over metadata only.

## Steps

1. Build an in-memory FTS5 virtual table over decrypted text + source app + tags
   (and OCR text once F9 lands).
2. Rebuild it on unlock; never write it to disk in cleartext.
3. Swap the panel filter to query FTS5: substring + token + fuzzy, with match
   highlighting and live per-category counts.

## Needs

No new permission. GRDB FTS5.

## Find the detail

- `docs/feature-implementation.md` §6 (FTS5 search)
- `docs/design.md` §5.3 (Storage layout), §7.2
- code: `Storage/HistoryQuery.swift`, `Panel/HistoryPanelViewModel.swift`

## Done when

- Typing matches clip content, subsecond on ~5000 items.
- The index is gone from memory after lock.
