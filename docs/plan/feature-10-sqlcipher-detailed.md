# Feature 10 · SQLCipher whole-DB encryption: detailed plan (feasibility PROVEN, decision-gated)

**Track:** Feature  **Order:** 10  **Status:** Decision-gated (feasibility proven by spike 2026-06-14)  **Depends on:** a one-time dependency-strategy decision (below)
**Companion to:** `docs/plan/feature-10-sqlcipher-db-encryption.md` (scope + acceptance test)

Encrypt the WHOLE SQLite database (every metadata column, the `sqlite_master` schema,
indexes, FTS internals), not just the payload bytes that `CryptoBox` already AES-GCM seals.
Acceptance test (from the light plan): copy `clipboard.sqlite` off-device and it is
unreadable without the Keychain key, no metadata and no hashes. This closes the
cleartext-metadata gap that feature-08 (PII labels), feature-03 (dedupe HMAC), and the
design's own §6.2 note all flagged.

## Status: feasibility is PROVEN; one decision gates implementation

A throwaway-worktree spike (2026-06-14, on macOS 15.7.7 / SDK 26.2 / Swift 6.2.4 / Apple
Silicon) proved this works under GRDB 7 + SPM with a real 3-part ciphertext test:
1. Open a fresh DB, `PRAGMA key`, insert `COPYNEST_CANARY_PLAINTEXT`, close → on-disk file
   has NEITHER the canary string NOR the `SQLite format 3` header (independently confirmed
   with `xxd`/`grep`, not just an in-process scan).
2. Negative control: the stock system-SQLite build leaves the canary + header in plaintext
   (so `PRAGMA key` was really doing something, not being silently ignored).
3. Reopen with no key or a wrong key → fails `SQLite error 26: file is not a database`;
   reopen with the correct key → returns the canary. Holds for a raw 256-bit key too.
