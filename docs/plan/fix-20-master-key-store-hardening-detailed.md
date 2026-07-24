# Fix 20 · Master key store hardening: detailed plan

**Track:** Fix  **Order:** 50  **Status:** Done (2026-07-25; implemented as specified with the dated §C correction; re-review SHIP)  **Depends on:** feature-11 (SE key wrap)
**Companion to:** `docs/plan/fix-20-master-key-store-hardening.md` (audit findings F1-F4, F9; done-criteria)

Key management is the most security-critical surface in the app: every sealed
row in `clipboard.sqlite` is only as safe, and only as recoverable, as the
master-key items in the Keychain. The light plan names five defects; this plan
makes each fix concrete: the factory's committed-state precedence table (A),
race-safe first creation and the removal of `rotate()` (B), the
data-protection-keychain migration matrix (C), the truthful `corruptItem` error
(D), the injected Keychain seam and the production-service guard (E), the scope
fences (F), the ordered implementation list (G), and the test-first list (H).
Every decision errs protective: when a choice trades convenience against "can
this ever mint a key over existing history", history wins.

## Current state (verified at HEAD, 2026-07-24)

All five audit findings verified against the code; the audit's line citations
are still current. Two precision notes for the ledger follow the list.

- `MasterKeyStoreFactory.swift:13-20` - `make()` selects purely from
  `SecureEnclaveMasterKeyStore.isAvailable()` (which forwards to
  `SecureEnclaveProbe.isAvailable()`); no committed-state inspection.
- `SecureEnclaveKeyWrap.swift:124-143` - the probe returns false on ANY
  `SecKeyCreateRandomKey` / `SecKeyCopyPublicKey` failure, not just missing
  hardware. Finding 1 confirmed: on a machine with SE-wrapped history, a
  transient probe failure selects `KeychainMasterKeyStore`, which finds no raw
  item (deleted by the earlier migration) and mints a fresh key
  (`MasterKeyStore.swift:25-28`); the next good launch unwraps the OLD key and
  `try? legacy.deleteRaw()` (`SecureEnclaveMasterKeyStore.swift:49`) destroys
  the blip key, permanently orphaning every clip sealed during the blip.
- `MasterKeyStore.swift:25-28, 81-102` and
  `SecureEnclaveMasterKeyStore.swift:139-159` - finding 2 confirmed:
  `loadOrCreate()` is fetch-then-rotate, and both `store()` and
  `storeWrapped()` are unconditional delete-then-add with no
  `errSecDuplicateItem` reconciliation. The race window is cross-process
  (`SecItemAdd` hits the shared securityd state; a login-item autostart racing
  a manual launch is the realistic shape), not in-process: `bootstrap()` calls
  `loadOrCreate()` exactly once (`AppDelegate.swift:208-212`).
- `MasterKeyStoreFactoryTests.swift:56-60` - finding 3 confirmed: the
  `reopened` store omits the `legacy:` override, so its steady-state
  `try? legacy.deleteRaw()` runs against the production
  `ai.copynest.MasterKey`/`primary` item on the developer's real login
  keychain, every `swift test` run. (The first store at lines 43-48 does
  override; only the reopen misses it.)
- Finding 4 confirmed: `kSecUseDataProtectionKeychain` appears nowhere in
  `Sources/` or `Tests/`, so every item lands in the legacy file keychain,
  where `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` is stored but not
  enforced.
- `MasterKeyStore.swift:49-57` and `SecureEnclaveMasterKeyStore.swift:125-133`
  - finding 5 confirmed: a present item whose `kSecValueData` or
  `kSecAttrGeneric` keyID fails to parse throws
  `keychainFailure(errSecSuccess)` / `keychain(errSecSuccess)`, a lying error.
- `rotate()` caller audit (decision B input): production reaches `rotate()`
  only through `loadOrCreate()`'s fresh-create arm (`MasterKeyStore.swift:27`,
  `SecureEnclaveMasterKeyStore.swift:63`, plus the fallback `legacy.rotate()`
  at `:79`). `AppDelegate` calls only `loadOrCreate()`. Direct `rotate()`
  callers exist solely in tests
  (`SecureEnclaveMasterKeyStoreTests.swift:196, 268`). The design.md §6.4
  "Rotate encryption key" setting is planned, unbuilt.
- Fail-loud consequence today: a `bootstrap()` throw surfaces via
  `NSApp.presentError(error)` (`AppDelegate.swift:95-99`); the app stays up
  but capture-dead. Loud and user-visible; fix-21 owns nicer surfacing.

**Precision notes (ledger, not silently absorbed):**

- **The "AAD continuity" wording is imprecise.** The AAD is
  `item.id + uti` (`ClipStore.swift:180`); the keyID is NOT part of any AAD.
  What actually keeps existing rows opening is byte-identical key MATERIAL.
  keyID preservation still matters, for two real reasons: the `key_id` column
  must stay truthful for fix-21's planned mismatch classification, and
  CLAUDE.md §6 / design.md §6.2 state keyID preservation as the migration
  invariant. This plan preserves both key bytes and keyID everywhere and
  proves each separately, but names the invariant correctly: key-material
  continuity opens rows; keyID continuity keeps metadata truthful.
