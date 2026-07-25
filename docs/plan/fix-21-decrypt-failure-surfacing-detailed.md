# Fix 21 · Decrypt-failure surfacing: detailed plan

**Track:** Fix  **Order:** 51  **Status:** Done (2026-07-25; implemented as specified plus review folds: loadOrCreateReporting made a protocol requirement, nil-sink ledger guard; re-review SHIP)  **Depends on:** fix-20 (key store), feature-15 (notice engine), feature-16 (log store)
**Companion to:** `docs/plan/fix-21-decrypt-failure-surfacing.md` (audit findings F5, F6; done-criteria)

Every decrypt failure in the read path is silent today, and the one launch-time
line that could reveal a Secure Enclave downgrade actively lies about it. This
plan makes each failure visible without changing behavior: read paths stay
fail-soft, a bad row never crashes the panel, no row is deleted or repaired, and
every new signal carries metadata only (ids, classes, counts, keyIDs; never
plaintext, never ciphertext). Sections: the failure taxonomy and where
classification lives (A), the signal shape and debounce (B), the notice kinds
and the two inherited fix-20 surfacing debts (C), the release-vs-DEBUG gate for
the SE-fallback notice (D), what a `key_id` mismatch means and how the row
renders (E), scope fences (F), the ordered implementation list (G), and the
red-first test list (H).

## Current state (verified at HEAD 2d7421f, 2026-07-25)

Both audit findings hold; several of the light plan's citations have drifted or
changed shape since fix-20 landed. Verified against the code:

- **F5 confirmed, sites moved.** The light plan cites
  `HistoryQuery.swift:257-258, 521-522`. The swallows now live at:
  `pasteRequest` (`:300`, `guard let data = try? crypto.open(...) else { continue }`),
  `previewText` (`:515`, degrades to `""`), `fullText` (`:538`, `?? ""`),
  `decryptPayloadData` (`:549` `try?` fetch, `:564` `try? crypto.open`),
  `decryptBestImagePayload` (`:597`, `:604-606`), and `indexableEntries`
  (`:454-456`, rows with no decryptable text are skipped). All fail-soft, all
  silent. One refinement to F5's wording: a broken row is not literally
  "quietly missing" from the panel; `recent()` still returns it with
  `preview == ""`, so it renders as a blank row indistinguishable from empty
  text. It IS missing from search (`indexableEntries` skips it), from paste
  (`pasteRequest` returns nil, the paste silently no-ops), and from the detail
  body.
- **`key_id` written, never read.** Schema `ClipStore.swift:49`
  (`items.key_id`, NOT NULL), written once at `insertRow`
  (`ClipStore.swift:169`, from `item.encryption.keyID`). No SELECT anywhere
  reads it back. `SealedPayload.keyID` is populated from `crypto.keyID` at
  read time (`HistoryQuery.swift:299, 563`), a placeholder, and
  `CryptoBox.open` ignores the field entirely. The light plan's
  `ClipStore.swift:131` citation has drifted.
- **F6 changed shape, for the worse.** The light plan cites an info log line at
  `SecureEnclaveMasterKeyStore.swift:64-68` plus `AppDelegate.swift:169`.
  Post-fix-20 the store's software-fallback arm
  (`SecureEnclaveMasterKeyStore.swift:86-88`) logs NOTHING, and the
  AppDelegate line moved to `:234-236` where it is now actively wrong: it logs
  `keyStore is SecureEnclaveMasterKeyStore ? "Master key unwrapped (Secure
  Enclave)" : "... (software)"`, i.e. the FACTORY's selection, not what
  `loadOrCreate()` actually did. A release launch whose SE store degraded to
  `legacy.loadOrCreate()` inside the catch still logs "Master key unwrapped
  (Secure Enclave)". Not one quiet line, as the light plan assumed, but an
  affirmatively misleading one. C3/D fix this at the source.
- **Empirical CryptoKit error shapes** (probe compiled and run this session,
  macOS host, CryptoKit AES.GCM):
  - wrong key, tampered ciphertext, tampered tag, wrong AAD, and
    right-length garbage ALL throw `CryptoKitError.authenticationFailure`.
    GCM cannot distinguish wrong-key from tamper; the `key_id` read-back is
    the only separator we have.
  - a truncated or empty nonce throws `CryptoKitError.incorrectParameterSize`
    at `AES.GCM.Nonce(data:)`; a wrong-length tag throws the same at
    `AES.GCM.SealedBox(nonce:ciphertext:tag:)`. Both fire inside
    `CryptoBox.open` (`CryptoBox.swift:42-43`) before any AES work.
  - `SealedBox(combined:)` is NOT CopyNest's storage shape (the `payloads`
    table stores separate `ciphertext`/`nonce`/`tag` columns), so the
    "truncated combined blob" case from the plan brief maps to per-field
    length corruption, covered above.
  - empty ciphertext with a valid tag is legal GCM (empty plaintext seals and
    opens fine); it is not a corruption signal.
