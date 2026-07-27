# Feature 11 · Secure Enclave key wrap: detailed implementation plan (probe-revised)

**Track:** Feature  **Order:** 11  **Status:** Done* (2026-06-14; shipped, later hardened by fix-20/fix-21)  **Depends on:** none (extends the shipped
key seam: `MasterKeyStoring` / `KeychainMasterKeyStore`, which `CryptoBox` consumes via
`(key: SymmetricKey, keyID: UUID)`, constructed once in `AppDelegate.bootstrap()`)
**Companion to:** `docs/plan/feature-11-secure-enclave-key-wrap.md` (scope + done-criteria)

> **Probe note (read first — it changes the test strategy).** This plan was written against a
> **live Secure Enclave probe on the build host** (Apple silicon, macOS 15.7.7, SDK 26.2, Swift 6.2).
> Two facts the probe SETTLED, both load-bearing:
> 1. **The ECIES wrap/unwrap path works and is exact.** A *transient* SE P-256 key
>    (`kSecAttrTokenIDSecureEnclave`, `isPermanent: false`, AC = `.privateKeyUsage` +
>    `WhenUnlockedThisDeviceOnly`) created with no entitlement/signature; `SecKeyCreateEncryptedData`
>    with `.eciesEncryptionCofactorVariableIVX963SHA256AESGCM` wrapped a 32-byte master key →
>    **113 bytes**, and `SecKeyCreateDecryptedData` round-tripped it **exactly**. So the crypto is
>    real and the wrapped-blob size is known.
> 2. **A *permanent* SE key (`isPermanent: true`) CANNOT be created from a `swift test` binary.**
>    The probe tried `isPermanent: true` (with and without an `applicationTag`) **unsigned** AND
>    **ad-hoc-signed**: every variant failed with **`-34018` (`errSecMissingEntitlement`)**. Ad-hoc
>    signing a `keychain-access-groups` entitlement whose group lacks a valid Team-ID prefix makes
>    the kernel **SIGKILL** the process (exit 137). **Conclusion that reshapes the prompt's
>    assumption:** the *permanent*-SE-key path is **NOT** headless/CI-testable — it requires the
>    properly-signed, provisioned `.app` (the `keychain-access-groups` group is
>    `$(AppIdentifierPrefix)ai.copynest.CopyNest`, which only resolves under real signing). The
>    **transient**-key crypto IS headless-testable. The plan splits the tests on exactly this line
>    (decision 6): the wrap/unwrap *logic* and the migration/fallback *logic* are headless via a
>    transient-key (or fake) seam; the *permanent persisted* SE key is a **MANUAL, signed-app** gate.

This is the implementation-ready plan against HEAD. One sentence frames the design: **CopyNest binds
the master key to device hardware by adding a `SecureEnclaveMasterKeyStore` that conforms to the
existing `MasterKeyStoring` protocol — it creates/looks-up a permanent non-extractable Secure-Enclave
P-256 key (`.privateKeyUsage` only, NO biometric), wraps the 256-bit master key with that key's
public half via one ECIES call (`.eciesEncryptionCofactorVariableIVX963SHA256AESGCM`, proven), and
persists ONLY the wrapped blob + the `keyID` in the Keychain — behind a `MasterKeyStoreFactory` that
returns the SE-backed store on SE-capable hardware and the existing `KeychainMasterKeyStore`
(software) on older Intel, with a one-time idempotent migration that reads any existing RAW Keychain
key, re-wraps it under a fresh SE key PRESERVING the `keyID` (so `CryptoBox` AAD is unchanged), and
deletes the raw item — keeping `AppDelegate`'s two-line construction working through the factory and
leaving the `CryptoBox`/`ClipStore`/index/OCR layers entirely untouched.** This is a SECURITY feature:
it turns "the master key sits in the Keychain as plaintext" into "the master key at rest is ciphertext
that is unrecoverable without a hardware-bound, non-extractable SE private key." It is **not** the
Touch-ID lock (feature-05 owns that) — feature-11 unwraps **silently** on every launch.

## Overview

What exists at HEAD that this plan builds on:

- **`MasterKeyStoring` is the one seam every key consumer goes through.**
  `Security/MasterKeyStore.swift:11` declares `protocol MasterKeyStoring: Sendable` with two methods,
  `loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID)` and `rotate() throws -> (...)`. The new
  SE store is a **second conformer** to this exact protocol — no signature change, so every caller is
  source-compatible. (Decision 4 picks "new conformer" over "decorator", justified there.)
- **`KeychainMasterKeyStore` is BOTH the software fallback AND the migration source.**
  (`MasterKeyStore.swift:16`.) Today it stores the **raw 256-bit key** as `kSecValueData` in a
  generic-password item (`service = "ai.copynest.MasterKey"`, `account = "primary"`), the `keyID`
  UUID string in `kSecAttrGeneric`, accessibility `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
  (`:69`–`:78`). The SE store reuses this storage *shape* for the wrapped blob and reuses
  `KeychainMasterKeyStore` verbatim as the Intel fallback. Its `fetch()` (`:37`) is also exactly the
  read the migration calls to detect-and-lift the legacy raw key.
- **`CryptoBox` consumes `(SymmetricKey, keyID)` and the `keyID` is AAD — it MUST survive wrapping
  byte-for-byte.** `CryptoBox.init(key:keyID:)` (`CryptoBox.swift:13`) stores both; `seal`
  authenticates with `aad` from the caller and `keyID` rides in the `SealedPayload`
  (`CryptoBox.swift:18`–`26`), and `ClipStore`'s AAD is `item id + UTI list` (design §6.2) — but the
  **`keyID` is the identity that ties every sealed row to its key**. If the migration changed the
  `keyID`, every existing row would fail to open. **Therefore the migration preserves the existing
  `keyID` and only changes how the key MATERIAL is stored (raw → wrapped).** The plan never re-keys;
  rotation is the only thing that mints a new `keyID`, and it does so for BOTH stores identically.
- **The store is constructed in exactly ONE place, with two lines.** `AppDelegate.bootstrap()`
  (`AppDelegate.swift:111`–`113`): `let keyStore = KeychainMasterKeyStore()` then
  `let (key, keyID) = try keyStore.loadOrCreate()`, fed straight into `CryptoBox(key:keyID:)`. **The
  factory swaps line 111 only** (`let keyStore = MasterKeyStoreFactory.make()`); line 112–113 are
  unchanged because the factory returns a `MasterKeyStoring`. No other production call site exists
  (confirmed by grep: only `AppDelegate.swift:111`–`112`).
- **`ScreenRecordingDetector` is the in-repo precedent for an OS-edge capability split into a live
  edge + a pure, headless-tested decision** (`Security/ScreenRecordingDetector.swift`): the live OS
  call (`detect()` → `CGWindowListCopyWindowInfo`, `:40`) is split from the PURE decision
  (`detect(windows:)`, `:49`) the tests drive with canned data. **The SE store mirrors this:** the
  impure edge is the `SecKey…` Keychain/Enclave calls (the wrap/unwrap/create/lookup); the pure,
  testable surface is the ECIES round-trip over an *injectable key provider* and the
  migration/fallback *decisions*, which a transient-key (headless) and a fake provider drive without a
  permanent SE key.
- **`CopyNest.entitlements` already ships `keychain-access-groups`.**
  (`Sources/CopyNestApp/Resources/CopyNest.entitlements:38`–`42`,
  `$(AppIdentifierPrefix)ai.copynest.CopyNest`, commented "Used: Keychain master-key storage".) **This
  is the entitlement the permanent SE key needs.** No NEW entitlement is required — but the probe shows
  it is precisely this group (and the real signing/provisioning behind `$(AppIdentifierPrefix)`) that
  unblocks the permanent-key create (`-34018` without it). This is the one signed-app verification
  (decision 3 / risk 1).

The binding rules this plan inherits:

- **CLAUDE.md §6 / design §6.2 — encryption invariants:** items at rest are AES-256-GCM, AAD = item
  id + UTI list, key from the Keychain. Wrapping the master key changes only **where the key material
  lives at rest** (raw → SE-wrapped ciphertext); the per-item crypto, the AAD, and the `keyID` are
  untouched. The unwrapped key in memory is byte-identical to today's.
- **CLAUDE.md §5 version matrix / `if #available`:** deployment floor is macOS 15.0 (`Package.swift`
  `.macOS(.v15)` + `project.yml` `15.0`, kept in sync). **Every API this feature uses is far below the
  floor** — `SecKeyCreateRandomKey` (10.12), `kSecAttrTokenIDSecureEnclave` (10.12),
  `SecKeyCreateEncryptedData`/`SecKeyCreateDecryptedData` (10.12),
  `.eciesEncryptionCofactorVariableIVX963SHA256AESGCM` (10.12). **No `#available` gate is needed**
  (decision 7); the SE-vs-software branch is a *hardware* check at runtime, not an OS-version check.