- **Light-plan refinement on the raw-only cell.** The light plan's step 1
  says "raw software item present and no wrapped blob -> software store".
  Taken literally that makes feature-11's raw-to-wrapped migration dead code
  forever, because the migration arm lives inside the SE store and would
  never be selected again. A (below) assigns the raw-only cell to the SE
  store instead, which is safe on every hardware class (the
  `-34018`/`errSecUnimplemented` fallback already degrades to the raw load)
  and preserves the migration. The light plan's INTENT, committed state must
  never let a probe blip mint, is kept exactly.

## A. Factory precedence: committed state first, probe last

### Decision

`MasterKeyStoreFactory.make()` inspects committed Keychain state BEFORE any
capability probe. Presence checks are metadata-only reads (no `kSecReturnData`,
the factory never touches key bytes) through the injected Keychain client (E),
one per item coordinate: the wrapped service `ai.copynest.MasterKey.wrapped`
and the raw service `ai.copynest.MasterKey`, each resolved across both
keychain domains once C lands (data-protection first, legacy file second, plus
the C tombstone). Each check returns present / absent / error(OSStatus).

Effective state feeds this table (W = wrapped item committed anywhere, R = raw
item committed anywhere):

| W | R | Probe | Store | Behavior |
|---|---|---|---|---|
| present | absent | not consulted | SE store | Steady state: unwrap the blob; FAIL LOUD on any unwrap failure (existing guard). Never mints. |
| present | present | not consulted | SE store | Crash-interrupted feature-11 migration. W is authoritative: it was written from R with the same keyID before `deleteRaw` ran. Unwrap W, best-effort raw cleanup (existing behavior, pinned by the current test 4). |
| absent | present | not consulted | SE store | The migration arm owns this cell: signed on SE hardware wraps preserving keyID; `-34018`/`errSecUnimplemented` degrades to the software raw load (no migration, nothing deleted); any other error throws with the raw item intact. |
| absent | absent | consulted | probe true: SE; false: software | The only genuinely fresh cell. The probe's sole remaining job is choosing the creation path. |
| error (either check) | any | not consulted | SE store | Indeterminate is NOT absent. Route to the SE store, whose own read hits the same fault and throws loudly. Never mint on an indeterminate read. |

One classification refinement inside "error": once C lands,
`errSecMissingEntitlement` on a data-protection-domain query is not a blip, it
is the deterministic "this process is unsigned and can never read DP" answer.
That case falls back to the legacy-file + tombstone worldview (C spells out
the cells); every other unexpected status stays in the fail-loud error row.

### Rationale

- The probe answers "can this hardware create an SE key", which is the wrong
  question for any machine that already committed a store choice. Committed
  state is durable and cheap to read; the probe is a live capability test that
  can blip. Finding 1 is exactly the cost of consulting the live test when the
  durable answer exists.
- Raw-only choosing the SE store (the light-plan refinement above) costs
  nothing on any hardware: SE-capable signed runs migrate as designed,
  everything else degrades to the raw load through the existing
  fallback-status recognition. A probe blip in this cell was already harmless
  (the software store would load the same raw item), but not consulting the
  probe at all removes the question.
- Treating a presence-check error as absence would let a transiently locked or
  faulting keychain mint a key over history, the same shape as finding 1 by a
  different door. Indeterminate must converge on the store that fails loud.
- The probe stays for the fresh cell rather than being deleted outright:
  first-run behavior on non-SE Intel should be a positive capability decision,
  not an error-code-driven fallback, and the probe is already proven there.

### What it means for tests

The factory becomes deterministically testable through the fake client plus a
probe spy: every table cell is a unit test, and the spy asserts the probe is
invoked in exactly one cell (H, tests 1-9). The finding-1 scenario itself,
wrapped item present plus probe false, is the headline red-first test.

## B. Race-safe first creation, and the end of rotate()

### Decisions

1. **First creation is add-first.** `store()` / `storeWrapped()` drop the
   unconditional `SecItemDelete` and issue only `SecItemAdd`. On
   `errSecDuplicateItem`, re-fetch the item once and return the winner's
   key + keyID; the loser's freshly minted key is discarded before anything is
   ever sealed under it. If the re-fetch finds nothing (a delete slipped
   between add and fetch, theoretical once production deletes are gone), throw
   `keychainFailure(errSecDuplicateItem)`: fail loud, never loop, never mint
   again.
2. **No `SecItemUpdate` path.** With `rotate()` gone (next point), no
   production path legitimately overwrites a committed key item, so
   update-in-place is dead weight. Add-only plus duplicate-refetch is the
   whole write model.