- **`CryptoBoxError` is dead code.** `CryptoBox.swift:48-51`
  (`keyNotInitialized`, `decryptionFailed`) has zero references in `Sources/`
  or `Tests/`. A leftover; A removes it rather than building on it.
- **Inherited fix-20 debts confirmed.** (1) The DP migration failure arms
  (`KeychainItemEngine.swift:136-149`) are silent; no logging call exists in
  the engine or factory (matches `docs/findings.md` 2026-07-25, "Deferred").
  (2) `failIfTombstoned` (`KeychainItemEngine.swift:109`) and `create()`'s
  legacy-arm guard (`:164`) synthesize `errSecMissingEntitlement` as the
  thrown status; the fix-20 reviewer asked for a dedicated tombstone error
  case. Both are owned here; C3 and F take them.
- **Notice engine facts the C decision leans on.**
  `NoticeKind.isSuppressible` derives from `severity == .advisory`
  (`UserNotice.swift:48`), `NoticeDecision.shouldPresent` keys on
  `isSuppressible` (`NoticeDecision.swift:16-18`), `NoticeCenter.suppress`
  guards on `kind.isSuppressible` (`NoticeCenter.swift:111`), and `post()`'s
  count-coalescing special-cases exactly one kind, `.oversizedImageSkipped`
  (`NoticeCenter.swift:78`). The suppressibility pins in
  `NoticeDecisionTests` are per-kind assertions, not a blanket
  "every advisory is suppressible" loop, so C's per-kind override adds pins
  rather than fighting existing ones.

**Stale premises in the light plan (ledger):**

1. `HistoryQuery.swift:257-258, 521-522` -> the swallow sites listed above.
2. `ClipStore.swift:131` -> `key_id` schema at `:49`, write at `:169`.
3. `SecureEnclaveMasterKeyStore.swift:64-68` / `AppDelegate.swift:169` -> the
   store's fallback arm is now log-free and the AppDelegate line (`:234-236`)
   reports the factory's type, which is wrong on the fallback path. The fix is
   therefore not "promote an info line to a notice" but "create a truthful
   provenance signal that does not exist today".
4. `CryptoBox.swift:41-45` for `open()` is still current; the light plan's
   silence on `CryptoBoxError` hid that the type is dead weight.

## A. Failure taxonomy and where classification lives

### Decisions

1. **Three failure classes plus one log-only anomaly**, in a new
   `Sources/CopyNestCore/Security/DecryptFailure.swift`:

   ```swift
   public enum DecryptFailureClass: String, Sendable, Equatable {
       case keyMismatch      // open failed AND row key_id != crypto.keyID
       case authFailure      // open failed (authenticationFailure), key_id matches
       case corruptPayload   // structurally invalid: nonce/tag length, any non-auth throw
   }
   ```

   Classification rule, driven by the empirical shapes above: run the open;
   on `CryptoKitError.authenticationFailure`, the row's stored `key_id`
   decides `keyMismatch` (differs) vs `authFailure` (matches: tamper or
   bit-rot of ciphertext/tag, indistinguishable inside GCM, and exactly what
   the AAD bought detection of); any other thrown error (the
   `incorrectParameterSize` family from `Nonce`/`SealedBox` init, or anything
   unexpected) is `corruptPayload`. The anomaly: open SUCCEEDS while the
   row's `key_id` differs from `crypto.keyID`. That is a lying metadata
   column, not a failure; it surfaces as a log-only event
   (`staleKeyIDMetadata`), never a notice, never a row flag.
2. **Compare-then-open-anyway: the `key_id` read-back never gates the
   decrypt.** The comparison only refines the class AFTER a failure. Skipping
   the open on mismatch would turn a corrupt-but-recoverable metadata column
   into data loss, the opposite of this fix's direction; the change is
   visibility, not behavior.
3. **Placement: a new type; `HistoryQuery` composes; `CryptoBox` stays
   dumb.** `CryptoBox.open` keeps throwing raw CryptoKit errors (it is the
   shared seal/open primitive and has no row context). The pure
   `DecryptFailureClass.classify(error:rowKeyID:activeKeyID:)` plus the
   event/summary/ledger types live in `DecryptFailure.swift`
   (Foundation-only, UI-free, headless-testable, the same posture as
   `PIITagging`/`ScreenRecordingDetector`). `HistoryQuery` is the composer:
   it has the row's `key_id`, the db handle, and the pass boundaries. The
   dead `CryptoBoxError` enum is removed.
4. **`key_id` joins the item SELECTs.** `recent()`, `fullPreview`,
   `pasteRequest`, `imagePayload`, and `indexableEntries` add `key_id` to
   their existing `items` fetch (metadata column, no extra query) and pass it
   down into the decrypt helpers. `SealedPayload.keyID` is then populated
   with the ROW's keyID instead of the `crypto.keyID` placeholder, making the
   struct truthful; `open()` still ignores it.