- **CLAUDE.md §6 — no plaintext logging:** the store logs only outcomes (created / migrated / fell
  back / rotated) — never the key, never the wrapped blob, never the `keyID` beyond a redacted marker.
- **The pure-seam / injectable discipline** (ScreenRecordingDetector, the OCR seam, the `PIITagging`
  seam): the OS-touching `SecKey…` code is the impure edge; everything a unit test reaches is the
  ECIES round-trip and the migration/fallback decisions, driven by a transient-key provider or a fake.

### The decisions, locked

1. **Wrap mechanism: ECIES via `SecKeyCreateEncryptedData`/`SecKeyCreateDecryptedData` with
   `.eciesEncryptionCofactorVariableIVX963SHA256AESGCM` — chosen over ECDH-derive-KEK.** The probe
   proved this is **one call each way** and round-trips a 32-byte master key exactly (→ 113-byte
   wrapped blob). ECIES with this algorithm internally does the ECDH cofactor agreement + X9.63 KDF
   (SHA-256) + AES-GCM with a per-operation ephemeral key and a variable IV, so CopyNest writes **no**
   key-agreement, KDF, nonce, or AES-GCM code of its own.
   - **Wrap (anywhere):** `SecKeyCopyPublicKey(seKey)` → `SecKeyCreateEncryptedData(pub, algo,
     masterKeyData)`. The public key can wrap with the private key never leaving the enclave.
   - **Unwrap (in the enclave):** `SecKeyCreateDecryptedData(seKey, algo, wrappedBlob)` — the SE
     performs the decrypt; the private key material never exits.
   - **Why not ECDH-derive-KEK + manual AES-GCM:** that path is `SecKeyCopyKeyExchangeResult` →
     HKDF/X9.63 → our own `AES.GCM.seal` with our own nonce management — three more moving parts, our
     own nonce-reuse risk, and a hand-rolled KEK format to version. ECIES is the **proven, single-call,
     self-describing** path; the wrapped blob carries its own ephemeral pubkey + IV. **Locked: ECIES.**
   - Guard with `SecKeyIsAlgorithmSupported(pub, .encrypt, algo)` / `(seKey, .decrypt, algo)` before
     use (the probe confirmed both return true on SE hardware); a `false` is treated as
     "SE-incapable" and triggers the software fallback (decision 4).

2. **SE access control = `.privateKeyUsage` ONLY — NO biometric, NO `.userPresence`.** The master key
   is unwrapped **on every app launch** and **silently for every capture** (the coordinator seals each
   stored clip with the in-memory key). Gating the SE *key* on Touch ID (`.userPresence` /
   `.biometryCurrentSet`) would pop a Touch-ID prompt at launch and potentially per unwrap — exactly
   the "constant prompting" the feature must avoid. The access control is:
   ```
   SecAccessControlCreateWithFlags(kCFAllocatorDefault,
       kSecAttrAccessibleWhenUnlockedThisDeviceOnly,   // device-unlock is the gate
       .privateKeyUsage,                               // ONLY this flag — no biometric
       &error)
   ```
   `WhenUnlockedThisDeviceOnly` means the key is usable only while the device is unlocked and never
   leaves this device (no iCloud Keychain, no backup) — the same accessibility class the raw key uses
   today (`MasterKeyStore.swift:75`). **Feature-05 owns the Touch-ID LOCK** (panel-open / reveal
   gating, via `LAContext`); feature-11 stays **silent** at the key layer. **Locked:
   `.privateKeyUsage` only.** (Justification restated in the Security note as a non-goal.)

3. **Permanent SE key storage + identity.** Create with `kSecAttrIsPermanent: true` and a stable
   `kSecAttrApplicationTag` (`Data("ai.copynest.enclave.masterwrap".utf8)`); the private key material
   stays in the enclave and only a token reference persists in the Keychain. Lookup on launch is by
   that tag. The attrs:
   - **Create** (`kSecPrivateKeyAttrs`): `kSecAttrIsPermanent: true`, `kSecAttrApplicationTag: tag`,
     `kSecAttrAccessControl: <AC from decision 2>`. Top-level:
     `kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom`, `kSecAttrKeySizeInBits: 256`,
     `kSecAttrTokenID: kSecAttrTokenIDSecureEnclave`.
   - **Lookup**: `kSecClass: kSecClassKey`, `kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom`,
     `kSecAttrApplicationTag: tag`, `kSecAttrTokenID: kSecAttrTokenIDSecureEnclave`,
     `kSecReturnRef: true`.
   - **Access group under the sandbox:** the create/lookup inherit the app's
     `keychain-access-groups` (`$(AppIdentifierPrefix)ai.copynest.CopyNest`, already shipped). The
     implementer should NOT set `kSecAttrAccessGroup` explicitly unless the signed-app verification
     shows the default group is wrong — leaving it unset lets the entitlement's first group apply,
     which is the documented behavior. **THE ONE SIGNED-APP UNKNOWN (probe-confirmed):** the permanent
     create returns `-34018` from ANY non-properly-signed binary (`swift test`, ad-hoc). It only
     succeeds in the provisioned `.app`. So "the permanent key + the access group are correct under the
     App Sandbox" is the single manual gate (risk 1; Step 8). Everything ELSE (the ECIES crypto, the
     migration logic, the fallback selection) is provable headless with a transient key / fake.