3. **`rotate()` is removed** from `MasterKeyStoring` and from both stores'
   public API. The fresh-create arm becomes a private `createFirstKey()`
   (same body: mint, wrap where applicable, add-first store). The existing
   `deleteRaw()` stays: it is the sanctioned, migration-ordered delete (only
   ever runs after the wrapped blob is durable).

### Rationale

- The current delete-then-add means the last writer silently destroys the
  first writer's committed key; the first writer keeps sealing rows under a
  key that no longer exists in the Keychain. `SecItemAdd` is atomic in
  securityd, so add-first with duplicate-refetch is the only reconciliation
  primitive that converges cross-process. Both racers of a concurrent
  feature-11 migration wrap the SAME raw key and keyID, so the duplicate arm
  converges there too, whichever blob wins.
- `rotate()` today destroys access to every sealed row with no re-encryption,
  and nothing in production can reach it except the fresh arm. The planned
  "re-key on demand" (design.md §6.4) needs a two-phase API that re-encrypts
  before retiring the old key; a bare mint-and-overwrite is not a partial
  implementation of that, it is a data-loss footgun. Removing it makes "no
  production path can overwrite a committed key item" a structural property
  instead of a code-review obligation. The future re-key feature designs its
  own API against the seam; nothing here forecloses it.

### What it means for tests

The duplicate arm is scripted through the fake client (H, tests 10-13). The
rotate-dependent tests (`testRotateMintsNewKeyIDAndReplacesWrapped`,
`testRotateAlsoFallsBackOnMissingEntitlement`) are removed with the API; their
surviving intent, fresh creation writes the right item on the right path, is
already carried by the fresh-install tests through `loadOrCreate()`. The
removal itself is a compile-time fence, not a runtime test.

## C. Data-protection keychain adoption and migration

### Facts the design leans on

- `kSecUseDataProtectionKeychain: true` routes an item to the DP keychain,
  where `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` is actually enforced.
- The DP keychain requires a provisioned application identity. In an unsigned
  process (`swift test`, `make run`) every DP-targeted `SecItem*` call fails
  with `errSecMissingEntitlement` (-34018), deterministically, reads included.
  An unsigned process cannot even SEE a DP item.
- The app's `keychain-access-groups` entitlement is already declared; no
  entitlement change is needed.

### Decisions

1. **Dual-domain read, DP authoritative.** Every fetch resolves DP first,
   legacy file second. When both hold a copy they are byte-identical by
   construction (see 3); DP wins.
2. **Migration trigger: lazily, inside `loadOrCreate()`,** when an item is
   found only in the legacy file domain. One code path, same shape as
   feature-11's in-line raw-to-wrapped migration. No separate migrator, no
   launch task.
3. **Migration ordering: add, verify, then delete.**
   (1) `SecItemAdd` the item into DP (same service/account/accessible attrs
   plus the DP flag); (2) read it back from DP and verify byte equality of
   `kSecValueData` AND `kSecAttrGeneric` against the legacy copy; (3) only
   after a passing verify, delete the legacy copy and write the tombstone
   (point 5). The read-back equality is what "proves success"; the
   destructive step is gated on it, never on the add status alone.
4. **Failure handling never breaks a working install.**
   - DP add fails `-34018`: this process cannot use DP (unsigned). Stay on
     the legacy item untouched, one metadata-only log line, retry on a future
     (signed) launch. This IS the `swift test` / `make run` steady state.
   - DP add fails any other status, or the verify mismatches: best-effort
     delete of the DP copy (no divergent twins), keep legacy authoritative,
     log the error TYPE only, return the already-loaded legacy key. The
     launch succeeds; migration retries next launch. Nothing is deleted on
     any failure path.
5. **Tombstone: the unsigned-process guard.** When a service migrates to DP,
   write a companion legacy-file item `<service>.dpMigrated` whose value is
   the keyID STRING only (metadata; the keyID already lives in item attrs
   today, never key material). Purpose: an unsigned process gets `-34018`
   from every DP read and would otherwise see "nothing committed" on a
   migrated machine and mint a fresh key, finding 1 reborn in the DP era.
   With the tombstone: DP unreachable + tombstone present = committed state
   exists that this process cannot read, FAIL LOUD with a message naming the
   condition. DP unreachable + no tombstone + legacy empty = genuinely fresh
   unsigned machine, mint in the legacy file domain (today's behavior; the
   dev loop keeps working). The tombstone is never deleted; it costs one inert
   item and protects every future unsigned run.
6. **Composite migration in one launch** (signed, SE hardware, pre-feature
   raw item): legacy raw -> SE wrap preserving keyID -> wrapped blob written
   directly to DP (no intermediate legacy-wrapped state) -> verify -> legacy
   raw deleted -> tombstones written. `deleteRaw()` becomes both-domain and
   stays idempotent.
7. **No explicit `kSecAttrAccessGroup`.** Considered and rejected: the
   default group is correct for a single-app entitlement, and a wrong
   explicit group is a launch-failure class the manual pass would then have
   to debug. The signed-app manual pass verifies the default lands where
   expected.

