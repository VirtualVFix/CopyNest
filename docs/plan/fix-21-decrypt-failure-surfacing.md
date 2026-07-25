# Fix 21 · Decrypt-failure surfacing (no more silent loss)

**Track:** Fix  **Order:** 51  **Status:** Done (2026-07-25; classify taxonomy + per-session ledger + unreadable row state + decryptFailure/secureEnclaveFallback notices + truthful key provenance; re-review SHIP)  **Depends on:** fix-20 (key store), feature-15 (notice engine)

## Why

2026-07-04 audit, crypto findings F5, F6. Every decrypt-failure path is silent:
`HistoryQuery` swallows failures as `try? ... continue` / nil / ""
(`HistoryQuery.swift:257-258, 521-522`), the row's `key_id` column is written once
and never read back (`SealedPayload.keyID` is populated from `crypto.keyID` at
read time, and `open()` ignores it), and a GCM auth failure (tampering, the exact
thing the AAD buys detection of) produces zero signal. Key mismatch after a fix-20
edge case, tampering, and corruption all look like "rows quietly missing".
Separately, if a mis-signed RELEASE build ever hits the `-34018` software
fallback, the app runs on the raw software key forever with only an info log line
(`SecureEnclaveMasterKeyStore.swift:64-68`, `AppDelegate.swift:169`).

## Steps

1. Read the row `key_id` back and compare against `crypto.keyID` before opening;
   classify failures: key mismatch vs GCM auth failure vs corrupt payload.
2. Count failures per query pass and surface once: a metadata-only log line (ids
   and failure class only, never content) plus an advisory notice when the count
   is non-zero ("N items could not be decrypted"), debounced so a broken row does
   not spam every reload.
3. In release builds, a Secure Enclave → software fallback at startup posts a
   notice (advisory, but non-suppressible is worth considering in the detail
   phase since it is a standing security downgrade; it must NOT be a permission
   kind, those are reserved). DEBUG/`swift test` keeps the quiet fallback.
4. Leave the read paths fail-soft (a bad row must never crash the panel); the
   change is visibility, not behavior.

## Needs

- No new permissions. Metadata-only logging discipline (CLAUDE.md §6): failure
  class, counts, keyIDs; never plaintext, never ciphertext.
- Test-first: a row sealed under a different key surfaces one mismatch signal and
  renders masked/absent without crashing; a tampered ciphertext surfaces an
  auth-failure signal; a clean store surfaces nothing; the SE-fallback notice
  fires only on the release-configured path.

## Find the detail

- `Sources/CopyNestCore/Storage/HistoryQuery.swift:256-258, 519-537`
- `Sources/CopyNestCore/Security/CryptoBox.swift:41-45`
- `Sources/CopyNestCore/Storage/ClipStore.swift:131` (key_id column)
- `Sources/CopyNestCore/Security/SecureEnclaveMasterKeyStore.swift:64-80`
- feature-15 (notice kinds), feature-16 (log store)

## Done when

- Key mismatch, tamper, and corruption each produce a visible, metadata-only
  signal exactly once per occurrence; clean stores stay silent; release SE
  fallback is user-visible. All pinned by tests.
- `swift build` + `swift test` green.