4. **Hardware fallback: a `MasterKeyStoreFactory` returning a NEW conformer
   `SecureEnclaveMasterKeyStore` on SE hardware, the existing `KeychainMasterKeyStore` otherwise —
   conformer chosen over decorator.** Detection is **functional, not a model-string check**: ask the
   OS to make (or look up) an SE key and treat the *specific* failure (no SE token /
   `errSecUnimplemented` / `-34018`-when-also-unsigned vs the real `errSecMissingEntitlement` in a
   signed app) as "fall back to software." A model-name allowlist ("is this an M-series / T2?") is
   brittle; the authoritative answer is "can the Enclave mint a key here."
   - **Why a NEW conformer, not a wrapping decorator:** a decorator (`SEWrapped(KeychainStore)`) would
     have to reach *into* the inner store's private `store/fetch` to swap raw-bytes for wrapped-bytes,
     or store a second item — coupling two layouts. A clean `SecureEnclaveMasterKeyStore` owns its OWN
     Keychain item (the wrapped blob + `keyID`), so the two stores are independent and the factory just
     picks one. The software fallback (`KeychainMasterKeyStore`) is reused **unchanged**.
   - **Factory shape:**
     ```swift
     enum MasterKeyStoreFactory {
         static func make() -> MasterKeyStoring {
             if SecureEnclaveMasterKeyStore.isAvailable() {
                 return SecureEnclaveMasterKeyStore()
             }
             return KeychainMasterKeyStore()   // older Intel: software fallback, unchanged
         }
     }
     ```
   - `isAvailable()` attempts a **transient** SE key create (`isPermanent: false` — which the probe
     proved works WITHOUT entitlement, so the availability check itself never trips `-34018` on a
     capable machine) and returns `true` iff it succeeds AND
     `SecKeyIsAlgorithmSupported(pub, .encrypt, algo)`. On non-SE hardware the transient create fails
     (no `setoken`), `isAvailable()` returns `false`, and the factory yields the software store. The
     transient probe key is discarded immediately (not permanent → nothing to clean up).
   - **CRITICAL — runtime fallback when the PERMANENT key can't be created (the unsigned-on-SE-hardware
     case).** `isAvailable()` (transient) returns `true` on SE hardware EVEN in an unsigned context
     (`make run`, `swift test`), but the actual `loadOrCreate()` creates a PERMANENT key, which returns
     `-34018 errSecMissingEntitlement` in any non-properly-signed binary. So the factory committing to
     the SE store on `isAvailable()` alone is NOT enough: `SecureEnclaveMasterKeyStore.loadOrCreate()`
     (and `rotate()`) MUST catch the permanent-key-create/lookup failing with
     `errSecMissingEntitlement` (`-34018`) — and any "no SE token" / `errSecUnimplemented` — and
     **gracefully fall back to `KeychainMasterKeyStore().loadOrCreate()` (software)**. Net behavior:
     properly-signed `.app` on SE hardware → real SE wrap; unsigned `make run` / `swift test` on SE
     hardware → software (the raw-key path, UNCHANGED, so the documented unbundled smoke run keeps
     working); non-SE hardware → software. Without this, `make run` on an Apple-silicon dev machine
     throws on launch — a regression. The fallback is the same `KeychainMasterKeyStore` the factory
     would have returned, so it must NOT migrate/delete anything (it just uses the raw item as today).
     A test asserts that an SE store whose permanent-create is stubbed to throw `-34018` returns a
     working software-backed key instead of throwing.

5. **Migration (the real net-new risk): raw → SE-wrapped, idempotent, `keyID`-preserving.** Existing
   installs have the RAW key in the Keychain generic-password item. `SecureEnclaveMasterKeyStore`'s
   `loadOrCreate()` resolves in this order:
   1. **SE-wrapped item present** → unwrap with the SE key (`SecKeyCreateDecryptedData`), return
      `(SymmetricKey(data: unwrapped), keyID)`. (Steady state after first run.)
   2. **No SE-wrapped item, but a legacy RAW item present** → MIGRATE: read the raw key + its `keyID`
      (the existing `kSecValueData` + `kSecAttrGeneric` shape), ensure the SE key exists (create if
      needed), wrap the raw key with the SE public key, **store the wrapped blob under the SAME
      `keyID`**, then **DELETE the raw item**. Return `(rawKey, keyID)` — the in-memory key and `keyID`
      are byte-identical to before, so every existing sealed row still opens (AAD unchanged).
   3. **Neither present (fresh install)** → create the SE key, mint a fresh 256-bit master key + new
      `keyID`, wrap, store. Return `(newKey, newKeyID)`.
   **Idempotency:** if the app crashes mid-migration, the next launch re-evaluates: if the SE-wrapped
   item already exists (step 1) it's done; if only the raw item exists (the wrapped write failed before
   the raw delete) step 2 re-runs harmlessly (re-wrap same `keyID`, re-delete). The raw delete is the
   LAST step, so the raw key is never lost before the wrapped form is durably written.
   **Storage layout (explicit):**
   | Lives where | Class | service / account / tag | Contents |
   |---|---|---|---|
   | SE private key | `kSecClassKey` | `applicationTag = ai.copynest.enclave.masterwrap` | enclave token ref (no extractable material) |
   | Wrapped master key + keyID | `kSecClassGenericPassword` | `service = ai.copynest.MasterKey.wrapped`, `account = primary` | `kSecValueData = <113-byte ECIES blob>`, `kSecAttrGeneric = <keyID utf8>` |
   | (legacy, deleted on migrate) | `kSecClassGenericPassword` | `service = ai.copynest.MasterKey`, `account = primary` | the old RAW key — removed after migration |
   The wrapped generic-password item uses a **distinct service** (`…MasterKey.wrapped`) so the
   migration can tell "raw present" from "wrapped present" by which service returns a hit, and so a
   half-migrated state is unambiguous.

6. **Test strategy split on the probe's hard line: headless (transient-key + fake) for crypto +
   migration + fallback LOGIC; the permanent persisted SE key is MANUAL-only (signed app).** The probe
   proved the *permanent* key cannot be created under `swift test` (`-34018`; ad-hoc SIGKILL). So,
   contrary to the prompt's "real-SE test runs on this host," **there is no gated-real-permanent-SE
   unit test** — that path is the manual signed-app gate (Step 8). What IS headless:
   - **(a) Transient-key ECIES round-trip** — a Core test creates a *transient* SE key (the probe path
     that works unsigned), wraps + unwraps a random 32-byte key, asserts equality and a 113-byte blob.
     This proves the wrap/unwrap CODE on real SE hardware **without** persistence/entitlement. **Gated
     on SE availability** (skip on non-SE CI) and **leaves no residue** (transient key = nothing to
     clean up).
   - **(b) Migration / fallback / store LOGIC over a FAKE key-wrap provider** — the
     `SecureEnclaveMasterKeyStore` is built over an injectable `KeyWrapping` provider (the impure SE
     edge behind a protocol, ScreenRecordingDetector-style). A `FakeKeyWrap` (deterministic
     XOR/identity "wrap") drives the migration ordering, idempotency, `keyID`-preservation, and
     raw→wrapped→delete transitions against an **in-memory fake Keychain** — fully deterministic, no SE,
     no entitlement, runs on any CI.
   - **SE-availability gate** for test (a): `SecureEnclaveMasterKeyStore.isAvailable()` (the transient
     create probe) → `try XCTSkipUnless(...)`. Residue cleanup for any test that DOES touch the real
     Keychain: a UNIQUE per-test `applicationTag`/`service` (UUID-suffixed) and a `tearDown` that
     `SecItemDelete`s both the key and the generic-password item — but note (a) uses only a transient
     key, so its residue is nil by construction.
   - **Estimated new test count:** baseline **481** (latest `swift test`). New: ~3 (transient-SE
     round-trip, availability-gated) + ~7 (fake-provider migration/fallback/store logic) + ~2
     (factory selection + `keyID`-preservation) ≈ **+12 → ≈493**. Green is the bar.