### The migration matrix

Cells marked (seam) are pinned by unit tests through the fake client; cells
marked (manual) are provable only in the signed .app under the feature-11
manual rule.

| Environment | Fresh install | Existing legacy item | Already migrated |
|---|---|---|---|
| Signed sandboxed .app | Item born in DP (seam for ordering, manual for real acceptance) | add -> verify -> delete + tombstone (seam; manual once end to end) | DP read only; no legacy writes (seam) |
| `make run` (unsigned dev) | DP errors `-34018`; no tombstone; mint in legacy file, status quo (seam) | Legacy item loads; DP add fails `-34018`; nothing migrated, nothing deleted (seam) | DP unreachable + tombstone present: FAIL LOUD, no mint (seam) |
| `swift test` | Same as `make run` fresh; suites use UUID test services on the fake or legacy domain (seam) | Same as `make run` (seam) | Same as `make run` (seam) |

### What swift test can prove vs the manual pass

The fake client (E) makes every ordering, verification, tombstone, `-34018`,
and convergence behavior a deterministic unit test, including the crash
states (both-domain copies present; DP copy present but verify pending).
`swift test` can NEVER prove: that real securityd accepts the exact DP
attribute dictionaries from the sandboxed signed app, the real `-34018`
shapes, the access-group default, cross-binary legacy-file ACL behavior, or
the SE + DP composite on real hardware. Those are fenced to the signed-app
manual checklist (G, step 8): fresh install lands in DP; a seeded legacy item
migrates with history still opening; `make run` after migration fails loud
with the tombstone message. This extends the existing feature-11 manual rule;
it does not weaken any test-first obligation for the logic.

### Rollback story

Enumerated crash points, each leaving at least one complete, verified copy:

- Before the DP add: legacy intact, nothing changed.
- After DP add, before verify: both copies exist; next launch reads DP first,
  re-verifies against legacy if still present, completes or cleans up.
- After verify, before legacy delete: both copies, byte-identical; next
  launch prefers DP and completes the legacy delete idempotently.
- After legacy delete, before tombstone write: DP copy authoritative; the
  tombstone write re-runs next launch (its absence only weakens the
  unsigned-process guard until then, never key availability).

Divergence between domains cannot arise from this code (nothing rewrites
committed items after B), and a detected mismatch deletes nothing.

**Dated correction (2026-07-25), following an audit's empirical probe-binary
finding.** Two amendments to the rollback story above, landed as a fold onto
this plan rather than a separate fix:

- The "tombstone write re-runs next launch" row undersold the gap: the
  original code only re-ran the tombstone write on the NEXT full migration
  pass (`migrateToDataProtection()`), so a DP-present-but-untombstoned item
  from a crash at this exact point stayed untombstoned across every steady-
  state (DP-present, no migration needed) launch in between. `resolve()`'s
  DP-present arm now repairs the tombstone directly, presence-gated so the
  steady state with an intact tombstone issues no legacy-domain write (test
  31 still holds). This closes the crash-between-delete-and-tombstone window
  at the point it actually opens, not just on the next migration.
- The DP-present arm's `cleanupIfPresent(in: .legacyFile)` deletes a leftover
  legacy copy unconditionally, without first re-verifying it is byte-identical
  to the DP copy that was just read. This is recorded as-is, not code-changed:
  it is the direct consequence of decision C1 (DP is authoritative once
  present) and the divergence-cannot-arise claim two paragraphs up, not an
  overlooked gap. Filed as the audit's LOW 4.

The MAJOR-severity finding from the same audit is a different gap entirely:
`resolveLegacyOnly()`/`peekLegacyOnly()` and `MasterKeyStoreFactory.combinedPresence()`
originally consulted the tombstone only inside the `.error`-shaped DP-unreachable
arm. The probe binary showed an unsigned process's DP presence/fetch reads
actually return `errSecItemNotFound` (mapped to `.absent`), not
`errSecMissingEntitlement`; only a DP ADD returns `-34018`. So the `.absent`
arm fell straight through to "nothing here" on a migrated machine, reviving
finding 1 at the DP door. Fixed: the tombstone is now consulted whenever DP
fails to answer `.present`, covering both shapes; see `docs/components/security-arch.md`
§C and `docs/findings.md` for the full writeup.

## D. The corruptItem error

### Decisions

- **Name:** `corruptItem(KeyItemCorruption)`, added to both error enums
  (`KeychainMasterKeyStore.KeyError` and `SecureEnclaveWrapError`), sharing
  one small type:

  ```swift
  public enum KeyItemCorruption: String, Sendable {
      case missingValueData      // item present, kSecValueData absent/untyped
      case missingKeyID          // kSecAttrGeneric attribute absent
      case unparseableKeyID      // attribute present, not a UTF-8 UUID string
  }
  ```

