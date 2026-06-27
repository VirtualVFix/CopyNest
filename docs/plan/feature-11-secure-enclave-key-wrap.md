# Feature 11 · Secure Enclave key wrap

**Track:** Feature  **Order:** 11  **Status:** Done* (2026-06-14; ECIES wrap + software fallback; permanent SE key verified manually in the signed .app; see PROGRESS.md)  **Depends on:** none

## Goal

Bind the master key to the device hardware. Today it sits in the Keychain
unwrapped; there is no Secure Enclave key.

## Steps

1. On Apple silicon, create an EC key with `kSecAttrTokenIDSecureEnclave`.
2. Wrap the master key with it; store only the wrapped form.
3. Software-only fallback on Intel (Tahoe still runs on Intel).
4. Handle the unwrap path on launch and on key rotation.

## Needs

No new entitlement. `Security` framework (`SecKeyCreateRandomKey`).

## Find the detail

- `docs/feature-implementation.md` §6 (Secure Enclave key wrap)
- `docs/design.md` §5.3, §6.2, §7.1
- code: `Security/MasterKeyStore.swift`, `Security/CryptoBox.swift`

## Done when

- On Apple silicon the master key is unusable without the SE key.
- Intel still works via the software fallback.