7. **macOS matrix — all APIs below the floor; no `#available`; no new entitlement.** Apple silicon
   (M-series) and T2 Intel have a Secure Enclave → SE-backed store. Older Intel (no SE; Tahoe still
   runs on some) → software `KeychainMasterKeyStore`. The branch is a **hardware** decision
   (`isAvailable()`), not an OS-version one — `SecKeyCreateRandomKey`, `kSecAttrTokenIDSecureEnclave`,
   the ECIES algorithm, and `SecKeyCreate{En,De}cryptedData` are all macOS 10.12+, far below the 15.0
   floor, so **no `if #available` is needed anywhere**. **No new entitlement:** the permanent SE key
   uses the already-shipped `keychain-access-groups` (decision 3); the probe confirms no additional
   key is required (the `-34018` is the *absence of real signing*, not a missing entitlement KEY).

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Security/SecureEnclaveKeyWrap.swift` **(new)** | The impure SE edge behind a `KeyWrapping` protocol (`func wrap(_:) throws -> Data`, `func unwrap(_:) throws -> SymmetricKey`, plus key create/lookup), and the real `SecureEnclaveKeyWrap` conformer: permanent-key create/lookup by `applicationTag` (decision 3 attrs), `SecKeyCopyPublicKey` + `SecKeyCreateEncryptedData`/`SecKeyCreateDecryptedData` with `.eciesEncryptionCofactorVariableIVX963SHA256AESGCM` (decision 1), the `.privateKeyUsage`-only access control (decision 2), and a static `transientKeyCreatable()` used by availability detection. The ONLY place that touches `SecKey…` — mirrors `ScreenRecordingDetector.detect()` as the live edge. |
| `Sources/CopyNestCore/Security/SecureEnclaveMasterKeyStore.swift` **(new)** | `final class SecureEnclaveMasterKeyStore: MasterKeyStoring, @unchecked Sendable`. `loadOrCreate()` runs the migration/resolution order (decision 5); `rotate()` mints a new master key + `keyID`, wraps, stores (replacing the wrapped item), returns. Holds a `KeyWrapping` (default real, injectable fake) + the Keychain read/write of the wrapped generic-password item (reuses `KeychainMasterKeyStore`'s item shape but a distinct `service`). `static func isAvailable() -> Bool` (the transient-key probe + `SecKeyIsAlgorithmSupported`). |
| `Sources/CopyNestCore/Security/MasterKeyStoreFactory.swift` **(new)** | `enum MasterKeyStoreFactory { static func make() -> MasterKeyStoring }` — SE store on `SecureEnclaveMasterKeyStore.isAvailable()`, else `KeychainMasterKeyStore()` (decision 4). The single decision point the app calls. |
| `Sources/CopyNestCore/Security/MasterKeyStore.swift` | No protocol change. Add ONE non-breaking affordance: expose a way for the SE store to read the legacy raw item + its `keyID` for migration WITHOUT duplicating the query — either a `KeychainMasterKeyStore.fetchRaw() -> (SymmetricKey, UUID)?` (a thin internal accessor wrapping the existing private `fetch()`) and a `deleteRaw()`, OR keep `fetch()`/the delete query as `internal` so the SE store reuses them. (The existing `store`/`fetch` logic is otherwise untouched; `KeychainMasterKeyStore` stays the software fallback verbatim.) |
| `Sources/CopyNestApp/AppDelegate.swift` | Line 111 only: `let keyStore = KeychainMasterKeyStore()` → `let keyStore = MasterKeyStoreFactory.make()`. Lines 112–113 (`loadOrCreate()` → `CryptoBox(key:keyID:)`) UNCHANGED — the factory returns a `MasterKeyStoring`. (Optional: a one-line OSLog "key store: secure-enclave|software" at info, no key material.) |
| `Sources/CopyNestApp/Resources/CopyNest.entitlements` | **No change** — `keychain-access-groups` already ships and is the entitlement the permanent SE key needs (decision 3/7). Listed here only to assert "verified, not edited." |
| `docs/design.md` §6.2 | Update the "Implementation status (v0.1)" paragraph: the Secure Enclave key wrap is now SHIPPED on SE hardware (ECIES wrap of the master key under a permanent `.privateKeyUsage`-only SE P-256 key; software fallback on non-SE Intel; the wrapped blob + `keyID` replace the raw Keychain key; `keyID`/AAD unchanged). Note the manual signed-app verification of the permanent key. |
| `docs/feature-implementation.md` §2 (row 89) / §6 | Row 89 "Secure Enclave key wrap | Planned | absent" → Shipped, `Security/SecureEnclaveMasterKeyStore.swift` + `SecureEnclaveKeyWrap.swift` + `MasterKeyStoreFactory.swift`. §6 "Secure Enclave key wrap: Planned…" → Shipped: ECIES, `.privateKeyUsage` only, migration, software fallback, no new entitlement. |
| `CLAUDE.md` §6 (encryption reference) | Note the SE wrap shipped: master key is hardware-wrapped (ECIES) under a non-extractable SE key on Apple-silicon/T2; software fallback on older Intel; silent unwrap (NOT the Touch-ID lock); `keyID`/AAD preserved across migration. |
| `Tests/CopyNestCoreTests/SecureEnclaveKeyWrapTests.swift` **(new)** | The **availability-gated transient-SE** round-trip suite (`XCTSkipUnless(SecureEnclaveMasterKeyStore.isAvailable())`): transient SE key wraps→unwraps a 32-byte key exactly, 113-byte blob, `SecKeyIsAlgorithmSupported` true. No residue (transient). ~3 cases. |
| `Tests/CopyNestCoreTests/SecureEnclaveMasterKeyStoreTests.swift` **(new)** | The **headless fake-provider** suite: migration ordering + idempotency + `keyID`-preservation + raw→wrapped→delete + fresh-install + rotate, over a `FakeKeyWrap` + in-memory fake Keychain. Deterministic, no SE. ~7 cases. |
| `Tests/CopyNestCoreTests/MasterKeyStoreFactoryTests.swift` **(new)** | Factory selection (SE-available → SE store; unavailable → software store, via an injectable availability flag) + a `keyID`-preservation cross-check that a wrapped→unwrapped key still opens a `CryptoBox` payload sealed under the original `keyID`. ~2 cases. |

Untouched on purpose: `CryptoBox.swift` (consumes `(SymmetricKey, keyID)` exactly as before — the
unwrapped key is byte-identical), `ClipStore` / `HistoryQuery` / the index / OCR (the per-item crypto,
AAD, and `keyID` are unchanged), `Info.plist` (no new key), `project.yml` / `Package.swift` (no
dependency, no resource, no deployment-target change — every API is below the 15.0 floor), the whole
capture/classifier/UI surface (the key layer is invisible to them).

## Implementation steps

### Step 1: `SecureEnclaveKeyWrap.swift` (the impure SE edge behind a `KeyWrapping` seam)

`Sources/CopyNestCore/Security/SecureEnclaveKeyWrap.swift`, GPL header. The protocol keeps the store
testable; the real conformer is the ONLY `SecKey…`-touching code, mirroring
`ScreenRecordingDetector.detect()`.

```swift
#if canImport(Security)
import Foundation
import Security
import CryptoKit

/// The Secure-Enclave wrap seam. Injected into `SecureEnclaveMasterKeyStore` so the store's
/// migration/resolution logic stays headless-testable (a `FakeKeyWrap` does a deterministic
/// transform), while the real impl runs the actual SE key create/lookup + ECIES wrap/unwrap.
/// Mirrors the ScreenRecordingDetector split: the live OS edge is one impl, the decision is tested
/// through a fake.
public protocol KeyWrapping: Sendable {
    /// Wrap raw key material with the SE public key (creates the permanent SE key on first call).
    func wrap(_ keyMaterial: Data) throws -> Data
    /// Unwrap a previously wrapped blob inside the enclave (looks up the permanent SE key).
    func unwrap(_ wrapped: Data) throws -> Data
}