- **Metadata carried: the field-shape name only.** Never the bytes, never a
  length, never a prefix. The `String` raw value is safe for the
  metadata-only log discipline (§6). Nothing else rides the case.
- **Mapping:** the current single guard in `fetch()` / `fetchWrapped()`
  splits in two: `status != errSecSuccess` keeps throwing
  `keychainFailure(status)` / `keychain(status)` (a real OS error, truthfully
  labeled); `status == errSecSuccess` with a failed parse throws
  `corruptItem(<field>)`. `errSecSuccess` can no longer appear inside an
  error.
- **Corrupt fails LOUD, and is never treated as absent.** A present item is
  committed state. Treating it as absent would mint a fresh key over
  history, which is precisely the §6 steady-state invariant ("unwrap failure
  fails loud, never mints") applied one layer down: a corrupt read and a
  failed unwrap are the same event class, "committed state that did not
  load". A corrupt read may even be transient keychain misbehavior; a throw
  is recoverable on the next launch, a minted key is forever. The user-facing
  consequence is today's loud path: `bootstrap()` throws,
  `NSApp.presentError` shows it, fix-21 makes it friendlier.
- **Factory interplay:** presence checks (A) are existence-only and never
  parse, so a corrupt item still counts as committed, routes to the right
  store, and surfaces as `corruptItem`, not as a fresh install.

### What it means for tests

Each corruption field is a scripted fake-client fixture per store; the
behavioral pins are "throws corruptItem, not keychainFailure(errSecSuccess)",
"the item is left byte-identical", and "no mint happened on either domain"
(H, tests 14-19).

## E. Test seams and the production-service guard

### The Keychain client seam

A narrow protocol replaces direct `SecItem*` calls in both stores and the
factory (names indicative):

```swift
protocol KeychainItemClient: Sendable {
    func fetch(_ coords: ItemCoordinates, domain: KeychainDomain) throws -> KeyItemRecord?
    func presence(_ coords: ItemCoordinates, domain: KeychainDomain) -> ItemPresence  // present/absent/error(OSStatus)
    func add(_ record: KeyItemRecord, _ coords: ItemCoordinates, domain: KeychainDomain) throws
    func delete(_ coords: ItemCoordinates, domain: KeychainDomain) throws
}
```

`KeychainDomain` is `.dataProtection` / `.legacyFile`; `KeyItemRecord` is
value bytes + generic (keyID) bytes + accessibility. The real implementation
is a thin `SecItem*` wrapper (the only file that spells
`kSecUseDataProtectionKeychain`); the fake is an in-memory two-domain dict
with a scriptable per-operation status queue and an operation log, which is
what makes A's error cells, B's duplicate arm, C's ordering/verify/tombstone
logic, and D's corrupt fixtures deterministic unit tests. The
`KeyWrapping` seam (`FakeKeyWrap` / `FailingKeyWrap`) is unchanged.

### The production-service guard (two layers)

1. **Compile-time (primary): remove the defaulted identifiers.**
   `KeychainMasterKeyStore.init` and `SecureEnclaveMasterKeyStore.init` lose
   their default `service:` / `account:` / `legacy:` values; the production
   strings move into `MasterKeyStoreFactory`, the single place they exist.
   Finding 3 was caused by a defaulted parameter silently meaning
   "production"; after this, omitting `legacy:` is a compile error, and the
   bug class is gone, not just this instance.
2. **Runtime (backstop): a DEBUG-only precondition.** Both inits call
   `precondition(!KeychainGuard.isForbiddenTestConstruction(service:, account:, environment:))`
   under `#if DEBUG`. The pure predicate returns true only when the process
   runs under XCTest (`XCTestConfigurationFilePath` / `XCTestBundlePath` in
   the injected environment) AND the identifiers match the production
   strings. `make run` is a DEBUG build but not XCTest, so it constructs
   production stores freely; release builds compile the check out entirely
   (no environment sniffing ships). The predicate is a pure function tested
   with injected environments (H, test 20); the trap itself is enforcement,
   deliberately untestable (a trap failing the suite is the mechanism
   working).

Why a precondition and not a throwing init: a throwing init would force
`try` through the factory and every production call site for a condition
that is always a test-authoring bug, and a thrown error can be swallowed;
a trap cannot. Why not `#if DEBUG` alone without the XCTest check: `make run`
is DEBUG and legitimately uses production identifiers.

### Fixing finding 3 without losing coverage

The `reopened` store in `testCryptoBoxOpensPayloadAfterWrapUnwrapPreservesKeyID`
gets the same test-scoped `legacy` as the first store (after layer 1 the
compiler forces it; G lands a one-line hazard fix first so no intermediate
suite run touches production items). Coverage is preserved: the test still
proves reopen-unwrap key and keyID continuity, and its steady-state cleanup
arm now verifiably targets the test raw service. The existing
`SecureEnclaveMasterKeyStoreTests` logic suite ports onto the fake client
(losing real-keychain residue risk entirely); one small integration file
keeps the real `SecItem` wrapper covered against the legacy file keychain
with UUID-suffixed services and guarded teardown (H, test 32).

## F. Scope fences (what fix-20 does NOT do)

- **fix-21's surface, untouched:** no `key_id` read-back at decrypt time, no
  per-row failure classification (mismatch vs GCM auth vs corrupt payload),
  no decrypt-failure counting or notices, no release-build SE-fallback
  notice. fix-20 ends where the stores return truthful errors; fix-21
  consumes them.
- **No key-rotation feature.** `rotate()` is removed without building its
  replacement; the design.md §6.4 re-key remains planned.
- **No SQLCipher** (feature-10), **no Touch-ID unwrap gating** (feature-05),
  **no async detect-API work** (feature-07b).
- **No SE wrap changes:** algorithm, application tag, access control, and the
  probe's internals are untouched; only the probe's consultation is narrowed.
- **No CryptoBox / AAD / HMAC / ClipStore changes.** Key material and keyID
  are byte-preserved through every path, so no sealed row is rewritten, ever.
- **No entitlement changes** (`keychain-access-groups` already declared).
- **Accepted residuals:**
  - Unsigned runs (`swift test`, `make run`) stay on the legacy file
    keychain with accessibility unenforced; the shipping posture is the
    signed app.
  - Real DP-keychain acceptance, real `-34018` shapes, access-group
    defaults, and cross-binary legacy-file ACL prompts are only provable in
    the signed-app manual pass (feature-11 rule, extended).
  - The tombstone discloses THAT a DP-migrated key exists plus its keyID:
    metadata of the same class as today's item attributes, no key material.
  - DP-error recognition matches `errSecMissingEntitlement` by code,
    mirroring feature-11's accepted fallback-code matching.
  - A cross-domain byte mismatch is handled conservatively (delete nothing,
    keep legacy authoritative) rather than auto-healed; it cannot arise from
    this code and a heal would be a guess.
  - The duplicate-then-vanished creation cell throws loud rather than
    retrying; the window is theoretical once production deletes are gone.

## G. Ordered implementation list

1. **Hazard fix first (one line):** pass an explicit test-scoped `legacy:` to
   the `reopened` store in `MasterKeyStoreFactoryTests.swift:56-60`, so no
   suite run during the rest of this work can touch the production item.
2. **Seam:** introduce `KeychainItemClient` + the real `SecItem` wrapper +
   the in-memory fake; refactor both stores onto it byte-identically (pure
   refactor, suite stays green); port the logic suites to the fake; add the
   real-keychain integration file.
3. **D, corruptItem:** split the guards, add the case + `KeyItemCorruption`.
   Red-first.
4. **B, creation:** add-first with duplicate-refetch in both stores; remove
   `rotate()` from the protocol and both stores; private `createFirstKey()`;
   restructure the rotate-dependent tests. Red-first.
5. **A, factory precedence:** presence checks, the committed-state table,
   probe narrowed to the fresh cell. Red-first (the finding-1 test leads).
6. **E, guard:** remove defaulted identifiers (production strings move into
   the factory), add the DEBUG XCTest precondition + pure predicate.
7. **C, data-protection keychain:** dual-domain read, lazy verified
   migration, tombstone, both-domain `deleteRaw`, composite migration.
   Red-first per matrix cell on the fake. Riskiest step, deliberately last,
   landing on an already-hardened base.
8. **Docs + manual pass:** update design.md §6.2's implementation-status
   paragraph and CLAUDE.md §6's key bullet (store selection, DP keychain,
   rotate removal, corrected continuity wording); extend the feature-11
   manual checklist with the DP cells (fresh install in DP; seeded legacy
   migrates with history intact; `make run` after migration fails loud on
   the tombstone); record the two ledger notes from Current state in
   PROGRESS.md; run `graphify update .`.

