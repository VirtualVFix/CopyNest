# Fix 27 · Ledger and plan-doc corrections (docs only)

**Track:** Fix  **Order:** 43.3  **Status:** Done (2026-07-23)  **Depends on:** fix-25 (doc ordering)

## Why

The 2026-07-22 audit found bookkeeping errors in the plan ledger and one
plan-vs-code contradiction left by feature-17. These are wrong today and
mislead plan selection; they should not wait for fix-23's post-fix-wave full
sync (which stays gated on fix-09..fix-22 and keeps its own scope).

## Steps

1. `docs/plan/PROGRESS.md`: fix the ui-19 execution-table row (`done*` to
   `todo`; the file's own "Planned, not yet started" section is right and the
   table is wrong); restore the `Done*` live-pass caveats on the ui-01/02/06
   rows; drop the stale uncommitted fix-14 "in progress (2026-07-05)" row edit
   (fix-14 never started; README and its plan file both say Planned).
2. `docs/plan/README.md`: ui-12 row to Done*, feature-13 row to Blocked,
   aligning wording with PROGRESS.md and the plan files.
3. `TODO.md`: split the checked "Implement logs storage system with settings
   UI" item; the storage half (feature-16) is done, the settings-UI half
   (ui-19) is not.
4. `docs/plan/feature-17-secret-mask-options.md`: amend Decision 5's
   "never log a fragment, a count, or a style value" line with the recorded
   choice: the style VALUE is logged, because feature-16 logs every settings
   field and a style name is configuration metadata, not content. Fragments
   and counts stay unloggable.

## Needs

- Docs only, no code, no tests to run beyond `swift test` staying green
  (untouched).

## Find the detail

- docs/plan/PROGRESS.md (execution table + "Notice rebuild" section),
  docs/plan/README.md (UI and Feature track tables), TODO.md,
  docs/plan/feature-17-secret-mask-options.md (Decision 5),
  `Sources/CopyNestCore/Models/Settings.swift` (`changeMessages`, the line the
  amendment records)

## Done when

- PROGRESS.md, README.md, and the plan-file headers agree for ui-19, ui-12,
  ui-01/02/06, feature-13, and fix-14.
- The feature-17 plan no longer contradicts `Settings.changeMessages`.
