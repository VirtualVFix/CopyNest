# Fix 26 · Fragment purge reconciliation at launch

**Track:** Fix  **Order:** 43.2  **Status:** Done (2026-07-22; review SHIP)  **Depends on:** fix-25 (order only)

## Why

The partial-to-hideAll purge (feature-17 R4) runs once, inside a
fire-and-forget Task in `AppDelegate`. Two failure windows leave plaintext
fragments at rest under hide-all forever: the purge throws (`purgeFailed` is
logged and nothing retries), or the app quits before the Task runs. After
either, the old/new styles compare equal on every later settings write, so
`purgesStoredFragments` never fires again. The at-rest guarantee needs to
self-heal.

## Steps

1. On bootstrap, after the store opens: if `settings.secretMaskStyle ==
   .hideAll`, run `clearMaskFragments()`. Idempotent, cheap no-op UPDATE when
   nothing is stored.
2. Log fact-only, and only when rows actually changed (never a count, never
   content); stay silent on the every-launch no-op so the log does not fill
   with noise.
3. Tests first: store-level idempotency (second run is a no-op), the sweep
   clears rows a failed or skipped purge left behind, a partial style does NOT
   sweep at launch, and the changed/no-op logging split.

## Needs

- Nothing new: no permission, no migration, no schema change.
- Security notes (CLAUDE.md §6): failure direction is always less disclosure at
  rest. The sweep only NULLs columns; it never reads or decrypts payloads.

## Find the detail

- `Sources/CopyNestApp/AppDelegate.swift` (`applyStyleChange` flow, bootstrap)
- `Sources/CopyNestCore/Storage/ClipStore.swift` (`clearMaskFragments`)
- `Sources/CopyNestCore/Security/SecretMaskPolicy.swift` (`applyStyleChange`,
  `purgesStoredFragments`)
- Tests: `ClipStoreMaskFragmentsTests`

## Done when

- A simulated failed purge is reconciled on next launch: a hide-all user holds
  zero stored fragments after bootstrap regardless of past purge outcomes,
  pinned by tests. `swift build` + `swift test` green.