Each step is a separately reviewable commit; steps 3-7 follow the
copynest-tdd red-green loop with their H tests written first.

## H. Test-first list (the red step)

Determinism rule: every Keychain behavior runs against the fake client with
scripted statuses and an operation log; no test depends on the host's
hardware, signing state, or real keychain contents except the single
integration test (32), which uses UUID-suffixed services and guarded
teardown. Fixed keys and keyIDs come from literal bytes.

Factory precedence (fake client + probe spy), new
`MasterKeyStoreFactoryPrecedenceTests.swift`:

1. `testWrappedPresentProbeFalseSelectsSEStore` - the finding-1 pin: wrapped
   item committed, probe scripted false, factory yields the SE store.
   SECURITY PIN.
2. `testWrappedPresentProbeFalseUnwrapsWithoutMinting` - end to end through
   the factory-built store: the committed key returns, no write lands on the
   raw coordinates. SECURITY PIN: the orphaning scenario itself.
3. `testBothPresentSelectsSEStoreUnwrapsWrappedAndCleansRaw` - the
   mid-migration crash cell: W authoritative, raw cleaned up, key + keyID are
   the wrapped item's.
4. `testRawOnlySelectsSEStoreAndMigratesPreservingKeyID` - migration
   proceeds under a working wrap; keyID equality asserted.