/// Production SE wrapper. Permanent P-256 key in the enclave (`.privateKeyUsage` ONLY — no
/// biometric, decision 2), ECIES wrap/unwrap (decision 1, probe-proven: 32 -> 113 bytes, exact
/// round-trip). The private key material never leaves the enclave; only a token ref persists.
public struct SecureEnclaveKeyWrap: KeyWrapping {
    private let applicationTag: Data
    private static let algorithm: SecKeyAlgorithm = .eciesEncryptionCofactorVariableIVX963SHA256AESGCM

    public init(tag: String = "ai.copynest.enclave.masterwrap") {
        self.applicationTag = Data(tag.utf8)
    }

    public func wrap(_ keyMaterial: Data) throws -> Data {
        let priv = try loadOrCreateSEKey()
        guard let pub = SecKeyCopyPublicKey(priv) else { throw WrapError.noPublicKey }
        guard SecKeyIsAlgorithmSupported(pub, .encrypt, Self.algorithm) else {
            throw WrapError.algorithmUnsupported
        }
        var err: Unmanaged<CFError>?
        guard let blob = SecKeyCreateEncryptedData(pub, Self.algorithm, keyMaterial as CFData, &err) as Data? else {
            throw WrapError.wrapFailed(err?.takeRetainedValue())
        }
        return blob   // 113 bytes for a 32-byte input (probe-confirmed)
    }

    public func unwrap(_ wrapped: Data) throws -> Data {
        let priv = try lookupSEKey() ?? { throw WrapError.keyMissing }()
        guard SecKeyIsAlgorithmSupported(priv, .decrypt, Self.algorithm) else {
            throw WrapError.algorithmUnsupported
        }
        var err: Unmanaged<CFError>?
        guard let raw = SecKeyCreateDecryptedData(priv, Self.algorithm, wrapped as CFData, &err) as Data? else {
            throw WrapError.unwrapFailed(err?.takeRetainedValue())
        }
        return raw
    }

    // MARK: - permanent SE key lifecycle

    private func loadOrCreateSEKey() throws -> SecKey {
        if let existing = try lookupSEKey() { return existing }
        return try createSEKey()
    }

    private func createSEKey() throws -> SecKey {
        var acErr: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,  // device-unlock gate; never leaves device
            .privateKeyUsage,                              // decision 2: NO biometric / no .userPresence
            &acErr) else { throw WrapError.accessControl(acErr?.takeRetainedValue()) }

        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,           // decision 3 — needs real signing (probe: -34018 otherwise)
                kSecAttrApplicationTag as String: applicationTag,
                kSecAttrAccessControl as String: access
            ]
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err) else {
            throw WrapError.keyCreateFailed(err?.takeRetainedValue())  // -34018 in an unsigned/ad-hoc binary
        }
        return key
    }

    private func lookupSEKey() throws -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecReturnRef as String: true
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let item else { throw WrapError.keychain(status) }
        return (item as! SecKey)
    }

    public enum WrapError: Error {
        case accessControl(CFError?), keyCreateFailed(CFError?), keyMissing, noPublicKey
        case algorithmUnsupported, wrapFailed(CFError?), unwrapFailed(CFError?), keychain(OSStatus)
    }
}

/// Availability probe (decision 4): try a TRANSIENT SE key (isPermanent:false — the probe path that
/// works WITHOUT entitlement, so this never trips -34018 on a capable machine) and confirm ECIES is
/// supported. Returns false on non-SE hardware (no `setoken`) → software fallback.
public enum SecureEnclaveProbe {
    public static func isAvailable() -> Bool {
        var acErr: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .privateKeyUsage, &acErr) else { return false }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false,   // transient — no persistence, no entitlement needed
                kSecAttrAccessControl as String: access
            ]
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err),
              let pub = SecKeyCopyPublicKey(key) else { return false }
        return SecKeyIsAlgorithmSupported(pub, .encrypt, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM)
    }
}
#endif
```

Notes: `SecKeyCopyPublicKey` is free (no enclave round-trip); the wrap can run anywhere. The
`isAvailable()` probe uses a *transient* key precisely because the probe proved a *permanent* create
needs real signing — the availability check must not itself require the entitlement, or it would
falsely report "unavailable" during development. This is the entire `SecKey…` surface; it is impure,
so it is the transient-SE-gated + manual-signed-app surface, NOT the headless-fake surface.

### Step 2: `SecureEnclaveMasterKeyStore.swift` (the conformer + migration)

`Sources/CopyNestCore/Security/SecureEnclaveMasterKeyStore.swift`, GPL header. Conforms to the
existing `MasterKeyStoring`; takes an injectable `KeyWrapping` (real by default, fake for tests) and an
injectable Keychain accessor (real by default, in-memory fake for tests).

```swift
#if canImport(Security)
import Foundation
import Security
import CryptoKit

public final class SecureEnclaveMasterKeyStore: MasterKeyStoring, @unchecked Sendable {
    private let wrap: KeyWrapping
    private let wrappedService: String   // "ai.copynest.MasterKey.wrapped"
    private let account: String          // "primary"
    private let legacy: KeychainMasterKeyStore  // the raw item reader/deleter (migration source + SW fallback shape)

    public init(wrap: KeyWrapping = SecureEnclaveKeyWrap(),
                wrappedService: String = "ai.copynest.MasterKey.wrapped",
                account: String = "primary",
                legacy: KeychainMasterKeyStore = KeychainMasterKeyStore()) {
        self.wrap = wrap
        self.wrappedService = wrappedService
        self.account = account
        self.legacy = legacy
    }

    public static func isAvailable() -> Bool { SecureEnclaveProbe.isAvailable() }