5. **The mask gate ordering is untouched.** `shouldMaskPreview` still runs
   before any ciphertext SELECT on every preview path; a masked row never
   decrypts, so it can never emit a decrypt-failure event from preview, and
   this fix adds no new decrypt path and no mask bypass. The event itself
   carries no content, so even the paths that do decrypt secrets
   (`pasteRequest`, `revealContentBypassingMask`) emit only metadata.

### Rationale

- The taxonomy is exactly what the primitives can truthfully distinguish, no
  finer. Inventing a "tampered" class separate from "corrupt tag byte" would
  claim knowledge GCM does not provide; collapsing mismatch into auth failure
  would waste the one distinguishing signal the schema already stores.
- A new type rather than growing `CryptoBox`: classification needs the stored
  `key_id`, which only the storage layer has; teaching `CryptoBox` about rows
  would invert the layering. A new type rather than inlining in
  `HistoryQuery`: the ledger and classifier need direct unit tests without a
  database.

## B. Signal shape and debounce

### Decisions

1. **"Once per occurrence" = once per `(itemID, class)` pair per app
   session.** The debounce store is an in-memory `DecryptFailureLedger`
   value (a `Set` of pairs plus a `record(_:) -> [new events]` filter) owned
   by the `HistoryQuery` actor. Not persisted: no schema or settings churn,
   nothing to migrate, and a persisted "already complained" mute for a
   security signal is the wrong direction. Consequences, stated precisely: a
   persistent broken row re-notifies once per app restart (deliberate: it is
   still broken, and a fresh session's attention is the point); a row whose
   class CHANGES (say mismatch, then corrupt after further damage) notifies
   again once for the new pair.
2. **Count per pass, surface once per pass.** Every content-reading query
   (`recent`, `indexableEntries` as multi-row passes; `fullPreview`,
   `pasteRequest`, `imagePayload`, `revealContentBypassingMask` as
   single-row passes) collects events through the shared choke points
   (`decryptPayloadData` plus `pasteRequest`'s inline open loop). At pass
   end the ledger filters to never-seen pairs; if the filtered set is
   non-empty, exactly ONE summary is delivered; if empty, total silence, so
   the capture-driven reload loop (`HistoryPanelViewModel.reload` on every
   change tick) costs nothing after the first surfacing.
3. **The sink is data-out, mirroring `CaptureCoordinator.onSkip`.**
   `HistoryQuery` gains a settable `onDecryptFailures: @Sendable
   (DecryptFailureSummary) -> Void` (an actor method `setFailureSink(_:)`;
   bootstrap constructs `historyQuery` before `noticeCenter`, so
   constructor injection does not fit the existing wiring order). The
   storage layer imports neither the log store nor the notice center.
4. **Exact metadata a summary, log line, and notice may carry.**
   `DecryptFailureSummary`: total new-row count, per-class counts, up to 5
   `itemID`s (plus the total when truncated), and for the mismatch class the
   distinct stored keyIDs seen alongside the active `crypto.keyID` (keyIDs
   are non-secret metadata, the same class as the fix-20 tombstone
   disclosure). The log line (`appLog.error("security", ...)`) renders only
   those fields. The notice carries the COUNT alone; ids and keyIDs stay in
   the log. Never: plaintext, ciphertext, previews, UTI-with-content
   pairings beyond the UTI string, or content lengths.
5. **AppDelegate wiring**: the sink hops to the main actor and does two
   things, in feature-16's standard shape: one `appLog.error` line and one
   `noticeCenter.post(.decryptFailure(count:))`. If the user suppressed the
   advisory kind, `post` drops it (existing `shouldPresent` gate) but the
   log line still fires; the audit trail is not muteable.

### Rationale

- Keying on `(itemID, class)` rather than per-row-forever or per-pass:
  per-pass alone would re-notify on every reload tick (spam); per-row-forever
  persisted would let one launch's "Don't show again" hide a growing corruption
  problem across months. Per-session is the middle that stays honest and
  stateless.
- One summary per pass, not one notice per row: a store with 40 broken rows
  (a restored database, E) must produce one "40 items" signal, not 40 cards.
  This is the light plan's "N items could not be decrypted" made precise.

## C. Notice kinds, and the two inherited fix-20 debts

### Decisions

1. **`decryptFailure`: advisory, suppressible, count-coalescing.** New
   `NoticeKind.decryptFailure` + `UserNotice.Detail.decryptFailure` (no
   associated data; the coalescing `count` rides `UserNotice.count`).
   Severity `.advisory`; `isSuppressible` true. Actions, per feature-15's
   actions-as-data: `[Don't show again (.suppressAdvisory, destructive),
   Later (.cancel)]`, the `settingsReset` shape; there is no affirmative
   remedy to offer because repair/re-key flows are fenced out (F). Title and
   message name the count only ("3 items can't be read" / "Some history items
   could not be decrypted. They may have been saved under a different
   encryption key."). Rationale for suppressible: it is informational, muting
   it hides no capability the user turned on (the ui-12 permission-kind
   rationale does not apply), and the unmuteable log line keeps the audit
   trail. `NoticeCenter.post`'s count-coalescing condition extends from the
   single `.oversizedImageSkipped` literal to a `kind.coalescesCount`
   property that is true for exactly `{oversizedImageSkipped,
   decryptFailure}`; `oversizedTextSkipped`'s current non-coalescing
   behavior is deliberately left as-is (changing it is not this plan's call).
2. **`secureEnclaveFallback`: advisory severity, NON-suppressible via a
   per-kind override.** This is the light plan's hard question, answered:
   neither a plain suppressible advisory nor a permission kind, but a
   one-line engine change. `NoticeKind.isSuppressible` becomes a per-kind
   table instead of a pure severity derivation:

   ```swift
   public var isSuppressible: Bool {
       severity == .advisory && self != .secureEnclaveFallback
   }
   ```

   Why this is the right shape inside feature-15's design: everything
   downstream already keys on `isSuppressible`, not on severity.
   `NoticeCenter.suppress` refuses the kind (`NoticeCenter.swift:111`),
   `NoticeDecision.shouldPresent` presents it even if its raw value somehow
   leaked into `suppressedNotices` (`NoticeDecision.swift:17`), and no
   surface ever draws "Don't show again" because the kind's `actions` list
   simply omits `.suppressAdvisory`; the no-mute guarantee falls out of the
   data with no view edit, exactly as ui-18 promised for new kinds. The
   ui-12 invariant strengthens from "a permission kind can never enter
   `suppressedNotices`" to "a non-`isSuppressible` kind can never enter
   `suppressedNotices`"; the release-blocker guard is the same line of code.
   Why not `.permission`: the light plan reserves permission kinds, and
   correctly so; permission means "an action of yours can restore a
   capability" and drives badge precedence. A signing defect has no user
   action, and it must not outrank a real permission notice on the badge, so
   severity stays `.advisory`. Why not plain-suppressible: a standing,
   silent downgrade of the at-rest key protection is exactly the kind of
   thing "Don't show again" should not be able to bury forever.
   Lifecycle: posted at most once per launch from bootstrap; snooze and
   dismiss work normally (per-occurrence, per-session); because notice
   entries are in-memory, a persisting downgrade re-posts on the next
   launch. Bounded nagging, protective direction. Actions: `[Later]` only
   plus the universal close chrome (the `storeWrite` precedent for
   "no affirmative remedy"). The feature-15 pin
   `NoticeDecisionTests.testSuppressibilityMatchesSeverity` keeps its
   existing per-kind assertions and gains the new kind's `false` row; its
   name is updated to match the table it now pins. Both new kinds append
   LAST in `NoticeKind` (the D1 raw-value stability discipline).
3. **DP-migration-failure surfacing (inherited debt 1): log line only, no
   notice, via a key-store reporting seam.** The fix-20 plan promised one
   metadata-only log line on the DP-add failure path and deferred it here.
   Decision: `.info` level, category `"security"`, carrying the coordinate
   ROLE ("raw"/"wrapped") and the OSStatus only; no notice, because
   `-34018` on the DP add is the EXPECTED steady state of every unsigned
   run (`make run`, `swift test`) and self-heals by lazy retry on the next
   signed launch; a notice would be alarm-fatigue spam in the dev loop and
   cry wolf in the field. The seam, mirroring how `CaptureCoordinator`
   surfaces skips as data rather than logging from Core:
   `KeychainItemEngine` gains an optional `onEvent: ((KeyStoreEvent) ->
   Void)?` field (default nil; the engine still imports no logger), the
   stores collect events, and `MasterKeyStoring` gains

   ```swift
   struct MasterKeyLoadReport {
       let key: SymmetricKey
       let keyID: UUID
       let provenance: KeyProvenance   // .secureEnclave / .software / .softwareFallback(OSStatus)
       let events: [KeyStoreEvent]     // e.g. .dpMigrationDeferred(role:status:)
   }
   func loadOrCreateReporting() throws -> MasterKeyLoadReport
   ```

   with a protocol-extension default that wraps the existing
   `loadOrCreate()` (provenance derived from the concrete type, empty
   events), the same shape as fix-17's `settingsStore.loadReporting()`
   precedent. The existing `loadOrCreate()` and its ~1200-test surface stay
   untouched; only `AppDelegate.bootstrap()` switches to the reporting
   call.
4. **Provenance fixes the lying log line.** `AppDelegate.swift:234-236`'s
   type-check line is replaced by one line rendered from
   `report.provenance`: "(Secure Enclave)", "(software)", or "(software
   fallback from Secure Enclave, status -34018)". `SecureEnclaveMasterKeyStore`
   sets `.softwareFallback(status)` in the catch arm that routes to
   `legacy.loadOrCreate()` (`SecureEnclaveMasterKeyStore.swift:86-88`); the
   fallback-recognition predicate itself is untouched.
5. **Tombstone error case (inherited debt 2): in scope.** See F for the
   justification; mechanically: `KeychainEngineError` gains `.tombstoned`,
   thrown by `failIfTombstoned()` (`KeychainItemEngine.swift:109`) and by
   `create()`'s legacy-arm guard (`:164`) instead of the synthesized
   `errSecMissingEntitlement`; both stores map it
   (`KeyError.migratedElsewhere` / `SecureEnclaveWrapError.migratedElsewhere`,
   names green's call) so the `bootstrap()` fail-loud path can present
   "your history was moved to protected storage by a signed install; run
   the signed app" instead of a fake entitlement OSStatus. The
   `isSoftwareFallbackError` predicate does not match the new case (it
   matches wrap-layer statuses only, and a tombstone block must stay
   fail-loud, never a fallback mint).

## D. The release-vs-DEBUG gate for the SE-fallback notice

### Decision

`#if DEBUG` at the single wiring site in `AppDelegate.bootstrap()`: when
`report.provenance` is `.softwareFallback`, a release build posts the
non-suppressible `secureEnclaveFallback` advisory; a DEBUG build does not
post. The provenance LOG line (C4) fires in both configurations, and the
`decryptFailure` advisory (B) also fires in both. No runtime signing check.

### Rationale

- **This direction is release-louder, so the no-debug-weakening rule is
  satisfied, not bent.** The CLAUDE.md §6 rule forbids DEBUG-gated paths that
  weaken a security guarantee with any release code path able to enable the
  weakening. Here release has strictly MORE surfacing than DEBUG, the notice
  cannot be muted (C2), is not settings-gated, and no release path can turn
  it off; the DEBUG arm silences only a notice about a condition that is the
  unconditional steady state of every unsigned dev run (the permanent SE key
  always returns `-34018` under `swift test` / `make run`). Posting it there
  would put a permanent red card in every dev session and train everyone to
  ignore it, which is itself a security cost.
- **`#if DEBUG` beats a runtime signing check.** The scenario the notice
  exists for is a mis-signed RELEASE build, and that is exactly what
  `-34018`-in-a-release-binary detects; a runtime "am I properly signed"
  probe would duplicate the same evidence with more machinery. Compile-time
  exclusion also means the quiet arm does not exist in the shipped binary at
  all, which is stronger than any runtime conditional.
- `swift test` stays quiet with no test-environment sniffing (it is a DEBUG
  build), and the fallback ARM is still fully unit-tested in DEBUG through
  the wiring seam (H test 12 pins the provenance; H test 14 pins the
  post-decision as a pure function of provenance + build flag, injected).

## E. `key_id` mismatch semantics and row rendering

### What a mismatch means after fix-20

fix-20 made every in-app path keyID-preserving: migrations byte-preserve key
material and keyID, creation converges cross-process via duplicate-refetch,
`rotate()` no longer exists, corrupt items and tombstoned coordinates fail
loud before a `CryptoBox` is ever constructed. So a mismatch observed at read
time cannot be produced by any current code path; a legitimate one means one
of: (a) damage already done in the pre-fix-20 era (the finding-1 orphaning
scenarios: rows sealed under a blip key that later launches destroyed), (b) a
foreign or restored database (Time Machine restore from another era,
`clipboard.sqlite` copied between machines, a wiped login Keychain), or (c) a
future re-key feature's bugs. In every arm the plaintext is unrecoverable by
this install today; recovery/re-key flows are explicitly fenced out (F), so
the row's job is to be visible, explainable, and deletable by hand.

### Decisions

1. **Mismatch rows render as an inline "unreadable" state: listed, never
   masked, never absent.** Absent is exactly the F5 silent-loss defect this
   plan exists to close, and it would also break "the panel shows what the
   store holds" (the row still has honest metadata: type, source, age,
   formats). Masked is wrong twice: bullets assert "this is a secret", which
   a plain text row is not, and the masked UI affords reveal, which cannot
   work. `docs/ui-design.md` currently specifies no such state (verified:
   §6's row states cover normal, masked, recording-masked; expired rows are
   query-hidden), so it gains one, and the docs step updates §6.1.
2. **Mechanics, minimal and testable.** `HistoryRow` gains
   `unreadable: Bool` (set by `recent()` when the row's preview-path decrypt
   failed with any `DecryptFailureClass`; secret rows never reach a preview
   decrypt, so they can never be flagged from this path). The pure
   `maskedDisplay`/`RowDisplayText` seam gains an `.unreadable` case
   rendered as a neutral caption ("Can't read this item"), so the decision
   stays unit-tested like the mask table and every surface that reuses the
   shim inherits it. Row affordances stay as they are: paste already no-ops
   (nil `PasteRequest`), delete and pin keep working (metadata operations).
3. **The detail pane stays degraded (empty body) in this fix.** Accepted
   residual: the selected unreadable row shows its metadata and formats with
   an empty body while the row caption carries the explanation. A dedicated
   detail-pane treatment is UI polish that can ride any later UI plan;
   wiring it here would grow the diff for no security value.
4. **The `key_id` column itself is not repaired, rewritten, or trusted
   blindly.** The `staleKeyIDMetadata` anomaly (A1) is the only handling a
   lying column gets: one log-only event. No write path touches `key_id`
   outside insert, unchanged.

## F. Scope fences

**In scope, beyond the obvious:** the tombstone error-shape refactor (C5).
Justification for pulling it in: the fix-20 ledger row explicitly defers it
here ("Deferred to fix-21 (owns surfacing): ... dedicated tombstone error
case instead of synthesized -34018"); a synthesized OSStatus is a lying error,
the same disease fix-20's section D cured for `errSecSuccess`, and fix-21 is
the surfacing owner, so a truthful error shape is squarely this plan's
business. The churn is bounded: two throw sites, two mapping enums, the
handful of tests that pin the synthesized status flip to the new case.

**Out of scope (fix-21 does NOT touch):**

- No re-key, recovery, repair, or export flows for unreadable rows
  (design.md §6.4's re-key stays planned/unbuilt; it needs the two-phase
  API fix-20 described).
- No row deletion or auto-purge of broken rows: they are the user's data and
  the evidence; deletion stays a manual row-menu action.
- No fix-22 items (LIKE escaping, os_log UTI lists, watcher read ordering,
  popover exclusion timing), no SQLCipher (feature-10), no Touch-ID unwrap
  gating (feature-05), no async detect APIs (feature-07b).
- No persisted debounce state, no new settings, no Settings UI.
- No change to capture, sealing, AAD, HMAC, the mask gates, or any store
  write path except the `key_id` SELECT additions.
- No `MasterKeyStoring.loadOrCreate()` signature change (the reporting call
  is additive with a defaulted protocol extension).

**Accepted residuals:**

- The `try?` around the payload-row FETCH in `decryptPayloadData` (`:549`)
  stays fail-soft and uncounted: a GRDB read error is a database fault, not
  a decrypt failure, and folding it into this taxonomy would misname it.
  Parked for fix-22 triage.
- `ClipStore`'s write-side uses of `HistoryQuery.decryptPreviewText`
  (`reclassifyAsCredential` char-count backfill, `attachOCRText` gate) stay
  un-instrumented; a failure there degrades to a nil backfill, benign and
  out of the read-path story.
- The blank detail pane for unreadable rows (E3).
- Per-session debounce re-notifies each launch (B1, deliberate).
- The unsigned dev loop logs a DP-migration-deferred info line every launch
  on a migrated-elsewhere machine; that is the truthful state.

**Signed-app manual pass (extends the feature-11/fix-20 checklist):** the
true-SE arm (provenance logs "Secure Enclave", no fallback notice) is only
provable in the signed sandboxed `.app`; a release-configuration build run
unsigned (`xcodebuild -configuration Release` product launched from the
shell) is the one way to SEE the fallback notice end to end and belongs on
the checklist as the positive arm.

## G. Ordered implementation list

1. **Taxonomy + ledger (pure, red-first):** `DecryptFailure.swift` with the
   class enum, `classify`, event/summary types, and `DecryptFailureLedger`;
   delete dead `CryptoBoxError`. H tests 1-4.
2. **`HistoryQuery` instrumentation:** `key_id` into the item SELECTs,
   truthful `SealedPayload.keyID`, the per-pass collector through
   `decryptPayloadData` + `pasteRequest`'s loop, the ledger, the
   `setFailureSink` seam, `HistoryRow.unreadable`. Behavior of every read
   stays byte-identical (fail-soft nil/""). H tests 5-11, 18-19.
3. **Notice kinds:** `decryptFailure` + `secureEnclaveFallback`, the
   `isSuppressible` per-kind table, `coalescesCount`, actions/title/message,
   raw-value pin updates. H tests 12-13, 15-16.
4. **App wiring, decrypt arm:** sink -> one `appLog.error` + one coalescing
   `post`; the `RowDisplayText.unreadable` case and row caption. H test 17
   (VM-level), plus the H 1/5 end-to-end assertions.
5. **Key-store reporting seam:** `KeyStoreEvent`, engine `onEvent`,
   `MasterKeyLoadReport` + `loadOrCreateReporting()` with defaulted
   extension, provenance from both stores; AppDelegate switches to it,
   truthful provenance line, DP-migration-deferred log line, release-armed
   (`#if DEBUG`-quiet) `secureEnclaveFallback` post. H tests 12-14, 20.
6. **Tombstone error case:** `.tombstoned` + store mappings + bootstrap
   message; flip the synthesized-status pins. H test 21.
7. **Sentinel sweep + docs:** H test 22; update `docs/ui-design.md` §6.1
   (unreadable row state), `docs/design.md` §6.2 implementation-status
   paragraph (decrypt-failure surfacing + provenance), CLAUDE.md §6 key
   bullet (one sentence on failure surfacing), component docs
   (`storage-arch`, `security-arch`, `notifications-arch`, `logging-arch`
   cross-links), the PROGRESS.md ledger row with the stale premises above,
   `graphify update .`.

Steps 1-6 each follow the copynest-tdd red-green loop with their H tests
written first; steps 3 and 5-6 are security-sensitive and get their own
focused commits.

## H. Test-first list (the red step)

Determinism rule: every decrypt fixture is built by sealing literal plaintext
through a real `CryptoBox` under fixed keys/keyIDs, then corrupting specific
stored bytes; no test depends on timing, hardware, or the host keychain. The
key-store tests ride the existing fix-20 fake client.

Taxonomy + ledger (pure), new `DecryptFailureClassifierTests.swift`:

1. `testAuthFailureWithForeignKeyIDClassifiesKeyMismatch` - seal under key A
   / keyID A, open under key B with row key_id A: class `.keyMismatch`.
   SECURITY PIN: the F5 headline, a mismatch is named, not swallowed.
2. `testAuthFailureWithMatchingKeyIDClassifiesAuthFailure` - tampered
   ciphertext byte, same key/keyID: class `.authFailure` (the AAD/tamper
   visibility F5 demanded).
3. `testStructurallyInvalidBlobClassifiesCorruptPayload` - truncated nonce
   and short tag fixtures both land `.corruptPayload`
   (`incorrectParameterSize` shapes from the empirical probe).
4. `testLedgerReportsEachRowClassPairOnce` - record twice, second filter
   empty; a changed class for the same row reports once more.

`HistoryQuery` instrumentation, extending the storage suites:

5. `testMismatchRowRendersFailSoftAndSignalsExactlyOnce` - a row sealed
   under a foreign key: `recent()` returns it (`unreadable == true`,
   `preview == ""`), no throw, and the sink receives exactly one summary
   with count 1 / class keyMismatch across two consecutive passes.
   SECURITY PIN: fail-soft + one signal, the core contract.
6. `testTamperedCiphertextSignalsAuthFailureClass` - end to end through
   `recent()` after flipping a stored ciphertext byte.
7. `testCleanStoreStaysCompletelySilent` - no events, no summary, sink
   never called, `unreadable == false` everywhere.
8. `testDebounceAcrossReloadsOnSameQueryInstance` - pass 1 signals, passes
   2..n silent, including via `fullPreview`/`pasteRequest` touching the
   same broken row.
9. `testFreshQueryInstanceReNotifiesAfterRestart` - a new `HistoryQuery`
   over the same db signals once again (documents the per-session ledger,
   B1).
10. `testKeyIDComparisonNeverGatesTheDecrypt` - row with a LYING key_id but
    working key material: content still returns, `unreadable == false`, and
    the log-only `staleKeyIDMetadata` anomaly is emitted. SECURITY PIN:
    visibility never becomes data loss.
11. `testMaskedRowNeverDecryptsAndNeverFlagsUnreadable` - a credential row
    sealed under a foreign key: preview path emits NO event (mask gate
    still precedes any ciphertext read) and the row is masked, not
    unreadable. SECURITY PIN: no new decrypt path, the fix-02/gate ordering
    holds.

Notice kinds, extending `NoticeDecisionTests` / `NoticeCenterTests`:

12. `testSecureEnclaveFallbackIsAdvisoryButNotSuppressible` - severity
    `.advisory`, `isSuppressible == false`, `suppress()` writes nothing and
    removes nothing, `shouldPresent` true even with the raw value seeded
    into the muted set, and `actions` contains no `.suppressAdvisory`.
    SECURITY PIN: the ui-12 invariant extended; a standing downgrade cannot
    be muted.
13. `testDecryptFailureAdvisoryCoalescesCountAndSuppresses` - two posts
    merge counts; suppression works; permission badge still outranks the
    new kinds; raw-value stability pin gains both new cases appended last.
14. `testFallbackNoticeDecisionIsReleaseArmedOnly` - the post-decision as a
    pure function of (provenance, isDebugBuild): posts only for
    (`.softwareFallback`, false); the DEBUG arm logs but never posts.
15. `testDecryptFailureNoticeCarriesCountOnlyNeverIDs` - title/message/
    actions contain the count and no UUID, keyID, or content. SECURITY PIN
    (metadata-only notice, CLAUDE.md §6).
16. `testSuppressedDecryptFailureStillLogs` - kind muted: `post` drops it,
    the wiring's log line still fires.

Panel rendering, `HistoryPanelViewModelTests` / display-shim tests:

17. `testUnreadableRowDisplaysCaptionNotMaskAndNotBlank` -
    `RowDisplayText.unreadable` renders the caption; a masked row still
    renders bullets; a normal empty-text row stays blank (no false
    "unreadable").

Search-index interplay:

18. `testIndexableEntriesSkipsBrokenRowAndCountsIt` - the broken row
    contributes no index entry (no ghost) and one event.
19. `testPasteRequestOnBrokenRowReturnsNilAndCounts` - paste stays a
    no-op; the event's UTI field carries the UTI string only.

Key-store reporting seam, extending the fix-20 suites:

20. `testSEFallbackArmReportsSoftwareFallbackProvenance` - scripted
    `-34018` on the wrap: `loadOrCreateReporting()` returns the legacy key
    with `.softwareFallback(errSecMissingEntitlement)`; the steady-state SE
    arm reports `.secureEnclave`; the software store reports `.software`.
    SECURITY PIN: kills the lying "(Secure Enclave)" log line's premise.
    Companion assertion: the DP-add-failure arm emits
    `.dpMigrationDeferred(role:status:)` with role + status only, and a
    clean steady-state resolve emits no event.
21. `testTombstoneBlockThrowsDedicatedCaseNotSynthesizedStatus` - the
    tombstoned resolve/create arms throw the new case, mapped per store;
    `errSecMissingEntitlement` no longer appears as a synthesized status
    (the real `-34018` wrap-status paths are untouched); the existing
    fail-loud pins hold unchanged.

The §6 sentinel sweep:

22. `testNoContentLeaksAcrossTheEntireSignalPath` - seed rows whose
    plaintext is a sentinel string; force all three failure classes plus
    the anomaly; capture every log message, notice title/message/action
    title, summary, and event rendered anywhere in the new path; assert the
    sentinel, the ciphertext bytes, and the base64 of either never appear.
    SECURITY PIN (the `MasterKeySecretSweepTests` pattern applied to this
    fix's surface).

## Security analysis

- **F5 (silent decrypt loss):** A+B give every failure a named class and
  exactly one metadata-only signal; E makes the broken row visible in place
  instead of blank-or-missing; tests 1-2, 5-7 pin the classes and the
  fail-soft contract, and test 10 pins that surfacing can never become
  gating.
- **F6 (invisible SE downgrade):** C4/D replace a misleading type-check log
  with provenance truth in both configs and a non-suppressible,
  release-armed notice; tests 12, 14, 20.
- **The inherited fix-20 debts** are discharged where the ledger assigned
  them: the DP-migration log line (C3, test 20) and the truthful tombstone
  error (C5, test 21).
- **No new content exposure:** the mask gates and their ordering are
  untouched (test 11); every new value type is metadata-only by
  construction, and the sweep (test 22) checks the whole path, not just the
  notice.
- **No new behavior risk:** read paths return exactly what they returned
  before on every input; the only behavioral deltas are additive (a row
  flag, log lines, notices).

## Done when

- Key mismatch, tamper, and corruption each produce a visible metadata-only
  signal exactly once per `(row, class)` per session; clean stores are
  silent; a broken row lists as unreadable and never crashes or gates the
  panel.
- The provenance line is truthful on all three arms; a release-configured
  fallback posts the non-suppressible advisory; DEBUG/`swift test` stay
  quiet on the notice while logging provenance.
- The DP-migration-deferred log line and the dedicated tombstone error case
  exist; no synthesized `errSecMissingEntitlement` remains.
- All of H green; `swift build` + `swift test` green; the G step-7 docs and
  ledger notes landed, including the stale-premise list.

---
*Generated: 2026-07-25 00:00:00*
*Based: docs/plan/fix-21-decrypt-failure-surfacing.md; code at HEAD on dev (2d7421f): Sources/CopyNestCore/Storage/HistoryQuery.swift, Storage/ClipStore.swift, Security/CryptoBox.swift, Security/SecureEnclaveMasterKeyStore.swift, Security/MasterKeyStore.swift, Security/MasterKeyStoreFactory.swift, Security/KeychainItemEngine.swift, Notifications/UserNotice.swift, Notifications/NoticeCenter.swift, Notifications/NoticeDecision.swift, Logging/AppLog.swift, Models/ClipItem.swift, Sources/CopyNestApp/AppDelegate.swift (bootstrap), Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift, Tests/CopyNestCoreTests/NoticeDecisionTests.swift; an empirical CryptoKit AES.GCM error-shape probe run this session; docs/findings.md (fix-20 entries incl. the deferred items), docs/plan/fix-20-master-key-store-hardening-detailed.md (format model + boundary), docs/components/security-arch.md, storage-arch.md, notifications-arch.md, docs/design.md §6.2-6.5, docs/ui-design.md §6*
*Prompt: Detail fix-21 (decrypt-failure surfacing) for the plan loop: verify F5/F6 and the fix-20-inherited items against HEAD, empirically probe the CryptoKit error shapes, then decide the failure taxonomy and classification seam, the per-pass debounced signal shape, the notice kinds (including the non-suppressible-advisory engine question and the DP-migration log line seam), the release-vs-DEBUG gate, key_id mismatch semantics and row rendering, and the scope fences; produce the ordered implementation list and the numbered red-first test list with SECURITY PIN markers, flagging stale light-plan premises for the ledger.*