5. `testRawOnlyWithUnimplementedWrapLoadsRawViaSoftwareFallback` - the Intel
   cell: raw loads, nothing wrapped, nothing deleted.
6. `testProbeConsultedOnlyWhenBothAbsent` - spy count is zero across cells
   1-5 and one in the fresh cell. SECURITY PIN: the probe can no longer
   outvote committed state.
7. `testFreshInstallProbeTrueCreatesWrappedProbeFalseCreatesRaw` - both
   fresh arms.
8. `testIndeterminatePresenceFailsLoudAndNeverMints` - presence scripted to
   `errSecInteractionNotAllowed`: loud throw, no write on any coordinate.
   SECURITY PIN.
9. `testPresenceChecksNeverRequestItemData` - the op log shows no data-read
   on any presence query (the factory never touches key bytes).

Race-safe creation (fake client, both stores),
`MasterKeyCreationRaceTests.swift`:

10. `testCreateIssuesAddWithoutDelete` - op log: no delete precedes the add,
    in either store.
11. `testSoftwareCreateDuplicateRefetchesWinner` - scripted
    `errSecDuplicateItem`: the returned key + keyID are the pre-existing
    item's; a payload sealed under the returned key opens under the winner's
    key. SECURITY PIN: the loser must never seal under a discarded key.
12. `testSEWrappedDuplicateConverges` - two migrations race on the same raw
    key: duplicate arm returns the committed blob's key; keyID identical
    either way.
13. `testDuplicateThenMissingFailsLoud` - duplicate, then re-fetch nil:
    throws, exactly one mint attempt, no second add.

corruptItem (fake client fixtures, both stores),
`MasterKeyCorruptItemTests.swift`:

14. `testMissingValueDataThrowsCorruptItem` - both stores.
15. `testMissingKeyIDAttrThrowsCorruptItem` - both stores. SECURITY PIN:
    finding 5's exact shape; asserts the error is `corruptItem(.missingKeyID)`
    and that `errSecSuccess` appears in no thrown error.
16. `testUnparseableKeyIDThrowsCorruptItem` - garbage generic bytes.
17. `testCorruptItemLeavesItemIntactAndMintsNothing` - after the throw the
    item is byte-identical and no coordinate gained a new item. SECURITY
    PIN: corrupt is never treated as absent.
18. `testCorruptWrappedStillRoutesToSEStoreViaFactory` - presence counts a
    corrupt item as committed; the surfaced error is `corruptItem`, not a
    fresh install.
19. `testKeychainErrorStatusStillMapsToKeychainFailure` - the non-corrupt
    half of the old guard keeps its truthful OS-status mapping.

Guard (pure predicate), in the factory test file:

20. `testForbiddenConstructionPredicateCells` - (prod identifiers, XCTest
    env) true; (test identifiers, XCTest env) false; (prod identifiers, no
    XCTest env, i.e. `make run`) false.

Data-protection migration (fake client, two domains),
`MasterKeyDataProtectionMigrationTests.swift` - the matrix, pinned per cell
where a seam exists:

21. `testSignedFreshInstallWritesToDataProtectionDomain` - item born in DP,
    legacy empty.
22. `testLegacyItemMigratesAddVerifyDeleteInOrder` - op log order: DP add,
    DP read-back, legacy delete; the delete never precedes a passing verify.
    SECURITY PIN: the destructive step is gated on proof.
23. `testDPMigrationPreservesBytesAndKeyID` - byte equality of value and
    generic across domains, plus seal-before / open-after through `CryptoBox`
    (key-material continuity, the invariant that actually opens rows).
    SECURITY PIN.
24. `testDPMigrationWritesTombstoneCarryingKeyIDOnly` - tombstone value is
    the keyID string; the op log shows no key bytes written outside DP.
    SECURITY PIN.
25. `testDPEntitlementErrorStaysOnLegacyUntouched` - `-34018` on the DP add:
    legacy item intact, no delete, no tombstone, key returned (the
    `swift test` / `make run` existing-item cells).
26. `testTombstonePresentAndDPUnreachableFailsLoud` - `-34018` on DP reads +
    tombstone present: loud throw, no mint on any coordinate. SECURITY PIN:
    finding 1's shape cannot return through the DP door.
27. `testUnsignedFreshMachineMintsInLegacy` - `-34018` on DP + no tombstone +
    empty legacy: the dev loop still gets a key, in the legacy domain.
28. `testVerifyMismatchDeletesNothingAndKeepsLegacyKey` - scripted divergent
    read-back: best-effort DP cleanup, legacy authoritative, loaded key
    returned, no throw.
