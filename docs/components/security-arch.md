# Security: master-key stores and the Keychain item engine (fix-20)
#copynest/security #arch

> [[storage-arch]]: `CryptoBox`/AAD (item id + UTI) is the layer that actually seals rows under the key this doc manages; keyID, not key material, rides in `ClipStore`'s `key_id` column
> [[ui-settings-arch]]: the Permissions pane lists the Keychain + Secure Enclave wrap among the "always-on guarantees" this doc backs

**Big docs**:

> [[design]]: §6.2 Cryptography (implementation-status paragraph), §6.4 Auth/Lock (the planned, unbuilt re-key feature)
> [[feature-implementation]]: §6 Storage, encryption, lock, the Secure Enclave key wrap build note

Every sealed row in `clipboard.sqlite` is only as safe, and only as recoverable, as the
master-key item sitting in the Keychain. This doc covers the two `MasterKeyStoring`
implementations, the `MasterKeyStoreFactory` that picks between them, and the shared
`KeychainItemClient`/`KeychainItemEngine` seam fix-20 introduced underneath both: the
factory's committed-state-first store selection, race-safe key creation, the
data-protection-keychain migration, and the `corruptItem` error that replaced a lying
`errSecSuccess`. `CryptoBox` (the AES-256-GCM seal/open layer that actually uses the key)
lives in [[storage-arch]]; this doc stops at "how the key gets into a `SymmetricKey`."

## Links
**Internal**:

- Sources/CopyNestCore/Security/KeychainItemClient.swift
- Sources/CopyNestCore/Security/KeychainItemEngine.swift
- Sources/CopyNestCore/Security/MasterKeyStore.swift
- Sources/CopyNestCore/Security/MasterKeyStoreFactory.swift
- Sources/CopyNestCore/Security/SecureEnclaveMasterKeyStore.swift
- Sources/CopyNestCore/Security/SecureEnclaveKeyWrap.swift
- Sources/CopyNestCore/Security/CryptoBox.swift
- Sources/CopyNestApp/AppDelegate.swift (`bootstrap()`, the one production `loadOrCreate()` call site)
- Tests/CopyNestCoreTests/FakeKeychainItemClient.swift
- Tests/CopyNestCoreTests/KeychainItemEngineUnitTests.swift
- Tests/CopyNestCoreTests/KeychainClientIntegrationTests.swift
- Tests/CopyNestCoreTests/KeychainGuardTruthTableTests.swift
- Tests/CopyNestCoreTests/MasterKeyStoreFactoryPrecedenceTests.swift
- Tests/CopyNestCoreTests/MasterKeyCreationRaceTests.swift
- Tests/CopyNestCoreTests/MasterKeyCorruptItemTests.swift
- Tests/CopyNestCoreTests/MasterKeyDataProtectionMigrationTests.swift
- Tests/CopyNestCoreTests/MasterKeySecretSweepTests.swift
- docs/plan/fix-20-master-key-store-hardening.md (audit findings F1-F4, F9; done-criteria)
- docs/plan/fix-20-master-key-store-hardening-detailed.md (the decisions this doc describes)
- docs/findings.md (the fix-20 entries, 2026-07-24)

## Layering

```mermaid
flowchart TD
    App["AppDelegate.bootstrap()"] --> Factory["MasterKeyStoreFactory.make()"]

    subgraph Stores["MasterKeyStoring"]
        direction TB
        SW["KeychainMasterKeyStore\n(software, raw key)"]
        SE["SecureEnclaveMasterKeyStore\n(SE-wrapped key)"]
        SW ~~~ SE
    end

    Factory -->|"committed state, then probe"| Stores

    SE --> Wrap["KeyWrapping\n(SecureEnclaveKeyWrap / FakeKeyWrap)"]
    Wrap --> Enclave[("Secure Enclave\npermanent P-256 key")]

    subgraph Engine["KeychainItemEngine (per coordinate)"]
        direction TB
        Resolve[".resolve() / .peekAcrossDomains()"]
        Create[".create()"]
        Cleanup[".cleanupAcrossBothDomains()"]
        Validate[".validate()"]
        Resolve ~~~ Create ~~~ Cleanup ~~~ Validate
    end

    SW --> Engine
    SE -->|"wrappedEngine"| Engine
    SE -->|"rawEngine (peek only, no migrate)"| Engine

    Engine --> Client["KeychainItemClient"]
    Client --> Real["SystemKeychainItemClient\n(only file spelling kSecUseDataProtectionKeychain)"]
    Client --> Fake["FakeKeychainItemClient\n(test-only, in-memory, two domains)"]

    Real --> DP[("data-protection keychain")]
    Real --> Legacy[("legacy file keychain")]

    SW -.->|"key + keyID"| CryptoBox["CryptoBox\n(AES-256-GCM seal/open)"]
    SE -.->|"key + keyID"| CryptoBox
```

