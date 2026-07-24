# Fix 20 · Master key store hardening

**Track:** Fix  **Order:** 50  **Status:** Done (2026-07-25; committed-state-first factory, add-only creation, DP keychain migration + tombstone, corruptItem; review SHIP; SE+DP composite on the signed-app manual checklist)  **Depends on:** feature-11 (SE key wrap)

## Why

2026-07-04 audit, crypto findings F1-F4, F9. The sealing, AAD discipline, and
migration ordering are sound; the edges are not:

1. **Probe-only store selection can orphan history.**
   `MasterKeyStoreFactory.make()` (`MasterKeyStoreFactory.swift:13-20`) picks the
   store purely from `SecureEnclaveProbe.isAvailable()`, which returns false on ANY
   `SecKeyCreateRandomKey` failure (`SecureEnclaveKeyWrap.swift:124-142`), not just
   missing hardware. One transient probe failure on a machine with SE-wrapped
   history selects the software store, which finds no raw item and silently mints a
   fresh key (`MasterKeyStore.swift:25-28`); the next good launch unwraps the OLD
   key and `try? legacy.deleteRaw()` (`SecureEnclaveMasterKeyStore.swift:49`)
   destroys the blip key, permanently orphaning clips captured during the blip.
2. **First-creation race.** `loadOrCreate()` is fetch-then-rotate with
   delete-then-add (`MasterKeyStore.swift:25-35, 81-98`; same shape in
   `SecureEnclaveMasterKeyStore.swift:139-159`): two concurrent callers both see
   not-found, both rotate, and the loser keeps sealing rows under a deleted key.
   No `errSecDuplicateItem` reconciliation.
3. **A unit test targets the production Keychain item.**
   `MasterKeyStoreFactoryTests.swift:56-60` omits the `legacy:` service override,
   so the suite's steady-state path runs `deleteRaw()` against
   `ai.copynest.MasterKey`/`primary` on the developer's real login keychain.
4. **Accessibility class not actually enforced.** No
   `kSecUseDataProtectionKeychain` anywhere, so the generic-password items land in
   the legacy file keychain where `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
   is accepted but not enforced as specified.
5. **Corrupt-item error is misleading.** A present item with a missing/unparseable
   `kSecAttrGeneric` keyID throws `keychainFailure(errSecSuccess)`
   (`MasterKeyStore.swift:49-57`, `SecureEnclaveMasterKeyStore.swift:125-133`).

## Steps

1. Factory decides from COMMITTED state first: wrapped blob present → SE store
   (even if the probe blips; its fail-loud guard then applies); raw software item
   present and no wrapped blob → software store; only a genuinely fresh install
   consults the probe.
2. Make first creation race-safe: add-first, and on `errSecDuplicateItem` re-fetch
   and use the winner; remove the unconditional delete from `store()` (update in
   place or add-then-verify). Audit callers of the public `rotate()` (it destroys
   the key with no re-encryption; it should not be casually reachable).
3. Point the test at an injected test service everywhere (and add a guard that
   test stores never construct with the production service/account).
4. Adopt `kSecUseDataProtectionKeychain: true` for the app's items, with a
   read-legacy-then-migrate path for existing installs, and keep a fallback for
   unsigned dev/`swift test` runs where the data-protection keychain is
   unavailable. This is the riskiest step; detail phase specifies the migration
   matrix (signed app, unsigned binary, pre-existing legacy item).
5. Fix the corrupt-item error mapping (a dedicated `corruptItem` case, not
   `errSecSuccess`).

## Needs

- No new entitlements (keychain-access-group already declared). Security-critical
  (CLAUDE.md §6): key management; every step test-first against fake/injected
  Keychain seams, with the migration matrix pinned.
- Invariants to hold: keyID byte-preservation across every path (AAD continuity);
  steady-state unwrap failure still fails loud, never mints a key; no key material
  logged.

## Find the detail

- `Sources/CopyNestCore/Security/MasterKeyStoreFactory.swift`
- `Sources/CopyNestCore/Security/MasterKeyStore.swift:25-35, 49-57, 81-98`
- `Sources/CopyNestCore/Security/SecureEnclaveMasterKeyStore.swift:39-68, 125-159`
- `Sources/CopyNestCore/Security/SecureEnclaveKeyWrap.swift:124-142`
- `Tests/CopyNestCoreTests/MasterKeyStoreFactoryTests.swift`,
  `SecureEnclaveMasterKeyStoreTests.swift`

## Done when

- A committed store type survives a probe blip (no silent re-key); concurrent
  first launches converge on one key; `swift test` can never touch the production
  Keychain item; items use the data-protection keychain in the signed app with a
  proven legacy migration; corrupt items throw a truthful error. All pinned by
  tests; the SE paths re-verified manually in the signed .app (feature-11 rule).
- `swift build` + `swift test` green.