29. `testCrashBetweenDPAddAndLegacyDeleteConvergesNextLoad` - both domains
    populated identically: DP wins, legacy delete completes, stable result.
30. `testCompositeRawToSEWrapToDPInOneLaunch` - the capstone: seeded legacy
    raw + a payload sealed under it; one `loadOrCreate()`; wrapped blob in
    DP, raw gone from both domains, tombstones present, the payload still
    opens, keyID preserved. SECURITY PIN: full-path continuity.
31. `testAlreadyMigratedReadsDPWithNoLegacyWrites` - steady state issues no
    legacy-domain writes.

Real-keychain integration, `KeychainClientIntegrationTests.swift`:

32. `testRealClientRoundTripsItemWithAttributes` - the real `SecItem`
    wrapper round-trips value + generic + accessibility against the legacy
    file keychain under a UUID-suffixed service, then deletes it in
    teardown. The only test allowed to touch a real keychain; the E guard
    makes production identifiers unconstructible here.

Known test churn: `SecureEnclaveMasterKeyStoreTests` ports to the fake client
(its scenarios 1-5 and the fallback trio map onto tests above; the two
rotate tests are removed with the API); `MasterKeyStoreFactoryTests` is
rewritten around the precedence table; the `SecureEnclaveTestSupport` real
keychain helpers survive only for test 32.

## Security analysis

- **Finding 1 (orphaning):** the §6 violation is silent, irreversible loss of
  sealed history. A closes it by making durable committed state outrank a
  live capability probe, with the indeterminate row converging on fail-loud;
  tests 1, 2, 6, 8 pin it, and test 26 pins the same shape at the DP door.
- **Finding 2 (race):** delete-then-add lets a concurrent first launch seal
  rows under a destroyed key. B's add-first + duplicate-refetch makes
  first-writer-wins structural, and removing `rotate()` removes the only API
  that could overwrite a committed key item; tests 10-13.
- **Finding 3 (test hits production):** fixed structurally (defaults
  removed, production strings only in the factory) plus a DEBUG XCTest trap;
  the suite can no longer construct a production-pointed store at all.
- **Finding 4 (unenforced accessibility):** C moves items to the DP keychain
  where `ThisDeviceOnly` is enforced, with a verified, delete-last,
  crash-safe migration and an explicit unsigned-process guard; nothing key-
  material-shaped ever exists outside the Keychain, and the tombstone carries
  metadata only.
- **Finding 5 (lying error):** D makes every corrupt read loud and truthful,
  and keeps "present but unreadable" firmly in the never-mint class, the
  §6 steady-state invariant extended to parse failures.
- **Logging discipline:** every new failure path logs the error TYPE /
  corruption field name only; no key bytes, no blob bytes, no lengths of key
  material, matching §6 and the fix-16 precedent.

## Done when

- Every cell of A's precedence table behaves as specified; a committed store
  survives a probe blip with zero writes to the other store's coordinates.
- Concurrent first creation converges on one key in both stores; no
  production path issues an unconditional delete of a key item; `rotate()`
  no longer exists.
- `swift test` cannot construct a store pointing at the production service
  (compile-time defaults gone, DEBUG trap as backstop) and the suite touches
  a real keychain only in test 32 under UUID services.
- The DP migration matrix holds in every seam-testable cell; the signed-app
  manual checklist passes (fresh install in DP, seeded legacy migrates with
  history intact, `make run` after migration fails loud on the tombstone).
- Corrupt items throw `corruptItem` with a field name, never
  `keychainFailure(errSecSuccess)`, and never mint.
- All of H green; `swift build` + `swift test` green; docs and ledger notes
  from G step 8 landed.

---
*Generated: 2026-07-24 00:00:00*
*Based: docs/plan/fix-20-master-key-store-hardening.md; code at HEAD on dev (1092bb7): Sources/CopyNestCore/Security/MasterKeyStoreFactory.swift, MasterKeyStore.swift, SecureEnclaveMasterKeyStore.swift, SecureEnclaveKeyWrap.swift, CryptoBox.swift, Sources/CopyNestApp/AppDelegate.swift (bootstrap), Sources/CopyNestCore/Storage/ClipStore.swift (AAD), Tests/CopyNestCoreTests/MasterKeyStoreFactoryTests.swift, SecureEnclaveMasterKeyStoreTests.swift, SecureEnclaveTestSupport.swift; docs/design.md §6; docs/plan/fix-21-decrypt-failure-surfacing.md (boundary); format model: docs/plan/fix-16-dedupe-bump-correctness-detailed.md*
*Prompt: Detail fix-20 (master key store hardening) for the plan loop: verify the five audit findings against HEAD, then decide the factory's committed-state precedence table, race-safe first creation and the fate of rotate(), the data-protection-keychain migration matrix with rollback and swift-test/manual fencing, the corruptItem error design, the injected-seam and production-service-guard test design, and the scope fences; produce the ordered implementation list and the numbered red-first test list, flagging stale or imprecise audit premises for the ledger.*
