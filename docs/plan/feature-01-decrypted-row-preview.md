# Feature 01 · Decrypted row preview

**Track:** Feature  **Order:** 1  **Status:** Done (2026-06-09, see PROGRESS.md)  **Depends on:** none

## Goal

Show real clip content in the panel. Today `HistoryRow.preview` is always empty,
which blocks search and the preview pane. This is the first domino in the backlog.

## Steps

1. When building a `HistoryRow`, decrypt a short text preview (first ~140 chars)
   from the stored payload.
2. Keep the preview in memory only; never persist it in cleartext.
3. Skip preview for credential / concealed items (they stay masked).
4. Drop the empty-string placeholder so rows render the real snippet.

## Needs

No new permission. Reuses the existing `CryptoBox` decrypt path.

## Find the detail

- `docs/feature-implementation.md` §6 (Decrypted row preview)
- code: `Storage/HistoryQuery.swift` (the `preview` TODO), `Storage/ClipStore.swift`,
  `Security/CryptoBox.swift`

## Done when

- Text/link/code rows show a real snippet; credential rows stay masked.
- Search (F3) and the preview pane (U5) have content to read.