The whole existing suite (481 tests in the spike's tree) passed against the SQLCipher build.

### The gating decision (yours to make): how to obtain a codec-enabled GRDB

macOS's system `libsqlite3` has no `SQLITE_HAS_CODEC`, so `PRAGMA key` no-ops against it. The
standard `groue/GRDB.swift` SPM product links that system SQLite. Using SQLCipher therefore
needs GRDB's SPM manifest edited to swap its `GRDBSQLite` system-library target for the
SQLCipher one. The GRDB maintainer ships this exact recipe as commented `// GRDB+SQLCipher:`
lines in GRDB's own `Package.swift` (v7.10.0+); SE-0450 package traits would make it
trait-only and fork-free, but traits aren't reliably usable from upstream yet. So today one
of these is required:

| Option | What it is | Pros | Cons | Recommendation |
|---|---|---|---|---|
| A. In-tree vendored fork | Commit GRDB's source under `Vendor/GRDB-SQLCipher/` with the 4 maintainer edits applied; `Package.swift` uses a local `path:` dep | Self-contained, reproducible, no external account, proven by the spike | Bloats the repo with all of GRDB; manual re-sync on upstream security releases | Viable if you want zero external deps |
| B. Your own GitHub fork | Fork `groue/GRDB.swift`, apply the 4 edits, push, reference by URL+tag | Clean dep graph, small repo, easy to re-sync via merge | Requires hosting + maintaining a fork under your GitHub (I can't create it) | **Recommended** if you're OK hosting a fork |
| C. Third-party fork | Point at an existing SQLCipher-GRDB fork (`mezhevikin/GRDB.SQLCipher.swift`; DuckDuckGo's, on 7.4.1) | No fork to maintain yourself | Trusting a third party for the CRYPTO layer; cadence not yours; DDG "no contributions" | Avoid for a security feature unless vetted |

Every path is a supply-chain commitment for the encryption layer, which is why it's a
deliberate decision, not a default. **Recommended: Option B** (your own fork, pinned by tag),
falling back to A if you'd rather carry no external fork. Switch to the trait-only, fork-free
path once GRDB's upstream traits land.

The crypto dependency itself is fixed regardless of A/B/C: the official Zetetic
`sqlcipher/SQLCipher.swift` SPM package (a signed, Universal `SQLCipher.xcframework`, codec +
CommonCrypto + FTS5), resolved at 4.16.0 in the spike. `binaryTarget` pins a checksum, so
upgrades are deliberate.

## Decision-independent implementation (ready once A/B/C is chosen)

1. **Package.swift / GRDB:** apply the chosen fork strategy (A/B/C). The fork keeps the `GRDB`
   product name, so the `CopyNestCore` target's `.product(name: "GRDB", package:)` reference is
   unchanged. Bump `swift-tools-version` to 6.1 (the fork is tools-6.1). Verify `project.yml` /
   XcodeGen carries the `SQLCipher.xcframework` rpath into the signed `.app` (nested-code signing
   under your Developer ID at archive time is standard for a bundled, already-Zetetic-signed
   framework). No new entitlement (the existing `keychain-access-groups` covers the key fetch;
   CommonCrypto is in-process; links only Security.framework).
2. **`ClipStore.prepareDatabase` (the no-op seam at `ClipStore.swift:17`):** set the raw 256-bit
   `MasterKeyStore` key with `PRAGMA key = "x'<64 hex>'"` (raw-key form, NOT a passphrase — skips
   PBKDF2, no per-open KDF cost). The vendored `Database+SQLCipher.swift` also vends
   `db.usePassphrase(_:)`/`db.cipherVersion`; prefer the raw `PRAGMA key` for the raw key bytes.
   The shared `dbQueue` (passed to `HistoryQuery(dbQueue:crypto:)`) means ONE key call covers all
   readers/writers. Add a `validateSQLCipher()` guard so a mis-linked system-SQLite build fails
   loudly instead of silently storing cleartext.
3. **`SearchIndex` (in-memory FTS5):** unchanged. SQLCipher leaves keyless DBs as ordinary
   SQLite, and the in-memory index is never on disk. FTS5 is retained in the SQLCipher binary
   (spike confirmed `SearchIndexTests` pass).
4. **Migration (one-time, the real net-new work):** SQLCipher can't open the existing plaintext
   `clipboard.sqlite` with a key set. On first launch post-upgrade, detect a plaintext DB (the
   `SQLite format 3` header is present / `PRAGMA cipher_version` path fails), then `ATTACH` a new
   keyed DB and `SELECT sqlcipher_export('encrypted')` to copy schema+data, swap files atomically,
   and securely remove the plaintext original. (Alternative, since the only secret bytes are
   already AES-GCM payloads: export rows via the existing GRDB migrator into a fresh keyed DB.)
   Gate it so a fresh install just creates the keyed DB. Test: a plaintext fixture migrates and
   the post-migration file fails the canary/header scan.
5. **License bundling (GPL compliance):** SQLCipher CE is BSD-3-Clause (FSF-listed
   GPL-compatible). Add `Resources/sqlcipher-license.txt` (the Zetetic copyright notice) and an
   `Acknowledgement` entry, mirroring the ui-11 GRDB/KeyboardShortcuts bundling.

## Security analysis

- This is the strongest at-rest improvement in the project: it covers everything the
  app-layer `CryptoBox` can't (the schema, indexes, the dedupe HMAC column, PII/PrimaryType
  labels, timestamps, source-app strings). After it, an exfiltrated `clipboard.sqlite` is
  opaque without the Keychain key.
- The key is the same device-only `MasterKeyStore` key; it never leaves the device. `PRAGMA
  key` runs in-process via CommonCrypto.
- Fail-closed: the `validateSQLCipher()` guard must abort if the build somehow links a codec-less
  SQLite, so the app never silently writes cleartext believing it's encrypted.

## Risks / unknowns

- **Fork maintenance burden** (until upstream traits land) — the main ongoing cost; mitigated by
  the binaryTarget checksum pin and infrequent GRDB security bumps.
- **Migration correctness** — the one place data can be lost; needs the plaintext-fixture test +
  an atomic file swap (write keyed DB beside the old, fsync, rename, then secure-delete).
  Note (fix-07): `sqlcipher_export` copies rows in rowid order and may renumber rowids;
  `app_log`'s newest-pick tiebreaks on rowid (timestamp stays primary), and copy-in-order
  preserves relative order, so this is safe — keep it that way if the migration changes shape.
- **Signed `.app` rpath** for the bundled XCFramework under Hardened Runtime — verify at archive,
  not just `swift build`.

## Done when (split)

- **CI-verifiable:** `PRAGMA key` set from the Keychain key in `prepareDatabase`; a ciphertext
  test (canary/header absent on disk, wrong-key fails, right-key reads); the plaintext→keyed
  migration test; the SQLCipher license bundled + shown in Acknowledgements; 0-warning build;
  suite green.
- **Manual (the acceptance test):** copy `clipboard.sqlite` off-device and confirm it's
  unreadable without the key (no metadata, no hashes), under App Sandbox + Hardened Runtime on
  Apple Silicon and Intel (Tahoe).

---
*Generated: 2026-06-14*
*Based: docs/plan/feature-10-sqlcipher.md; a throwaway-worktree feasibility spike that proved SQLCipher under GRDB 7 + SPM with a 3-part ciphertext test (official sqlcipher/SQLCipher.swift 4.16.0 XCFramework, raw-key PRAGMA, CommonCrypto, Universal, FTS5 retained, BSD-3-Clause license); code at HEAD: Sources/CopyNestCore/Storage/ClipStore.swift (the no-op prepareDatabase seam + commented PRAGMA key), HistoryQuery.swift + SearchIndex.swift (shared/in-memory queues), Package.swift (groue/GRDB.swift 7.0.0); format model: feature-07/ui-11 detailed plans*
*Prompt: Capture the proven SQLCipher feasibility spike as a build-ready, decision-gated feature-10 plan: the 3-part ciphertext proof, the A/B/C fork-strategy decision (recommend B, your own fork) as the one gate, and the decision-independent implementation (Package.swift fork wiring, raw-key PRAGMA in prepareDatabase, in-memory SearchIndex unaffected, the one-time plaintext→keyed migration via sqlcipher_export, SQLCipher BSD license bundling), security, risks, and the CI-vs-manual done-criteria.*