    public func loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID) {
        // 1) Steady state: a wrapped item exists → unwrap it.
        if let (blob, keyID) = try fetchWrapped() {
            let raw = try wrap.unwrap(blob)
            return (SymmetricKey(data: raw), keyID)
        }
        // 2) Migration: a legacy RAW item exists → lift it, wrap PRESERVING keyID, store, delete raw.
        if let (rawKey, keyID) = try legacy.fetchRaw() {
            let rawData = rawKey.withUnsafeBytes { Data($0) }
            let blob = try wrap.wrap(rawData)          // creates the SE key if needed
            try storeWrapped(blob: blob, keyID: keyID) // durable BEFORE the raw delete (crash-safe)
            try legacy.deleteRaw()                     // last step — raw never lost before wrapped is written
            return (rawKey, keyID)                     // keyID + key material byte-identical → AAD unchanged
        }
        // 3) Fresh install: mint a new master key + keyID, wrap, store.
        return try rotate()
    }

    public func rotate() throws -> (key: SymmetricKey, keyID: UUID) {
        let key = SymmetricKey(size: .bits256)
        let keyID = UUID()
        let blob = try wrap.wrap(key.withUnsafeBytes { Data($0) })
        try storeWrapped(blob: blob, keyID: keyID)
        return (key, keyID)
    }

    // MARK: - wrapped generic-password item (distinct service so half-migrated state is unambiguous)
    private func fetchWrapped() throws -> (Data, UUID)? { /* SecItemCopyMatching on wrappedService/account; decode keyID from kSecAttrGeneric */ }
    private func storeWrapped(blob: Data, keyID: UUID) throws { /* SecItemDelete + SecItemAdd: kSecValueData=blob, kSecAttrGeneric=keyID, kSecAttrAccessibleWhenUnlockedThisDeviceOnly */ }
}
#endif
```

The `fetchWrapped`/`storeWrapped` bodies mirror `KeychainMasterKeyStore.fetch`/`store`
(`MasterKeyStore.swift:37`/`:61`) exactly, only differing in the `service` and that `kSecValueData` is
the 113-byte wrapped blob, not the raw key. The migration NEVER changes `keyID`.

### Step 3: `MasterKeyStoreFactory.swift` (the one decision point)

```swift
public enum MasterKeyStoreFactory {
    /// SE-backed store on Apple-silicon/T2; the existing software store on older Intel.
    public static func make() -> MasterKeyStoring {
        #if canImport(Security)
        if SecureEnclaveMasterKeyStore.isAvailable() {
            return SecureEnclaveMasterKeyStore()
        }
        #endif
        return KeychainMasterKeyStore()
    }
}
```

(For factory testability, add an internal `make(isAvailable: Bool) -> MasterKeyStoring` overload the
test calls with a forced flag, so selection is provable without depending on the test host's hardware.)

### Step 4: `MasterKeyStore.swift` — expose the legacy raw accessors for migration

Add the minimal non-breaking affordance the SE store needs (the protocol is unchanged):

```swift
extension KeychainMasterKeyStore {
    /// Read the legacy RAW master key + its keyID (the migration source). Wraps the existing
    /// private `fetch()`; returns nil if no raw item is present.
    func fetchRaw() throws -> (key: SymmetricKey, keyID: UUID)? { try fetch() }
    /// Delete the legacy RAW item after it has been re-wrapped (the LAST migration step).
    func deleteRaw() throws { /* SecItemDelete on service/account; ignore errSecItemNotFound for idempotency */ }
}
```

`fetch()`/`store()` stay private to the class; the SE store reaches the raw item only through these two
thin accessors. `KeychainMasterKeyStore` remains the unmodified software fallback.

### Step 5: `AppDelegate.swift` — the one-line factory swap

`Sources/CopyNestApp/AppDelegate.swift:111`:
```swift
let keyStore = MasterKeyStoreFactory.make()   // was: KeychainMasterKeyStore()
let (key, keyID) = try keyStore.loadOrCreate() // UNCHANGED
let crypto = CryptoBox(key: key, keyID: keyID) // UNCHANGED
```
Optionally one info-level OSLog (`"key store: \(type(of: keyStore))"`) — never the key/blob/keyID.

### Step 6: tests (full list under Test plan)

Add `SecureEnclaveKeyWrapTests.swift` (transient-SE, gated), `SecureEnclaveMasterKeyStoreTests.swift`
(fake provider, headless), `MasterKeyStoreFactoryTests.swift` (selection + keyID cross-check).

### Step 7: doc sync

- `docs/design.md` §6.2 "Implementation status (v0.1)": SE wrap now SHIPPED on SE hardware (ECIES
  wrap under a permanent `.privateKeyUsage`-only SE P-256 key; software fallback on non-SE Intel;
  wrapped blob + keyID replace the raw key; keyID/AAD unchanged; permanent key verified manually in
  the signed app).
- `docs/feature-implementation.md` §2 row 89 Planned → Shipped (+ locations); §6 paragraph rewritten
  to Shipped with the decisions.
- `CLAUDE.md` §6: SE wrap shipped — hardware-bound non-extractable key, silent unwrap (NOT the
  Touch-ID lock), software fallback, keyID preserved.

### Step 8 (MANUAL, signed app on Apple silicon) — the permanent SE key + migration, NOT a CI gate

The probe proved the permanent SE key only succeeds in the properly-signed, provisioned `.app`. So the
end-to-end permanent path is verified by hand:
1. **Fresh install (SE):** build/sign/launch the `.app` on Apple silicon; confirm the SE key is
   created, the wrapped item (not a raw key) is in the Keychain, the app decrypts history across a
   relaunch (silent — no Touch-ID prompt at the key layer).
2. **Migration:** install the PRE-feature build (raw key present), copy a few items, then upgrade to
   this build; confirm history still opens (keyID preserved), the wrapped item appears, and the raw
   `ai.copynest.MasterKey` item is GONE.
3. **Persistence:** quit + relaunch; confirm the SE key is looked up (not recreated) and unwrap
   succeeds — i.e. the permanent key truly persisted across launches under the sandbox/access-group.
4. **Software fallback:** on a non-SE Intel Mac (or by forcing `isAvailable()==false`), confirm
   `KeychainMasterKeyStore` is used and everything still works.

## Security / invariants note

This IS the hardening that turns a plaintext key at rest into a hardware-bound one. State it plainly:

- **THE THREAT MODEL THIS CLOSES: raw key at rest → hardware-bound, non-extractable.** Today the
  master key sits in the Keychain as raw `kSecValueData`; an attacker who exfiltrates that Keychain
  item (or a backup of it) has the key and can decrypt the whole history. After this feature, the
  Keychain holds only the **113-byte ECIES-wrapped** master key; unwrapping it requires the **SE
  private key**, which is **non-extractable** (it never leaves the enclave) and **device-bound**
  (`WhenUnlockedThisDeviceOnly`, no iCloud/backup). **An exfiltrated Keychain item is now just
  ciphertext without the SE key** — useless off-device. This complements feature-10 (SQLCipher whole-DB):
  feature-10 encrypts the DB metadata, feature-11 hardens the key that protects the payloads.
- **EXPLICIT NON-GOAL: this is NOT the Touch-ID lock.** The SE key uses `.privateKeyUsage` ONLY — no
  `.userPresence`, no biometry — because the master key is unwrapped at launch and silently per
  capture; a biometric on the *key* would prompt constantly. Feature-05 owns the Touch-ID gate on
  panel-open / credential reveal via `LAContext`. Feature-11 stays silent at the key layer (decision 2).
- **The `keyID` (and therefore AAD) is preserved across migration.** `CryptoBox` authenticates every
  row with AAD tied to the `keyID`; the migration re-wraps the SAME key material under the SAME
  `keyID`, so every previously-sealed row still opens. Only `rotate()` mints a new `keyID` — and it
  does so identically for the SE and software stores, driving the existing lazy re-encryption.
- **No new attack surface.** No new entitlement (`keychain-access-groups` already ships), no network,
  no new permission, no plaintext logging (outcomes only — never the key, blob, or keyID).
- **Migration is crash-safe.** The raw item is deleted ONLY after the wrapped blob is durably stored;
  a crash in between leaves both items, and the next launch re-runs the (idempotent) migration. The
  raw key is never lost before its wrapped form exists.

## The macOS version matrix

| Hardware / OS | SE present? | CopyNest store | Why |
|---|---|---|---|
| Apple silicon (M-series), any supported macOS | Yes | `SecureEnclaveMasterKeyStore` (ECIES wrap) | `isAvailable()` mints a transient SE key → SE path |
| Intel with T2 chip | Yes | `SecureEnclaveMasterKeyStore` | T2 exposes the Secure Enclave to `kSecAttrTokenIDSecureEnclave` |
| Older Intel (no SE), incl. Tahoe-on-Intel | No | `KeychainMasterKeyStore` (software, unchanged) | `isAvailable()` fails the transient create → software fallback |

All APIs (`SecKeyCreateRandomKey`, `kSecAttrTokenIDSecureEnclave`, `SecKeyCreate{En,De}cryptedData`,
the ECIES algorithm) are macOS 10.12+, far below the **15.0** deployment floor (`Package.swift`
`.macOS(.v15)` + `project.yml` `15.0`). **No `if #available` gate** — the SE-vs-software branch is a
hardware decision, not a version one. No new entitlement.

