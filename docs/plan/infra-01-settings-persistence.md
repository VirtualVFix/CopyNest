# Infra 01 · Settings persistence

**Track:** Infra (inserted)  **Order:** before ui-01  **Status:** Done  **Depends on:** none

## Why this exists

Discovered while implementing feature-02: `AppSettings` lived only in memory
(`AppDelegate.settings` is an in-memory `@Published` defaulting to
`AppSettings.default`). Nothing loaded or saved it, so every user change (TTLs,
denied apps, auto-paste, max items, watched folders, the new launch-at-login flag)
silently reset on relaunch. ui-01 and three later UI plans add view toggles that
would have inherited the same problem. The user chose to fix persistence first.

## Goal

Persist `AppSettings` across launches so every setting sticks.

## Steps (done)

1. `Sources/CopyNestCore/Storage/SettingsStore.swift`: a small store that JSON-encodes
   `AppSettings` into UserDefaults (`save`) and decodes it back (`load`), degrading to
   `.default` on a missing or corrupt blob. The key carries a `.v1` schema suffix.
2. `AppDelegate.bootstrap()`: load persisted settings as the first step, before the
   poller / coordinator / screenshot watcher are built, so they start from saved values.
3. `AppDelegate.update(settings:)`: save on every settings write.

## Why UserDefaults JSON (security)

Settings are configuration plus security-scoped folder bookmarks (which are *meant*
to be persisted). No clipboard content and no encryption keys are written here, so
plain JSON in the app's sandboxed UserDefaults is appropriate. The master key stays
in the Keychain; clip payloads stay in the encrypted store.

`AppSettings.init(from:)` already decodes field-by-field with `decodeIfPresent ??
fallback`, so a blob from an older build that lacks newer fields still loads (the
missing fields take defaults). That back-compat path is now exercised through the
store.

## Done when

- A setting changed in one launch is still in effect after relaunch. (Covered by
  `SettingsStoreTests` round-trip; full end-to-end needs a real run.)
- A missing or corrupt blob loads `.default` without crashing. (Tested.)

## Interaction with feature-02

`launchAtLogin` is loaded from disk like everything else, then re-hydrated from the
OS login-item state at the end of `bootstrap()`. The OS registration stays the source
of truth for that one flag (it can drift if the user toggles the item in System
Settings); the persisted value just seeds it.