`CryptoBox` and every other key consumer depend only on `MasterKeyStoring`
(`loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID)`), so the factory's choice of
store is invisible above this layer. `AppDelegate.bootstrap()` calls `loadOrCreate()`
exactly once per launch; there is no in-process race, only the cross-process one (a
login-item autostart racing a manual launch) that section B below closes.

## Key types

| Type | File | Role |
|---|---|---|
| `KeychainItemClient` (protocol) | `KeychainItemClient.swift` | `fetch`/`presence`/`add`/`delete` against one `(service, account)` pair in one `KeychainDomain`. The only seam that ever touches `SecItem*`. |
| `SystemKeychainItemClient` | `KeychainItemClient.swift` | The real implementation; the only file in the module that spells `kSecUseDataProtectionKeychain`. |
| `KeychainDomain` | `KeychainItemClient.swift` | `.dataProtection` (DP-enforced; an unsigned process's DP ADD gets `errSecMissingEntitlement`, but its presence/fetch reads get `errSecItemNotFound`, mapped to `.absent` rather than `.error`, see C) or `.legacyFile` (always reachable). |
| `ItemCoordinates` / `KeyItemRecord` / `ItemPresence` | `KeychainItemClient.swift` | Identity (service+account), payload (value+generic bytes), and a metadata-only presence result (`present`/`absent`/`error(OSStatus)`). |
| `KeychainItemEngine` | `KeychainItemEngine.swift` | Bound to one item's coordinates. Implements committed-state resolution, DP migration, add-only creation with duplicate convergence, and corruption detection exactly once, shared by both stores. |
| `KeyItemCorruption` | `KeychainItemEngine.swift` | `missingValueData` / `missingKeyID` / `unparseableKeyID`, the field-shape name a corrupt item throws, never bytes or a length. |
| `KeychainGuard` | `KeychainItemEngine.swift` | `isForbiddenTestConstruction(...)`, the pure predicate behind the DEBUG-only production-Keychain guard. |
| `KeychainMasterKeyStore` | `MasterKeyStore.swift` | Software store: one `KeychainItemEngine` over the raw-key coordinate. |
| `SecureEnclaveMasterKeyStore` | `SecureEnclaveMasterKeyStore.swift` | SE-backed store: a `wrappedEngine` (migrating) plus a `rawEngine` (peek-only, so the composite raw→SE→DP migration never lets the raw coordinate migrate itself into DP first) and a `legacy` software store for the create-time fallback. |
| `MasterKeyStoreFactory` | `MasterKeyStoreFactory.swift` | The single place production coordinates exist; `make()` implements the precedence table below. |
| `KeyWrapping` / `SecureEnclaveKeyWrap` | `SecureEnclaveKeyWrap.swift` | ECIES wrap/unwrap seam over the permanent SE key; unchanged by fix-20. |

## A. Factory precedence: committed state before the probe

`MasterKeyStoreFactory.make()` checks whether the wrapped item and the raw item are
**committed** anywhere (either Keychain domain) before it ever asks
`SecureEnclaveProbe.isAvailable()`. A durable committed choice always outranks a live
capability probe that can blip.

| W (wrapped) | R (raw) | Probe consulted? | Store | Why |
|---|---|---|---|---|
| present | absent | no | SE store | Steady state: unwrap the blob. Unwrap failure fails loud, never mints. |
| present | present | no | SE store | Crash-interrupted migration; W is authoritative (written from R with the same keyID before the raw delete ran). |
| absent | present | no | SE store | The migration arm owns this: SE-capable signed runs wrap it (keyID preserved); `-34018`/`errSecUnimplemented` degrades to the raw load, nothing deleted. |
| absent | absent | yes | probe true → SE, false → software | The only genuinely fresh cell. |
| error (either) | any | no | SE store | Indeterminate is not absent. Route to the store whose own read hits the same fault and fails loud. |

Presence checks are metadata-only (`ItemPresence`, no `kSecReturnData`); the factory never
touches key bytes. One refinement on the "error" row: `errSecMissingEntitlement` on a
data-protection query is not a blip; it is the deterministic "this process is unsigned and
can never read DP" answer, so it falls back to the legacy-file-plus-tombstone read (see C)
rather than staying in the generic error arm.

Before this table existed, a transient SE-probe failure on a machine with SE-wrapped
history routed to the software store, which found no raw item (already deleted by an
earlier migration) and minted a fresh key, silently orphaning every clip sealed under the
old one. Tests 1, 2, 6, and 8 in `MasterKeyStoreFactoryPrecedenceTests.swift` pin exactly
this: the probe is asserted invoked in exactly one table cell.

## B. Race-safe creation, and the end of `rotate()`

Both stores' fresh-key path is add-only: `KeychainItemEngine.create()` issues `SecItemAdd`
with no delete first. On `errSecDuplicateItem` (a concurrent first-launch, e.g. a login-item
autostart racing a manual launch) it re-fetches once and returns the winner's key and
keyID; the loser's freshly minted key is discarded before anything is ever sealed under it.
If the re-fetch finds nothing, it throws rather than retry or mint again. `KeychainMasterKeyStore`
keeps this in a private `createFirstKey()`; in `SecureEnclaveMasterKeyStore` the wrap-then-
create step is inlined into `loadOrCreate()` (audit LOW 5) so the unwrap that follows a
successful commit sits outside the software-fallback `catch` and always fails loud, never
minting a second key over an item this launch already committed.

`rotate()` is gone from `MasterKeyStoring` and from both stores. It used to be reachable
only through the fresh-create arm, but a bare mint-and-overwrite with no re-encryption is a
data-loss footgun the moment any production path can reach it: the old behavior was
unconditional delete-then-add, so the last writer of a concurrent creation silently
destroyed the first writer's committed key, while the first writer kept sealing rows under
a key that no longer existed in the Keychain. Add-first with duplicate-refetch is the
reconciliation primitive that converges cross-process, because `SecItemAdd` is atomic in
securityd. The planned "Rotate encryption key" setting (`docs/design.md` §6.4) is still
unbuilt; it needs its own two-phase re-encrypt-then-retire API against this seam, not a
revival of the old primitive.

## C. Data-protection keychain adoption and migration

`kSecUseDataProtectionKeychain` routes an item to the DP keychain, where
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` is actually enforced (the legacy file
keychain stores the attribute but does not enforce it). An unsigned process (`swift test`,
`make run`) can never durably write to the DP keychain: a DP `SecItemAdd` fails with
`errSecMissingEntitlement` (`-34018`), deterministically.

**Dated correction (2026-07-25).** An earlier version of this document, and the shipped
code, assumed DP *reads* also return `-34018`. An empirical audit (an ad-hoc-signed probe
binary) found the real shape is different: an unsigned process's DP presence check and
fetch both return `errSecItemNotFound` (`-25300`), which `SystemKeychainItemClient` maps to
`.absent`, not `.error`. Only the ADD path returns `-34018`. The engine and the factory
originally consulted the tombstone only inside the `.error`-shaped arm, which meant the
`.absent` shape (the one an unsigned process actually sees on a migrated machine) fell
straight through to "nothing here" and silently minted a duplicate key, reviving finding 1
at the DP door in production, not just in a `.error`-scripted test. The fix (below) consults
the tombstone whenever DP fails to answer `.present`, covering both shapes. The `.error`-34018
arm stays as a secondary path (harmless, and possibly real on some OS builds); it is just no
longer the only one that matters, so an unsigned process can never see a DP item it doesn't
already know about via the tombstone. That is the constraint the whole migration design
works around.

```mermaid
flowchart TD
    Start["resolve() called"] --> Presence{"DP presence check"}
    Presence -->|"present"| DPFetch["fetch from DP"]
    DPFetch --> DPValidate["validate (corrupt fails loud)"]
    DPValidate --> DPCleanup["best-effort cleanup of a stray legacy copy"]
    DPCleanup --> DPRepair["repair tombstone if absent\n(presence-gated, no-op in steady state)"]
    DPRepair --> Done1(["return DP record"])

    Presence -->|"absent (the real shape an\nunsigned process's READ gets)"| LegacyOnly["resolveLegacyOnly()"]
    Presence -->|"error: DP unreachable (-34018,\nan ADD-path status; kept for\nother OS builds)"| TombErr{"legacy tombstone presence?"}
    TombErr -->|"present"| FailLoud(["throw: committed state\nthis process can't read"])
    TombErr -->|"absent"| LegacyOnly
    TombErr -->|"error"| FailLoud3(["throw: indeterminate tombstone\nread is not absence either"])
    Presence -->|"error: other status"| FailLoud2(["throw status, never mints"])

    LegacyOnly --> LegacyFetch{"legacy item found?"}
    LegacyFetch -->|"yes"| LegacyValidate["validate (corrupt fails loud\nBEFORE any migration write)"]
    LegacyValidate --> Migrate["migrateToDataProtection()"]
    LegacyFetch -->|"no"| TombNil{"legacy tombstone presence?"}
    TombNil -->|"present"| FailLoud(["throw: committed state\nthis process can't read"])
    TombNil -->|"absent"| Nil(["return nil -> caller creates\n(genuinely fresh)"])
    TombNil -->|"error"| FailLoud3

    Migrate --> AddDP["SecItemAdd into DP"]
    AddDP -->|"add fails\n(-34018 or other)"| StayLegacy(["stay on legacy, retry\nnext launch, nothing deleted"])
    AddDP -->|"add succeeds"| ReadBack["read back from DP,\ncompare byte-for-byte"]
    ReadBack -->|"mismatch"| CleanDP["best-effort delete DP copy\n(no divergent twins)"]
    CleanDP --> StayLegacy
    ReadBack -->|"match"| DeleteLegacy["delete legacy copy"]
    DeleteLegacy --> WriteTombstone["write <service>.dpMigrated\ntombstone (keyID string only)"]
    WriteTombstone --> Done2(["return migrated record"])
```

The `.absent` arm sharing the SAME tombstone check as the `.error` arm (both land on
`resolveLegacyOnly()`, which now checks the tombstone before returning nil) is the
2026-07-25 correction above, made concrete. The DP-present arm's tombstone repair closes a
separate, smaller gap: a crash between the legacy delete and the tombstone write (or a
swallowed `try?` tombstone add) could leave a DP-committed item with no tombstone; the
repair step re-writes it, gated on absence so the steady state issues no legacy-domain write.

Decisions:

- **Dual-domain read, DP authoritative.** Every fetch tries DP first, legacy second; where
  both hold a copy they are byte-identical by construction, so DP wins without a
  reconciliation step.
- **Migration ordering: add, verify, delete-last.** The read-back byte-equality check (both
  `kSecValueData` and `kSecAttrGeneric`) is what proves success; the destructive legacy
  delete is gated on that proof, never on the add status alone. Any failure at any step
  deletes nothing and leaves the legacy copy authoritative; the migration retries lazily
  on a future launch.
- **The tombstone is the unsigned-process guard, consulted on any non-`.present` DP
  answer.** `<service>.dpMigrated` holds the keyID STRING only (metadata; the keyID already
  lives in item attributes today, never key material). Without it, an unsigned process that
  migrated on a prior signed run would see "DP unreachable, nothing here" and mint a
  duplicate key, the orphaning defect from A reborn at the DP door. With it: DP unreachable
  (whether `.absent`, the shape a real unsigned READ gets, or `.error`, kept for other OS
  builds) plus tombstone present is a loud throw, never a mint; DP unreachable, no
  tombstone, and empty legacy is a genuinely fresh unsigned machine, and mints in the legacy
  domain same as today (the dev loop keeps working). The tombstone is written on migration,
  on a direct-DP create (a fresh signed install), AND repaired on the steady-state DP-present
  read if it went missing, so it protects a later unsigned run either way; it is never
  deleted, only ever re-added if absent.
- **No explicit `kSecAttrAccessGroup`.** The default group is correct for a single-app
  entitlement; the signed-app manual pass verifies it lands where expected instead of
  risking a wrong explicit group as a new launch-failure class.

What `swift test` proves versus the signed-app manual pass: every ordering, verification,
tombstone, `-34018`, and crash-recovery behavior is a deterministic unit test through
`FakeKeychainItemClient`. It cannot prove real securityd's acceptance of the DP attribute
dictionaries from the sandboxed signed app, the real `-34018` shapes, the access-group
default, or the SE+DP composite on real hardware; those extend the feature-11 manual
checklist (fresh install lands in DP; a seeded legacy item migrates with history intact;
`make run` after migration fails loud on the tombstone).

## D. `corruptItem`: a present item that fails loud, never absent

A present item whose `kSecValueData` is missing, whose `kSecAttrGeneric` (keyID) attribute
is missing, or whose keyID string doesn't parse as a UUID now throws
`corruptItem(KeyItemCorruption)` naming the field shape, never the old
`keychainFailure(errSecSuccess)`, a lying error that claimed success while returning
garbage. `KeychainItemEngine.validate(_:)` is the single place this split happens; both
stores map it onto their own error enum (`KeychainMasterKeyStore.KeyError.corruptItem` /
`SecureEnclaveWrapError.corruptItem`) so callers never see the shared internal
`KeychainEngineError` type.

A present item is committed state. Treating a corrupt read as absence would mint a fresh
key over history: the same shape as the orphaning defect A closes, one layer down. A
corrupt read may even be transient keychain misbehavior; a throw is recoverable on the next
launch, a minted key is forever. Presence checks (A) are existence-only and never parse, so
a corrupt item still counts as committed and routes to the right store; it surfaces as
`corruptItem`, never as a fresh install.

## E. Test seam and the production-service guard

`KeychainItemClient` replaces every direct `SecItem*` call in both stores and the factory.
`FakeKeychainItemClient` is an in-memory two-domain dictionary with a scriptable
per-operation status queue and an operation log, which is what makes the precedence table,
the duplicate-creation arm, the migration ordering, and the corruption fixtures
deterministic unit tests instead of real-keychain integration tests.

Production Keychain identifiers (`ai.copynest.MasterKey`, `ai.copynest.MasterKey.wrapped`,
account `primary`) exist in exactly one place: `MasterKeyStoreFactory`. Both stores'
production-identifier inits (`service:`/`account:`) have no defaults, so a call site that
omits a coordinate is a compile error, not a silent "production" default (the bug class
that once let a test's `reopened` store touch the real login Keychain on every
`swift test` run). A `#if DEBUG` `precondition(!KeychainGuard.isForbiddenTestConstruction(...))`
backs that up at runtime: it traps only when the process runs under XCTest AND the
identifiers match a production coordinate pair, so `make run` (DEBUG, not XCTest) still
constructs production stores freely, and a release build compiles the check out entirely.
`KeychainClientIntegrationTests.swift` is the one test allowed to touch a real keychain,
under UUID-suffixed services with guarded teardown.

## Security invariants

- **Committed state always outranks a live probe.** A's precedence table means a
  transient SE-capability blip can never route storage away from a store that already has
  a committed key. SECURITY PIN: `MasterKeyStoreFactoryPrecedenceTests` tests 1, 2, 6, 8.
- **First-writer-wins on a creation race, never last-writer-destroys.** B's add-only
  creation with duplicate-refetch means a concurrent first launch can never seal rows
  under a key the other racer just discarded. SECURITY PIN: `MasterKeyCreationRaceTests`
  test 11 (`testSoftwareCreateDuplicateRefetchesWinner`).
- **No production path can overwrite a committed key item.** `rotate()` is gone; add-only
  plus duplicate-refetch is the entire write model.
- **A corrupt item is committed state, never absence.** D never mints over a present item
  that failed to parse. SECURITY PIN: `MasterKeyCorruptItemTests` (`testCorruptItemLeavesItemIntactAndMintsNothing`).
- **An unsigned process can never mint a duplicate over migrated history.** C's tombstone
  turns "DP unreachable" into a loud throw whenever committed DP state exists, closing the
  orphaning defect at the DP door too, on BOTH the `.absent` shape (a real unsigned READ)
  and the `.error`-34018 shape (kept for other OS builds). SECURITY PIN:
  `MasterKeyDataProtectionMigrationTests` (`testTombstonePresentAndDPUnreachableFailsLoud`,
  `testTombstonePresentAndDPAbsentFailsLoud`).
- **Key material and keyID are byte-preserved through every migration path.** No sealed row
  is ever rewritten; `CryptoBox`'s AAD (item id + UTI, see [[storage-arch]]) never includes
  the keyID, so key-material continuity is what opens rows and keyID continuity is what
  keeps the `key_id` column truthful; both are proved separately. See `docs/findings.md`
  (2026-07-24) for the precision note on this distinction.
- **Logging discipline unchanged.** Every failure path logs the error TYPE or the
  corruption field NAME only; never key bytes, blob bytes, or lengths of key material.
- **No entitlement changed.** `keychain-access-groups` already covers the data-protection
  keychain; nothing new was added to `CopyNest.entitlements`.

## Tests

| Test file | Pins |
|---|---|
| `MasterKeyStoreFactoryPrecedenceTests.swift` | every cell of A's table, including the finding-1 security pin (wrapped present, probe false, still selects the SE store and unwraps without minting) and the presence-error-fails-loud pin |
| `MasterKeyCreationRaceTests.swift` | add-only op-log ordering, duplicate-refetch convergence in both stores, the duplicate-then-vanished fail-loud case |
| `MasterKeyCorruptItemTests.swift` | all three `KeyItemCorruption` cases in both stores, corrupt-leaves-item-intact, corrupt-still-routes-to-the-right-store via the factory |
| `MasterKeyDataProtectionMigrationTests.swift` | the full C migration matrix: fresh-in-DP, add→verify→delete ordering, byte + keyID preservation through `CryptoBox`, tombstone content, the tombstone-plus-DP-unreachable fail-loud pin in both its `.error`-34018 and `.absent` shapes, the unsigned-fresh-machine mint, verify-mismatch cleanup, crash-recovery convergence (now also asserting the tombstone repairs itself), and the raw→SE-wrap→DP composite capstone |
| `KeychainItemEngineUnitTests.swift` | engine-level edges: `.valid()`/`.assertCorrupt()` fixtures, partial-domain cleanup failure tolerance |
| `KeychainGuardTruthTableTests.swift` | the full `isForbiddenTestConstruction` truth table: production identifiers under XCTest (forbidden), test-scoped identifiers under XCTest (allowed), production identifiers outside XCTest / `make run` (allowed) |
| `KeychainClientIntegrationTests.swift` | the real `SecItem` wrapper round-trips value + generic + accessibility against the legacy file keychain, UUID-suffixed service, guarded teardown; the only test touching a real keychain |
| `SecureEnclaveFallbackMatrixTests.swift` | the SE-store software-fallback arms per error type: `.keychain`/`.corruptItem` never trigger a fallback, and (audit LOW 5) no `.unwrapFailed` ever does either, since unwrap only ever runs on an already-committed item where a fallback would mint a second key |
| `MasterKeyMigrationFailureTests.swift` | failure injection at each migration step (add fails, read-back fails, verify mismatches), plus the tombstone-fail-loud pin's `.absent` twin |
| `MasterKeyFactoryErrorArmTests.swift` | factory presence-error arms per domain, corrupt-counts-as-committed, tombstone-counts-as-committed in both the `.error`-34018 and `.absent` shapes |
| `MasterKeyRaceCornerTests.swift` | SE wrapped-duplicate and corrupt-winner race corners |
| `MasterKeyLyingErrorTests.swift` | `errSecSuccess` never appears inside a thrown error, in either store |
| `MasterKeySecretSweepTests.swift` | the CLAUDE.md §6 sentinel sweep: no key material leaks across any error path |

---
*Generated: 2026-07-24*
*Based: Sources/CopyNestCore/Security/KeychainItemClient.swift, KeychainItemEngine.swift, MasterKeyStore.swift, MasterKeyStoreFactory.swift, SecureEnclaveMasterKeyStore.swift, SecureEnclaveKeyWrap.swift; docs/plan/fix-20-master-key-store-hardening-detailed.md; docs/plan/fix-20-master-key-store-hardening.md; Tests/CopyNestCoreTests/ (the fix-20 suites listed above)*
*Prompt: Create the security-arch component doc (fix-20 master-key store hardening, docs step): the KeychainItemClient/KeychainItemEngine seam, the factory's committed-state precedence table, race-safe creation and the removal of rotate(), the data-protection-keychain migration matrix and rollback story, the corruptItem error, the test seam and production-service guard, the security invariants, and the test inventory.*