## Non-goals

- **No biometric / `.userPresence` on the SE key.** Silent unwrap by design (decision 2); the Touch-ID
  lock is feature-05.
- **No ECDH-derive-KEK + manual AES-GCM.** ECIES is the single-call, proven path (decision 1).
- **No `keyID` change / no re-key during migration.** The migration preserves identity; only
  `rotate()` mints a new key (decision 5).
- **No new entitlement, Info.plist key, dependency, or resource.** `keychain-access-groups` already
  ships (decision 7).
- **No `#available` gate.** Every API is below the 15.0 floor; the branch is hardware (decision 7).
- **No change to `CryptoBox` / per-item crypto / AAD.** Only *where the master key lives at rest*
  changes (raw → wrapped).
- **No SE key rotation/escrow UI.** Rotating the SE key itself (vs the master key) and any
  recovery/escrow story is out of scope — and its absence is a stated risk (the SE-key-loss = data-loss
  open question below).

## Test plan

XCTest, split on the probe's hard line: the **headless fake-provider** suite proves the
migration/fallback/store LOGIC with no SE and no entitlement (runs on any CI); the
**availability-gated transient-SE** suite proves the ECIES wrap/unwrap CODE on real SE hardware
without persistence; the **permanent persisted SE key** is the MANUAL signed-app gate (Step 8), NOT a
unit test — because the probe proved it returns `-34018` from any `swift test` binary.

### `SecureEnclaveMasterKeyStoreTests.swift` (new, Core — headless, `FakeKeyWrap` + in-memory Keychain, ~7 cases)

A `FakeKeyWrap: KeyWrapping` does a deterministic reversible transform (e.g. prepend a marker + XOR)
so `unwrap(wrap(x)) == x` without any SE; an in-memory `FakeKeychain` records the wrapped + legacy raw
items. Deterministic, OS-independent.

| # | Test | Locks in |
|---|---|---|
| 1 | `testFreshInstallCreatesWrappedNotRaw` | empty Keychain → `loadOrCreate()` stores ONLY a wrapped item, never a raw one; returns a fresh keyID |
| 2 | `testMigrationLiftsRawToWrappedPreservingKeyID` | a legacy raw `(key,keyID)` present → after `loadOrCreate()` the wrapped item exists, the raw item is GONE, returned `keyID` == the original |
| 3 | `testMigrationIsIdempotent` | run `loadOrCreate()` twice; second run hits the steady-state unwrap path (no re-migrate), same `(key,keyID)` both times |
| 4 | `testCrashAfterWrapBeforeRawDeleteReRuns` | simulate "wrapped stored, raw not yet deleted" → next `loadOrCreate()` still returns the right key (steady-state wins; or re-delete raw) — no data loss |
| 5 | `testSteadyStateUnwrapsExistingWrapped` | only a wrapped item present → returns the unwrapped key + stored keyID, no SE key recreated, no migration |
| 6 | `testRotateMintsNewKeyIDAndReplacesWrapped` | `rotate()` → new keyID, new wrapped blob replaces the old, old key no longer returned |
| 7 | `testKeyMaterialRoundTripsThroughWrapUnwrap` | the key returned after a wrap→store→unwrap cycle is byte-identical to the input (the fake's reversibility stands in for ECIES) |

### `SecureEnclaveKeyWrapTests.swift` (new, Core — REAL transient SE, availability-gated, ~3 cases)

`try XCTSkipUnless(SecureEnclaveMasterKeyStore.isAvailable())` at the top of each (skips on non-SE CI).
Uses a **transient** SE key (the probe path that works unsigned), so there is **no residue** to clean
up. (If a test ever needs a permanent key it uses a UUID-suffixed `applicationTag` + a `tearDown`
`SecItemDelete` — but these three do not, by construction.)

| # | Test | Locks in |
|---|---|---|
| 1 | `testTransientSEWrapUnwrapRoundTrips` | wrap a random 32-byte key with a transient SE key, unwrap → byte-identical (the ECIES code is correct on real SE) |
| 2 | `testWrappedBlobIsExpectedSize` | wrapping 32 bytes yields a 113-byte blob (probe-confirmed; guards against an algorithm/format change) |
| 3 | `testECIESAlgorithmSupportedOnThisSE` | `SecKeyIsAlgorithmSupported` is true for `.encrypt`(pub) and `.decrypt`(priv) with the chosen algorithm |

> NOTE (probe-driven): there is deliberately **no** "real permanent persisted SE key" unit test — that
> path SIGKILLs / returns `-34018` under `swift test`. It is Step 8 (manual, signed app).

### `MasterKeyStoreFactoryTests.swift` (new, Core — selection + keyID cross-check, ~2 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testFactorySelectsSEWhenAvailableSoftwareOtherwise` | `make(isAvailable: true)` → `SecureEnclaveMasterKeyStore`; `make(isAvailable: false)` → `KeychainMasterKeyStore` |
| 2 | `testCryptoBoxOpensPayloadAfterWrapUnwrapPreservesKeyID` | seal a payload under `(key,keyID)`; run the key through a `FakeKeyWrap` wrap→store→unwrap; rebuild `CryptoBox(key:keyID:)` from the unwrapped key + SAME keyID; assert it `open`s the payload (the AAD/keyID invariant) |

### Existing suites — expected ripple

- `CryptoBoxTests` (4 cases): **unchanged** — `CryptoBox` is untouched; the unwrapped key is
  byte-identical to a raw one.
- `ClipStoreTestCase` and everything that builds a `CryptoBox` directly with a `SymmetricKey`:
  unchanged — they never go through a key store.
- `AppDelegate` is not unit-tested directly; the factory swap is covered by `MasterKeyStoreFactoryTests`
  + the manual Step 8.

### Suite count

Baseline **481** (latest `swift test`). New: ~7 (`SecureEnclaveMasterKeyStoreTests`) + ~3
(`SecureEnclaveKeyWrapTests`, gated) + ~2 (`MasterKeyStoreFactoryTests`) = **~12 → ≈493**. On non-SE CI
the 3 transient-SE cases SKIP (not fail); the ≈490 others run everywhere. The exact figure may shift a
case; green is the bar. No existing test is expected to change.

## Done-criteria checklist

Restated from `feature-11-secure-enclave-key-wrap.md` "Done when", split CI-verifiable vs manual.

### CI-verifiable (headless, `swift test`)

- [ ] **The wrap/unwrap LOGIC and migration preserve the master key + `keyID`.** *Verify:*
      `SecureEnclaveMasterKeyStoreTests` 1–7 (fresh/migrate/idempotent/crash-safe/steady/rotate/round-trip)
      + `MasterKeyStoreFactoryTests` 2 (a `CryptoBox` payload still opens after wrap→unwrap under the
      same keyID).
- [ ] **The factory selects SE on capable hardware and software otherwise.** *Verify:*
      `MasterKeyStoreFactoryTests` 1.
- [ ] **The ECIES wrap/unwrap CODE is correct on real SE hardware (where present).** *Verify:*
      `SecureEnclaveKeyWrapTests` 1–3 (gated; skips on non-SE CI) — round-trip exact, 113-byte blob,
      algorithm supported.
- [ ] **No raw key is written on the SE path; migration deletes the raw item.** *Verify:*
      `SecureEnclaveMasterKeyStoreTests` 1 + 2.
- [ ] **`swift build` + `swift test` green (≈493, 0 warnings); no `*.entitlements` / `Info.plist` /
      `Package.swift` diff** (review).

### Manual, signed app on Apple silicon — user-run, NOT a CI gate (the permanent-key path)

- [ ] **The permanent SE key is created and persists across launches in the SIGNED, sandboxed `.app`.**
      *Verify:* Step 8 paths 1 + 3 — wrapped item (not raw) in the Keychain; relaunch looks up (not
      recreates) the SE key; unwrap succeeds silently (no Touch-ID prompt at the key layer). **This is
      the one thing the probe could not prove headless (`-34018`).**
- [ ] **Migration from a pre-feature (raw-key) install preserves history.** *Verify:* Step 8 path 2 —
      upgrade over a raw-key build; history still opens (keyID preserved); raw item removed.
- [ ] **Software fallback works on a non-SE machine.** *Verify:* Step 8 path 4 — older Intel (or forced
      `isAvailable()==false`); `KeychainMasterKeyStore` used; everything works.

## Risks / open questions

1. **The signed-app / sandbox permanent-SE-key unknown (probe-confirmed, the #1 risk).** The permanent
   create returns `-34018` from `swift test` and ad-hoc-signed binaries; it only succeeds with the
   real `keychain-access-groups` group resolved under proper signing/provisioning. *Mitigation:* the
   group already ships; Step 8 (signed-app) is a hard gate before "done." If the sandboxed app still
   fails, the fix is the access-group / provisioning, not the code — and the software fallback keeps
   the app working meanwhile. **Cannot be closed by CI; must be verified by hand.**
2. **SE-key-loss = data-loss (the rotation/recovery open question).** If the SE key is ever cleared
   (Keychain reset, "Erase All Content," a future macOS that invalidates the key, or moving the DB to
   another machine), the wrapped master key is **unrecoverable** — and so is the encrypted history,
   exactly as intended for device-binding, but with NO recovery path. *Mitigation/flag to the user:*
   this is the cost of hardware binding; the recovery story (an optional user-passphrase escrow of the
   master key, à la the planned CloudKit sync wrap, design §6.2) is OUT of scope here and should be a
   product decision. **Open question flagged: do we want a recovery/escrow option, and what's the SE
   key rotation policy when the user "rotates encryption key" — rotate the master key only, or also the
   SE key?** (Today rotation mints a new master key + keyID and re-wraps under the SAME SE key, which
   is the safe default.)
3. **Test residue on the real Keychain.** The transient-SE tests leave nothing (transient key). Any
   future real-permanent test (manual or a signed test target) MUST use a UUID-suffixed
   `applicationTag`/`service` and `tearDown` `SecItemDelete` to avoid polluting the dev Keychain.
   *Mitigation:* the gated unit suite uses transient keys only; the permanent path is manual.
4. **`isAvailable()` cost at launch.** It mints + discards a transient SE key once per launch. *Mitigation:*
   negligible (microseconds on SE hardware; the probe ran instantly), and the result can be cached.
5. **Migration ordering under concurrent launches.** Two instances racing the migration is not a
   normal case (single-instance menu-bar app), but the migration is idempotent and the raw delete is
   last, so the worst case is a redundant re-wrap, never key loss.

---
*Generated: 2026-06-14 (probe-revised)*
*Based: docs/plan/feature-11-secure-enclave-key-wrap.md (the 4 steps + "Done when": SE wrap on Apple silicon, software fallback on Intel, unwrap on launch + rotation); a LIVE Secure Enclave probe on the build host (Apple silicon, macOS 15.7.7, SDK 26.2, Swift 6.2) — TRANSIENT SE key + ECIES (.eciesEncryptionCofactorVariableIVX963SHA256AESGCM) wrap of a 32-byte key → 113 bytes, exact round-trip, unsigned; PERMANENT SE key (isPermanent:true) FAILS -34018 errSecMissingEntitlement unsigned AND ad-hoc-signed, and an ad-hoc keychain-access-groups entitlement SIGKILLs the process (exit 137) — so the permanent path is signed-app-only, the transient/crypto path is headless; docs/design.md §5.3 (storage layout) + §6.2 (cryptography: AES-256-GCM per item, AAD = item id + UTI list, key from Keychain; SE wrap status v0.1) + §7.1 (Security framework); docs/feature-implementation.md §2 row 89 (Secure Enclave key wrap Planned, absent) + §6 (Storage/encryption: SE wrap Planned, no permission, location Security/MasterKeyStore.swift); source at HEAD: Sources/CopyNestCore/Security/MasterKeyStore.swift (MasterKeyStoring protocol loadOrCreate()/rotate() -> (SymmetricKey, UUID); KeychainMasterKeyStore stores RAW key as kSecValueData, keyID in kSecAttrGeneric, kSecAttrAccessibleWhenUnlockedThisDeviceOnly; private fetch()/store()) + Security/CryptoBox.swift (init(key:keyID:), keyID rides in SealedPayload and is the identity — must survive wrapping unchanged) + Security/ScreenRecordingDetector.swift (the live-edge detect() / pure detect(windows:) split this plan mirrors for the SE edge vs the testable decision); Sources/CopyNestApp/AppDelegate.swift:111-113 (the SINGLE construction: KeychainMasterKeyStore() → loadOrCreate() → CryptoBox) + Resources/CopyNest.entitlements:38-42 (keychain-access-groups $(AppIdentifierPrefix)ai.copynest.CopyNest already shipped — the entitlement the permanent SE key needs); Tests/CopyNestCoreTests/CryptoBoxTests.swift (CryptoBox round-trip / AAD); project.yml (CODE_SIGN_ENTITLEMENTS, DEVELOPMENT_TEAM empty → CODE_SIGNING_ALLOWED=NO for compile-check) + Package.swift (.macOS(.v15)); current suite baseline 481; format model: docs/plan/feature-07-macos26-detect-apis-detailed.md + docs/plan/feature-08-natural-language-pii-detailed.md*
*Prompt: turn the light feature-11 plan into an implementation-ready plan matching the feature-07/08 detailed format. Resolve: ECIES (SecKeyCreateEncryptedData/DecryptedData, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM) over ECDH-derive-KEK (proven, one call); .privateKeyUsage-only SE access control (NO biometric — silent unwrap; the Touch-ID lock is feature-05); permanent SE key (isPermanent:true + stable applicationTag, WhenUnlockedThisDeviceOnly) with the keychain-access-groups already shipped (flag the signed-app/sandbox permanent-key verification as the one unknown — probe: -34018 unsigned); a MasterKeyStoreFactory returning a NEW SecureEnclaveMasterKeyStore conformer on SE hardware else the existing KeychainMasterKeyStore (functional isAvailable() detection via a transient key); idempotent keyID-preserving migration raw→wrap→store→delete-raw; a test split — headless fake-provider migration/fallback/store logic + an availability-gated transient-SE ECIES round-trip (no residue), with the permanent persisted SE key as a MANUAL signed-app gate (probe proved it cannot be created under swift test); security (raw key at rest → hardware-bound non-extractable SE key, exfiltrated Keychain item is just ciphertext; explicit non-goal: NOT the Touch-ID lock); risks (signed-app sandbox unknown, SE-key-loss = data-loss rotation/recovery, test residue); done-criteria split CI vs manual; metadata footer.*
