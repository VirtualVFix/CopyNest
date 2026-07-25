# Implementation progress ledger

Orchestrator-maintained record of the plan loop from `docs/prompts/prompts.md`.
One plan at a time, in dependency order, on `dev`. Each plan: detail → implement →
test → review → fix → (UI review) → summarize → commit.

Verification bar: `swift build` and `swift test` green before a plan is marked done.

## Execution order

Derived from `README.md` (both tracks) and `feature-implementation.md` §12,
honoring every cross-track dependency.

| # | Plan | Track | Depends on | Status |
|---|---|---|---|---|
| 1 | feature-01 Decrypted row preview | F | none | done |
| 2 | feature-02 Global hotkey + LaunchAgent | F | none | done |
| 2.5 | infra-01 Settings persistence (inserted) | I | none | done |
| 3 | ui-01 View settings foundation | U | none | done* |
| 3.5 | infra-02 Panel paste wiring (inserted) | I | none | done |
| 4 | ui-02 Quick numbers | U | none | done* |
| 4.5 | infra-03 Build tooling / Makefile entry point (user-requested) | I | none | done |
| 5 | ui-04 Row density + type indicator | U | U1 | done |
| 6 | ui-03 Inline actions + paste-on-select | U | U1 | done |
| 7 | ui-06 Quick-strip mode | U | U1 | done* |
| 7.6 | fix-01 Panel show / hotkey / paste / capture (inserted) | X | U6, I2 | implemented* |
| 7.7 | fix-02 TTL enforcement / recording mask / doc sync (inserted) | X | none | implemented* |
| 7.8 | fix-03 Expired-row UX in open panel + purge logging (inserted) | X | 7.7 | done |
| 8 | ui-05 Preview pane + Space peek | U | U1, F1 | done* |
| 9 | feature-03 FTS5 search | F | F1 | done |
| 10 | feature-09 OCR image text | F | F3 | done |
| 11 | feature-04 Masked-while-recording | F | none | done* |
| 12 | feature-05 Lock, Touch ID & panic | F | none | done* |
| 13 | ui-07 Row action context menu | U | none | done* |
| 14 | feature-06 Paste transform engine | F | none | done |
| 15 | ui-08 Menu-bar icon + rich popover | U | none | done* |
| 16 | ui-09 Settings sidebar nav | U | U1 | done* |
| 17 | ui-10 Update notes | U | U8 | done* |
| 18 | ui-11 Custom About + Acknowledgements | U | U8, U10 | done* |
| 19 | feature-07 macOS detect APIs (accessBehavior core) | F | none | done* |
| 20 | feature-08 NaturalLanguage PII tagging (tag-only) | F | none | done* |
| 21 | feature-10 SQLCipher whole-DB encryption | F | fork-strategy decision | blocked |
| 22 | feature-11 Secure Enclave key wrap | F | none | done* |
| 23 | feature-12 CloudKit E2EE sync | F | provisioning | blocked |
| 24 | feature-13 iOS companion | F | F12 | blocked |
| 25 | ui-12 User notifications (+ clipboard image capture toggle & capture fix) | U | U8 | done* |
| 25.1 | extra-01 Image preview + thumbnails (cache, async decode) | U/F | U5, U8 | done† |
| 25.2 | extra-02 File-name persistence + UTI→extension map | F | none | done† |
| 25.3 | extra-03 Relative-age display (live boundary refresh) | U | none | done† |
| 25.4 | extra-04 Folder-access grant verification + notice lifecycle | F | U12 | done† |
| 26 | ui-13 Permissions settings (consolidated grant/revoke section) | U | U1, U9, U12 | done* |
| 27 | ui-14 Capture-animation by category (per-PrimaryType icon-pulse toggles) | U | U1, U8 | done* |
| 28 | ui-15 Defer first-launch permission prompts (start dormant, notify instead of prompting) | U | U12, U13 | done* |
| 29 | feature-14 Move to Secure (reclassify a clip as a secret, in place) | F | none (relates F8) | done |
| 30 | ui-16 Screenshot auto-capture toggle in the popover | U | U8 | done* |
| 31 | ui-17 Inline Move to Secure shield + Secrets-filter follow | U | U3, U7, F14 | done* |
| 32 | feature-15 Generic notice engine (actions as data) | F | none (rebuilds ui-12 core) | done |
| 33 | feature-16 Notice + app log store | F | F15 | done |
| 34 | ui-18 Notice rendering across surfaces (click→popover no auto-dismiss, truncation, Later-clears-badge vs ✕-removes-from-list) | U | F15, U8 | done* |
| 35 | ui-19 Settings ▸ Logs section (metadata-only audit view) | U | F16, U9 | todo (fix-27, 2026-07-23: this row wrongly said done*; ui-19 was never started, the plan file's Planned is right) |
| 36 | fix-04 Launch perms / screen-capture grant / reentrancy (+ capture/PII/thumbnail bugs) | X | ui-15, ui-13, ui-16, F15/F16 | done (8acef59) |
| 37 | fix-05 Menu-bar + Settings UI corrections (sidebar width, Logs search, master capture toggle, switch style, quick buttons, Never Capture) | X | fix-04, U8/U16, U9, U19, U7 | done (fad1a5f) |
| 38 | fix-06 Notice resolution on a disable action (Logs pill updates) | X | fix-04, F15, F16, U19 | done (d2e4694) |
| 39 | fix-07 Deterministic LogStore ordering (rowid tiebreak) | X | fix-06, F16, U19 | done (2026-07-23; U19 dep satisfied in substance: the Logs surface fix-07 touches shipped with the fix-04/05/06 batch; the unbuilt ui-19 audit-view spec was not needed. Rowid tiebreak per the plan's recommendation: LogEntry fetch-only rowid Int64? (never encoded, decodes nil, Mirror pin extended), recent()/purge() share a newestFirstOrder constant "timestamp DESC, rowid DESC", buildTimeline/newestEntry share one isOlder comparator (rowid when both present, id fallback, timestamp primary). Same-timestamp action-then-resolved now always pills Resolved, forced by crafted-UUID collisions with 0% pass odds under the old code. 974→985 tests; review SHIP, 2 comment NITs folded; sqlcipher_export rowid-renumber assumption noted in the feature-10 detailed plan. No live pass needed: the collision is not manufacturable live, headless pins cover it) |
| 39.5 | fix-09 Secrets reveal/protect UX (mask glyph, shared slot, auth keeps panel open, single reveal, keep expiry) | X | F5, F14, U17 | done (1c05479 + follow-ups af1c460: focus-follow on eye press, paste hide-before-keystroke; live pass confirmed 2026-07-05; `makeKey()` not needed; 827 tests) |
| 40 | fix-10 Popover lock & auth gating (recent clips) | X | U8, F5 | done* (PopoverLockPolicy, LIMIT 0 locked feed, locked placeholder, pasteClip fail-closed, VM lock seeding, probeNow recording mask; review added delivery-time lock recompute + settings-toggle re-feed; 828 tests; live pass: 3 popover checks) |
| 40.5 | feature-17 Secret mask options (default 16, real-size toggle, partial styles, hide-all default) | F | fix-09, fix-10, F1, F5 | done* (user request 2026-07-05, prompts.md items 6-9; revised same day to stored-metadata fragments per owner: v5 mask_head/mask_tail, no display decrypt, popover/strip parity, recording constant 16, cap = previewCharBudget; review F1-F4 fixed; 935 tests; live pass: Settings ▸ Secret display, partial styles across panel/strip/popover, count line hidden under recording/lock) |
| 40.6 | fix-24 Lock button toggles to Unlock when locked (routes to the panel auth flow) | X | fix-10, F5 | done* (LockControlSpec pure seam, .openHistory route; review all-clean; 830 tests; live pass: button flips and lands on auth) |
| 41 | fix-11 Plaintext memory hygiene on hide/close | X | fix-10, feature-17 | done* (2026-07-05; hide wipes transient content via shared wipeTransientContent, lock is a strict superset, recording clears + refuses reveals, popover gated on visibility; review 1 BLOCKER + 3 MAJOR fixed, re-review SHIP + 1 MINOR folded (isPanelHidden gate via markNeverOpened); 959 tests; user live pass pending. Scope note: feature-17's revision deleted the VM fragment map, so no fragment-map audit remains; still covers the capture-side transient `text` (now also feeds storedFragments), reclassify's transient decrypt, revealedContent, detail bodies, search needle, thumbnails; at-rest fragment columns belong to feature-10/SQLCipher) |
| 42 | fix-12 Pasteboard accessBehavior .default mapping | X | F7, U15 | done* (2026-07-05; .default now maps to new .systemDefault proceed case, no coordinator branch, deny-before-read invariant reconfirmed, ui-15 edge trigger resolves the stuck notice; review SHIP; 962 tests. USER-PENDING: fill the live 15.4+ accessBehavior matrix in the plan; code is correct regardless) |
| 43 | fix-13 Capture single-read snapshot (TOCTOU) + marker set | X | none | done* (2026-07-05; read-once locals + changeCount recheck discards a mid-handle mutation as .staleRead, classified bytes == stored bytes, self-write race closed via poller beginSelfWrite/endSelfWrite counter + PasteCoordinator.onBeforePasteboardWrite; native .transient marker does not exist at target so CLAUDE.md §6 corrected, docs-only; review SHIP + 3 hardenings folded; 978 tests) |
| 43.1 | fix-25 Remove the real-size disclosure (size stays metadata only; owner decision 2026-07-22) | X | none | done* (2026-07-22; light plan was concrete, no -detailed file. showRealSecretSize removed end to end: settings field 33→32 with stale-key decode pinned, count line + detail caption + popover/AppDelegate plumbing + Settings toggle gone, masked render always constant 16 minus fragment width, previewCharBudget private again. charCount stays stored/read (renderFragments guard) and remains an unused-but-pinned param on secretMaskSpec: the independence seam, mutation-verified. 978→966 tests (24 real-size cases retired, pins + full-blob decode + changeMessages never-mentions + detail-shim constant added). Review SHIP; follow-up in findings.md: byteSize metadata is an exact length proxy for masked rows (<1 KB renders exact bytes), owner call needed. Docs synced incl. ui-design §8.2 sample-math corrections + feature-17 withdrawal amendment. Live pass pending: machine was locked during the run) |
| 43.2 | fix-26 Fragment purge reconciliation at launch | X | fix-25 (order) | done (2026-07-22; light plan concrete, no -detailed file. clearMaskFragments returns Int (@discardableResult, db.changesCount); new SecretMaskPolicy.reconcileStoredFragmentsAtLaunch → LaunchFragmentSweepOutcome, Bool-only so a count structurally can't reach a log; AppDelegate bootstrap fires it in an idempotent Task with distinct "at launch" log strings, silent on the every-launch no-op. Sweep proven decrypt-free (wrong-key sweep + ciphertext byte-identity) and head-only/tail-only OR-arm coverage added after a real gap was found. 974 tests; review SHIP. Deferred hardening (reviewer MINOR, out of plan scope): re-fire the reconcile from update(settings:)'s purgeFailed branch as an immediate in-session retry; candidate for fix-22 triage, needs owner ok) |
| 43.3 | fix-27 Ledger and plan-doc corrections (docs only) | X | fix-25 (docs) | done (2026-07-23; docs-only, orchestrator-executed: ui-19 table row back to todo, ui-01/02/06 done* caveats restored in both tables, stale fix-14 in-progress dropped, README ui-12→Done*/feature-13→Blocked, TODO logs item split (storage done, ui-19 UI not), feature-17 Decision 5 amended: style value IS logged as config metadata, fragments/counts stay unloggable. All three sources verified in agreement; plan-file headers were already correct) |
| 44 | fix-14 Deny-list source attribution (org.nspasteboard.source) | X | fix-13 | done (2026-07-23; light plan concrete, no -detailed file. PasteboardSnapshotting.declaredSource() reads org.nspasteboard.source ONLY on proceed paths, strictly after the .ask defer (orchestrator decision: preserves ui-15's no-read-under-ask; the value read is metadata by convention but still a pasteboard read); deny is a true OR (frontmost arm early, declared arm before any content read, .deniedSource skip logs app: nil so an innocent frontmost is never blamed); attribution prefers a non-empty declared source (whitespace-normalized to nil), declared != frontmost stores declared id + nil name, stored log line says "an app". TOCTOU note: the declared read is a live second read but sits inside the fix-13 changeCount-recheck window; the only un-rechecked exit stores nothing. 985→996 tests incl. zero-content-read deny, .ask/.deny never read declared, attribution matrix, case-parity pin, concealed-wins determinism, log-line sweep. Review FIX-FIRST → all 4 findings folded → ship. Residual limits in findings.md: no-declared-source background copies still misattribute (inherent), deny matching is case-sensitive on both arms (owner call). No UI surface, no live pass needed) |
| 45 | fix-15 Pause semantics (resume backlog + folder watch) | X | fix-13 | done (2026-07-23; light plan concrete, no -detailed file. Pause is now a real consent boundary on both capture paths. Poller: setPaused(_:) keeps the loop alive but suspends ticking (never advances lastChangeCount) and re-syncs the baseline on unpause; start() also re-syncs before spawning, mirroring launch. Watcher: setPaused(_:) gates handleEvent, resume re-baselines lastSeen from a fresh listing, and ingest re-checks isPaused after awaitStableSize (the single recheck point; fix-22's disable-race item should reuse it, not add a second). Item 7 ("pause can't be resumed") root cause found and fixed: togglePause's two unstructured stop/start Tasks could reorder so resume's start() no-op'd and the late stop() killed the loop; AppDelegate now issues one Task awaiting poller.setPaused then watcher.setPaused, reading the live paused state inside the Task body. Review MAJOR folded red-then-green: listImages returns Set<String>? (nil = listing threw, [] = empty) + a needsRebaseline flag, so a failed resume listing keeps the old lastSeen and the first successful listing becomes the baseline; failure direction is always drop, never replay (chmod-000 pin test). 996→1011 tests; targeted re-review SHIP, reviewer ran the suite itself. No new UI; live pause/resume check batched with the pending fix-25 pass) |
| 46 | fix-16 Dedupe correctness (bump, framing, expired rows) | X | fix-13 | done (2026-07-24; Fable-detailed plan at fix-16-dedupe-bump-correctness-detailed.md. Dedupe is bump-based: ClipStoring.insertOrBump(_:now:) → InsertOutcome replaced insert/recentHash/touchLastSeen; one transaction: live twin (pinned OR unexpired, >= now boundary) bumps metadata only (last_seen_at, expires_at, mask columns; payload ciphertext byte-identity pinned), expired-unpinned twin purged with its id forwarded to SearchIndex.remove BEFORE the new index add, else plain INSERT; OR REPLACE gone, a UNIQUE conflict throws loudly via .storeWriteFailed with error type only. Fingerprint v2: CaptureCoordinator.fingerprintInput frames the MAC input (copynest.fp.v2 domain tag + be64 length-prefixed uti||payload pairs, UTIs now included); v1 digests never match = one-time dedupe amnesty, no plaintext recompute ever. Recency: captured_at stays the immutable first-copy fact, last_seen_at is the sort/eviction key (recent() pinned DESC + last_seen_at DESC, eviction last_seen_at ASC, v6 index-only migration; row age in panel/strip shows last-seen, detail pane keeps first-capture). Decided semantics pinned by tests: re-copy overwrites a per-row custom TTL and refreshes mask columns per current style (owner can veto later; findings.md). S1 ledger fold: a bump never escalates a previewable row's classification, fix-18 must decide. 1011→1045 tests; review SHIP, S1+3 nits folded, C3 (RelativeAgeText capturedAt: label rename) left as follow-up. New component docs storage-arch.md + capture-arch.md. Live check of the age display batched with the pending fix-25 pass) |
| 47 | fix-17 TTL and settings decode resilience | X | none | done (2026-07-24; light plan concrete, no -detailed file. Settings decode is per-field tolerant: AppSettings.init(from:) decodes all 32 fields independently via decodeOrDefault against a decoder.userInfo SettingsFallbackBox; two corruption tiers (unparseable blob → .default + wholeBlob report; parseable blob with bad fields keeps every clean sibling, bad field named). SettingsFallbackReport carries FIELD NAMES ONLY (fix-26 structurally-can't-leak shape, sentinel-sweep pinned); SettingsStore.loadReporting() with load() delegating; AppDelegate bootstrap maps a security-relevant report via pure SettingsResetNotice.mapping to ONE suppressible NoticeKind.settingsReset advisory + metadata-only log lines, nothing on clean/cosmetic loads. categoryTTLs: missing keys backfilled silently from the default map (absence can never mean keep-forever; default-map-covers-allCases recurrence pin), corrupt values AND malformed-pair truncation both reported (the truncation silence was the review MAJOR, folded red-then-green), unknown keys skipped, duplicate last-wins. suppressedNotices sanitized at decode (never-suppressible kinds dropped + reported; unknown raws kept). Capture credential TTL reads categoryTTLs[.credential] (.forever honored, 60s only for a genuinely absent entry; agrees with the fix-16 bump refresh, test-pinned). Explicit CodingKeys (compiler quirk; wire format unchanged, round-trip pinned). 1045→1094 tests; review FIX-FIRST → MAJOR + 2 MINORs (watchedFolders security prefix, allCases pin) folded → re-review SHIP, reviewer ran the suite. findings.md: Move-to-Secure keeps its original expires_at per fix-09 decided semantics (the plan's parity premise was stale; owner call whether it should adopt the credential TTL); menuRecentItemCount as a security-set candidate is an owner call. No UI surface; nothing for the live pass) |
| 48 | fix-18 Alphabet-aware entropy detection (hex secrets) | X | none | done (2026-07-24; light plan concrete, no -detailed file; orchestrator picked the explicit-rule shape over per-alphabet thresholds. New hexSecretMatch at the entropy stage: trimmed single-case hex-only, >= 32 chars, not digits-only (Unicode-numeric guard), no internal whitespace → dedicated .hexSecret label (isCredentialShape true; named for the rule that fired, not a false entropy claim) with rule .shortTTL; the flat 4.0 entropy rule untouched. Precedence: FormatMatcher wins except the one proven collision - IBAN as the SOLE format hit on a candidate the hex rule also matches yields .hexSecret (uppercase 32-34 hex with a letter-letter-digit-digit prefix, ~5.5% of that band; real hex-only IBANs top out ~24 chars; 22-char DE IBAN regression guard). The reviewer verified by enumeration: all 13 FormatMatcher patterns (no other can claim a hex-only candidate) and every Unicode scalar (44 isHexDigit chars, none caseless, so no both-cases-guard bypass) - false-negative-free. Accepted FPs pinned: 40-hex git SHA, un-dashed 32-hex UUID, all-same-char, fullwidth hex letters. E2E capture pin: 64-hex → .credential, mask fragments, not indexed, credential TTL; the OCR sidecar drop now covers hex runs in screenshots (doc noted). fix-16 S1 decided: accept-and-document, no escalate-on-bump (rows stored between fix-16 and fix-18 keep .text on re-copy; narrow window; proposed in fix-22's new proposed-candidates section, owner decides). 1094→1108 tests; review SHIP, 5 doc minors folded. New component doc classifier-arch.md. No UI surface; nothing for the live pass) |
| 49 | fix-19 Oversized non-image sibling policy | X | fix-13 | done (2026-07-24; light plan concrete, no -detailed file; orchestrator picked a dedicated text advisory over reusing the image kind (reuse would produce a lying "image" message). Uniform sibling policy: an oversized non-image representation accumulates into oversizedNonImageTypes and the loop continues (mirroring the image path), so a capture stores every representation that fits and skips only when NOTHING fits. Empty-refs arms run .oversizedImage → .unreadableImage → .oversizedText → .empty, deliberate and pinned: the unreadable-image FAILURE (action-needed, never suppressible) outranks the muteable text advisory. New NoticeKind.oversizedTextSkipped: advisory, suppressible, Detail.oversizedText(limitBytes:sourceApp:) metadata only; actions Raise limit + Don't show again (deliberately no Disable capture - no text toggle exists); exactly one advisory per capture, image kind preferred when an image rep was in play; AppDelegate maps the skip via postOversizedTextNotice() keyed off maxInlineTextBytes (cap, never real size); D3 changeCount recheck stays ahead of the advisory (pinned). Coverage divergence pinned intentional: image-disabled gate drops a whole mixed image+text clip incl. fitting text (type-only no-read gate, fix-13 D2; findings.md, surgical keep-the-text would need its own plan). 1108→1125 tests (red+green then +12 coverage: arm ordering, at-cap/one-over sibling boundary, D3 priority, exact oversized-type forwarding, suppression/decision/actions/log arms). Simplify: no edits, diff already clean. Docs: capture-arch, notifications-arch, design.md §0.5/§5.2 (removed stale overflow-blob-store claim)/§5.4, ui-design §16 mockup, feature-impl, CLAUDE.md ui-12 bullet (now 7 kinds), findings x2. Review: security clean end to end, 1 MEDIUM folded - Raise limit was a dead end (no maxInlineTextBytes control existed anywhere in UI); added Settings > Capture "Maximum text size" picker (2/4/8/16 MB, 4 MB default on-list, same binding path as the image picker; no view-model seam, untestable like its sibling) + fix-25 drift fix in the old image mockup (real "14.2 MB" → cap-only). openSettings(to:) deep-link parked in fix-22 proposed candidates. Re-review SHIP, reviewer ran the suite. Live-UI check batched: text-cap picker + text advisory card) |
| 50 | fix-20 Master key store hardening | X | F11 | done (2026-07-25; Fable-detailed plan at fix-20-master-key-store-hardening-detailed.md, decisions A-F. New keychain seam: KeychainItemClient.swift (value types + protocol + SystemKeychainItemClient, the ONLY file with SecItem/kSecUseDataProtectionKeychain) and KeychainItemEngine.swift (KeyItemCorruption, dual-domain engine, KeychainGuard); both stores engine-based. Factory selects from COMMITTED state before the probe (wrapped or raw or corrupt or tombstone present → SE store, presence-check error routes to SE + fails loud, never mints; only genuinely-both-absent consults the probe; detailing corrected the light plan's raw-only→software cell, which would have made the feature-11 migration unreachable). Creation is add-only with errSecDuplicateItem → one re-fetch returning the winner, loser discarded unsealed; rotate() REMOVED from the protocol (re-key needs a future two-phase re-encrypting API). DP keychain: dual-domain read DP-authoritative, lazy migration add → read-back byte-verify (value + keyID) → legacy delete LAST, failure deletes nothing; legacy tombstone <service>.dpMigrated (keyID string only) on migration AND direct-DP create, with presence-gated repair on the DP-present arm. corruptItem(KeyItemCorruption) fails loud, never treated as absent, field-shape names only; the lying keychainFailure(errSecSuccess) is gone. Finding-3 hazard fixed FIRST in red: the suite can no longer touch the production keychain item (guard fires where a real client meets production coordinates; make(isAvailable:) deleted). Review found the headline hole EMPIRICALLY (ad-hoc-signed probe binary): unsigned DP reads return -25300 notFound, not -34018, so the original tombstone guard was dead code and make run after migration would mint + orphan; folded red-first: tombstone consulted on ANY non-present DP answer at all four doors (factory/resolve/peek/create-fallback), tombstone .error fails loud, post-commit unwrap failure fails loud instead of forking keys (test flipped). 1125→1211 tests incl. fallback matrix per-arm, migration failure injection per step, race corners, guard truth table, §6 sentinel sweep. Re-review SHIP, reviewer re-ran suite + release build. Deferred to fix-21 (owns surfacing): migration-failure log line; dedicated tombstone error case instead of synthesized -34018. Residuals in findings.md: unsigned runs stay on file keychain; guard runtime trap live only under xcodebuild test (compile-time layer covers swift test); tombstone discloses keyID metadata. New component doc security-arch.md. No UI surface; SE+DP composite and real securityd DP acceptance stay on the signed-app manual checklist, feature-11 rule) |
| 51 | fix-21 Decrypt-failure surfacing | X | fix-20, F15 | done (2026-07-25; Fable-detailed plan at fix-21-decrypt-failure-surfacing-detailed.md, decisions A-F. Decrypt failures now surface while reads stay fail-soft (visibility not behavior): Security/DecryptFailure.swift classify (authenticationFailure + foreign key_id → keyMismatch; matching or NULL key_id → authFailure, never over-claims; structural → corruptPayload), per-session (itemID, class) ledger (restart re-notifies deliberately), one DecryptFailureSummary per query pass via HistoryQuery.setFailureSink; while the sink is nil nothing enters the ledger, so pre-wiring failures re-collect (review MEDIUM fold). key_id joined into every content SELECT incl. reveal; broken rows render inline unreadable (listed, never masked, never silently absent) and are excluded from indexing; valid payload + lying key_id = log-only staleKeyIDMetadata anomaly. Notices: decryptFailure (advisory, suppressible, count-coalescing via new coalescesCount; notice payload count-only; suppressed still logs) and secureEnclaveFallback (advisory severity but isSuppressible == false via the new per-kind override, the first unmutable advisory; fix-17 decode sanitize drops it generically; not a permission kind). Truthful key provenance: loadOrCreateReporting is a protocol REQUIREMENT - review CRITICAL: as an extension method the existential statically dispatched to the default, production kept logging "(Secure Enclave)" on software-fallback launches and the release notice could never post; proven by a compiled dispatch probe, folded red-first with an existential-path regression test + parity provenance asserts. Release-armed notice decision is the pure secureEnclaveFallbackNoticeShouldPost with #if DEBUG only at the single AppDelegate site; appLog line carries counts + itemIDs (max 5) + mismatch keyIDs (log channel per plan B4), the notice stays count-only. fix-20 hand-offs closed: dpMigrationDeferred(role:status) events via the engine onEvent seam; failIfTombstoned throws the dedicated migratedElsewhere case (fail-loud, not fallback-eligible, LocalizedError truthful remedy). SE loadOrCreate delegates to loadOrCreateReporting (simplify collapse, parity drift-catchers on both stores). Simplify also found and fully reverted a real Swift/GRDB segfault from a generic dbQueue.read wrapper (findings.md). 1211→1260 tests incl. sentinel sweeps proving summary/notice/provenance/event strings carry no key material or content. Re-review SHIP, reviewer re-ran suite + release build. Residuals in findings.md: forgeable key_id can downgrade a tamper signal to the mismatch story (SQLCipher/feature-10 is the systemic answer); onEvent fires on status faults only; decryptPreviewText (reclassify/OCR) stays un-instrumented. Live-UI: unreadable row + the two notice cards batched with the pending manual pass) |
| 52 | fix-22 Low-priority hardening grab-bag | X | none | done (2026-07-25; light plan concrete, no -detailed file; scope = the four audit items only, the plan's proposed-candidates section stays unbuilt (owner decides): fix-26 purgeFailed re-fire, escalate-on-bump, SettingsView Sendable warnings, openSettings(to:) deep-link. Item 1: escapeLikeNeedle (backslash first, then %/_) + LIKE ? ESCAPE '\' on both metadata search columns (source_bundle_id, source_app_name); reviewer's codebase-wide grep confirms it is the only LIKE in the project (FTS5 MATCH untouched); wildcard needles can no longer dragnet-probe metadata; whitespace-only needle still means no filter. Item 2: LoggableTypes{count,known} + loggableTypes(_:); both os_log sites (noteSkip/noteFailure) log count + exact-match allowlist names only (PasteboardUTI constants incl. internal ocrText, PasteboardMarker raw values, plus four image-UTI literals CopyNest itself synthesizes: public.jpeg/public.heic/com.compuserve.gif/public.image, a review fold done red-first); third-party UTIs counted, never named; order/duplicate-preserving filter pinned; app-log path already type-free, unchanged. Item 3a: shouldReadBytes(forAttributeSize:maxImageBytes:) + shared attributeSize(atPath:); ingest consults the attribute size BEFORE Data(contentsOf:), over-cap takes the existing advisory path without reading bytes; post-read check kept as the TOCTOU backstop (grow = read once then reject, shrink = one spurious advisory; accepted). Item 3b: the fix-15 single recheck point now also aborts on mid-flight disable via captureEnabledSinceLastUpdate (defaults true, written only by updateSettings, not seeded from the constructor for the directURL test seam; reviewer verified default-true is unreachable in production via the call graph). Level-triggered/last-writer-wins semantics (disable then re-enable mid-flight still ingests, matching the fix-15 pause precedent; a latch would silently drop a legitimately-captured screenshot); pinned + findings.md. Item 4: ScreenCaptureExclusion (CopyNestUI/Security) is the single sharingType choke point (derives from ScreenCapturePolicy; release hard-wired .none via #if DEBUG, pinned in the #else arm); PanelWindow + popover route through it; ScreenCaptureExcludedHostingController.viewWillAppear applies before the window reaches the screen, popoverDidShow kept as backstop; zero sharingType assignments left outside the helper; the one-frame timing is manual-verify in the signed app (worst case equals pre-fix). 1260→1295 tests (red 14 + coverage 20 + fold pin 1). Review SHIP with no security or correctness findings; 3 nits folded (allowlist image literals red-first; env-var-proof popover flip test with save/restore teardown, reviewer re-verified under a polluted env; MenuBarController comment), 1 rejected (DisableFakeStore to TestSupport, pre-existing per-file convention). New doc screen-capture-exclusion-arch.md; storage-arch/capture-arch/design §6.5/feature-impl/ui-design/CLAUDE.md §6 updated; findings x2. Live-UI batched: popover exclusion timing in the signed app) |
| 53 | fix-23 Docs status sync (post-audit) | X | after fix-09..fix-22 (code fixes) | todo |
| 54 | infra-04 JSC watchdog on public API (drop CJSCPrivate) | I | F6 | todo |
| 55 | infra-05 App Store submission prep | I | infra-04 + user inputs | todo (blocked-on-user: team ID, icon, license decision) |

Status values: `todo` / `next` / `in progress` / `done` / `blocked`.
A `*` suffix means code done but a user live UI pass is still pending; a `†` suffix
marks work that landed via a direct commit OUTSIDE the plan loop (no plan file, no
detail→implement→test→review→commit cycle) — see "Work landed outside the plan loop".

`feature-12` and `feature-13` are blocked on external provisioning (a real
`DEVELOPMENT_TEAM` and a CloudKit container). Skipped per the prompt's Loop rule;
revisit if provisioning lands.

`feature-10` (SQLCipher) is blocked on a one-time DEPENDENCY-STRATEGY decision, not
provisioning: its feasibility is PROVEN (a 2026-06-14 spike passed a 3-part ciphertext
test under GRDB 7 + SPM via the official `sqlcipher/SQLCipher.swift` XCFramework), but
shipping it requires forking GRDB (in-tree vendored fork / your own GitHub fork /
a vetted third-party fork). That supply-chain choice for the crypto layer is the user's
to make, so it's skipped per the Loop rule with the full proven recipe captured in
`feature-10-sqlcipher-detailed.md`. Recommended: your own GitHub fork (option B).

## Audit batch (2026-07-04) — fix-09..fix-23, infra-04/05

A six-agent audit (capture path, crypto/keys, storage/retention, UI gating, App
Store readiness, docs consistency) at `dev` 76cc448 produced this batch. All 784
tests were green at audit time; these are design/logic gaps the suite does not
cover. fix-09 pre-existed the batch and is registered here; fix-08 was never
created (numbering gap, kept). Groups in execution order:

1. **Lock/auth regressions** — fix-09 (Touch ID reveal closes the panel; shipped
   feature broken), fix-10 (recent-clips popover ignores lock, `pasteClip` auth
   bypass), fix-11 (plaintext survives hide/close).
2. **Capture integrity** — fix-12 (`.default` access likely kills capture on
   stock 15.4+), fix-13 (TOCTOU single-read snapshot + native transient marker),
   fix-14 (deny-list source attribution), fix-15 (pause semantics).
3. **Storage/retention** — fix-16 (dedupe destroys pinned rows), fix-17
   (TTL backfill, tolerant settings decode, credential TTL honored).
4. **Classifier/payloads** — fix-18 (hex secrets evade entropy), fix-19
   (oversized sibling aborts capture).
5. **Crypto edges** — fix-20 (factory/probe, creation race, test hits production
   Keychain, data-protection keychain), fix-21 (silent decrypt failures).
6. **Hardening + docs** — fix-22 (low hardening grab-bag), fix-23 (docs status
   sync after the code fixes).
7. **App Store (last, per user)** — infra-04 (private JSC symbol out), infra-05
   (entitlements, icon, plist, archive lane; blocked-on-user inputs).

Decisions recorded in the plans (user can veto before implementation): Mac App
Store target (infra-04/05), proceed-on-`.default` pasteboard access (fix-12),
bump-existing-row dedupe (fix-16). Metadata-integrity binding of the plaintext
columns (audit storage finding 5) stays with feature-10 (SQLCipher). The
`docs/prompts/prompts.md` "New issue" notification items (2, 3) are NOT covered
by this batch and still need triage; item 6 ("Lock broken") is expected to be
fix-09/fix-10, item 7 (pause resume) folds into fix-15 triage.

## Issues-fix batch (2026-06-28) — fix-04 / fix-05 / fix-06

The ten "Issues fix details" items in `docs/prompts/prompts.md`. A concurrent **review
agent** implemented nine of them directly in the working tree while these plans were
being written; the work is **uncommitted** (`HEAD` = `c8be4d5`, 22 dirty files,
`swift build` + `swift test` green at **765 tests**). `fix-04`/`fix-05` adopt that
batch — they do NOT re-implement it; they add the missing coverage, run the
`copynest-review-changes` security pass, and commit it in focused commits. `fix-06` is
the only item the agent did not address.

Issue → plan → state:

| # | Issue | Plan | State in working tree |
|---|---|---|---|
| 1 | No permissions at launch | fix-04 | Done — folder-watch now opt-in (`screenshotAutoCaptureEnabled: false`, `watchedFolders: []`), launch never probes `~/Desktop` |
| 2 | Grant screen capture | fix-04 | Done — `ScreenRecordingDetector.requestAccess()` + `requestOrOpenScreenRecording()` + `applicationDidBecomeActive` re-check + "Grant access…" retitle |
| 10 | Reentrant NSTableView warning | fix-04 | Done — deferred reload in `LogsViewModel.dispatch`, `.task` + deferred refresh in `PermissionsTab` |
| (extra) | False "capture failed" on a maintenance throw; PII clip under wrong TTL; secured-image thumbnail eviction | fix-04 | Done — found and fixed in the same pass |
| 3 | Sidebar resizes on Logs | fix-05 | Done — `.navigationSplitViewColumnWidth(190)` (pinned) |
| 5 | Logs search does nothing | fix-05 | Done — search field `minWidth: 170` + `layoutPriority(1)` (was wired, just collapsed) |
| 6 | Menu checkbox disables wrong thing | fix-05 | Done — master toggle: off stops clipboard-image AND folder-watch; on re-enables only the permissionless clipboard path |
| 7 | Checkbox styling | fix-05 | Done — native `.switch`, label leading + switch trailing |
| 8 | Pause/Lock/Settings layout | fix-05 | Done — full-width icon-over-label `quickButton`, per `ux-design.html` #s1 |
| 9 | Never Capture pane empty | fix-05 | Done — empty-state line + "Add app…" (NSOpenPanel) + friendly app names |
| 4 | Notice in Logs never updates | fix-06 | **Done** — grant path resolves (fix-04); fix-06 makes the disable actions emit `.resolved` so the Logs pill reads Resolved. (Residual rare ordering gap → fix-07.) |

**Resolved spec open questions** (the prompt flagged two):
- *Item 6 — which toggle?* The popover switch bound to `screenshotAutoCaptureEnabled`
  (folder-watch only). Resolved as a MASTER: off turns off BOTH `captureClipboardImages`
  and `screenshotAutoCaptureEnabled`; on re-enables only `captureClipboardImages` (the
  permissionless path), leaving folder-watch user-controlled in Settings ▸ Capture.
- *Item 8 — which mockup?* `docs/ui/ux-design.html` section `#s1` "Menu bar & menu"
  (`.qbtn { flex:1; flex-direction:column; padding:9px 4px }`).

**Build order:** fix-04 (commits the shared base + security core) → fix-05 (UI batch)
→ fix-06 (the one new behaviour, TDD). One at a time, on `dev`. Commits gated on the
user's go-ahead.

## Per-plan log

Entries appended as plans complete: what changed, key decisions, and anything a
later plan needs to know.

### feature-01 Decrypted row preview — done (2026-06-09)

**What changed.** `HistoryQuery.recent(...)` now fills `HistoryRow.preview` with a
short decrypted snippet instead of `""`. New `private static` helpers in
`Sources/CopyNestCore/Storage/HistoryQuery.swift`: `shouldMaskPreview(...)` (the
skip gate) and `previewText(...)` (fetch + decrypt + normalize). Detail in
`feature-01-decrypted-row-preview-detailed.md`. Tests:
`Tests/CopyNestCoreTests/HistoryQueryPreviewTests.swift` (12 cases). Suite 36 → 48,
all green. No source change beyond `HistoryQuery.swift`; no UI change needed
(`HistoryRowView` already renders `row.preview` and masks credentials).

**Key decisions / invariants later plans must respect.**
- **Mask-before-decrypt is the central invariant.** Credential rows still have a
  fully decryptable text payload, so the gate (`primaryType == .credential` OR
  `redacted` OR any `isCredentialShape` label) runs before any SELECT/decrypt.
  Any future code that reads payloads for display must keep this ordering.
- **Preview text is in-memory only.** No cleartext column, no logging of content.
  FTS5 (feature-03) must follow the same rule: index in memory, never persist
  decrypted text.
- **Text UTI is `public.utf8-plain-text`.** Payload `uti` column = the raw
  pasteboard type. The preview reads only the plain-text payload; rtf/html/image
  payloads are never opened for preview (locked in by `testMultiUtiItemPreviewsOnlyPlainText`).
- **AAD on decrypt = `Data(id.uuidString.utf8) + Data(uti.utf8)`**, must byte-match
  `ClipStore.insert`'s seal AAD.
- **For feature-03 (FTS5):** the decrypt + single-line normalization logic in
  `previewText` is the model for building the in-memory index. Search content
  matching currently happens in the view-model over `preview`; FTS5 replaces it.
- **For feature-08 (NL/PII classifier):** SSN/IBAN/email currently preview as
  plaintext because the classifier tags them `Tag`/visible (`isCredentialShape ==
  false`). Tightening that masking policy is feature-08's call, not a preview bug.
  RESOLVED-PARTIAL (2026-06-14): feature-08 shipped TAG-ONLY (email now tags
  `.personalInfo`; SSN/IBAN stay `.text`), and deliberately did NOT change masking
  policy. Whether to mask SSN/IBAN/email in preview is still open, tracked as
  feature-08b in the gaps section.

**UI review:** deferred to ui-05 (preview pane), the first plan that puts this
preview text on a new visual surface. No new UI here; data-layer behavior is unit-tested.

### feature-02 Global hotkey + LaunchAgent — done (2026-06-09)

**What changed.** The global ⌥⌘V hotkey was already wired (commit cda09d8); the
remaining work was the login item. Added `Sources/CopyNestUI/LoginItem/`:
`LoginItemManaging` (protocol seam over `SMAppService`), `SMAppServiceLoginItemManager`
(concrete, `#if canImport(ServiceManagement)`), and `LoginItemController`
(`reconcile(enabled:)` + `isEnabled`). New `AppSettings.launchAtLogin` (default
**false**, consent-first). General-tab toggle bound to it; Keyboard tab now has a
live `KeyboardShortcuts.Recorder(for: .showHistory)` so ⌥⌘V is rebindable (closes
light-plan step 3). AppDelegate reconciles on settings change. Tests:
`Tests/CopyNestUITests/LoginItemControllerTests.swift` (6) + 2 AppSettings
back-compat cases. Suite 48 → 56, green.

**Bug caught in review (High, fixed before commit).** The first implementation
reconciled `settings.launchAtLogin` at launch in `bootstrap()`. Because settings
don't persist (see gap below), `settings` is always `.default` (launchAtLogin =
false) at launch, so the app would have **unregistered its own login item on the
first login-launch** — defeating the whole feature. Fixed by hydrating the toggle
FROM the OS state at launch (`settings.launchAtLogin = loginItems.isEnabled`)
instead of forcing the default onto the OS. The login-item registration is itself
the durable record of the user's choice; syncing the toggle to `SMAppService.status`
at launch is the correct pattern regardless.

**Key decisions later plans must respect.**
- Adding an `AppSettings` field: append to the memberwise init WITH a default
  value (source-compatible), add to `init(from:)` via `decodeIfPresent ?? fallback`,
  add to `.default`. feature-02 and the back-compat tests lock this pattern in.
- OS-backed state (login item, and later anything in System Settings) should be
  read at launch, not overwritten by an in-memory default.

**Verification.** Unit tests cover the controller logic and settings back-compat.
**Manual acceptance still required** (can't be automated): in a SIGNED .app bundle
(`make project` + Xcode), toggle "Launch at login" on, log out and back in, confirm
CopyNest relaunches; and confirm ⌥⌘V opens the panel while another app is frontmost.
Automated UI review deferred — UI automation can't perform a logout/login, and the
hotkey criterion predates this plan.

### infra-01 Settings persistence (inserted) — done (2026-06-09)

**What changed.** New `Sources/CopyNestCore/Storage/SettingsStore.swift`: JSON-encodes
`AppSettings` to UserDefaults (`save`/`load`), degrades to `.default` on missing or
corrupt data, key suffixed `.v1` for future schema bumps. `AppDelegate` loads at the
top of `bootstrap()` (before poller/coordinator/watcher are built) and saves in
`update(settings:)`. Tests: `Tests/CopyNestCoreTests/SettingsStoreTests.swift` (5).
Suite 56 → 61, green.

**Why inline, not subagents.** Done directly after the 6-hour subagent hang, to keep
momentum and avoid re-triggering it on a small, well-scoped change. Reviewed inline
against the security checklist.

**Decision / context for later plans.**
- No secrets persisted: config + security-scoped bookmarks only. Master key stays in
  Keychain; clip content stays in the encrypted store. Don't add clipboard content or
  keys to `AppSettings`/this store.
- ui-01 and the later view-toggle plans can now rely on settings sticking.
- Side effect: watched folders persist now too (previously lost on relaunch).
- Minor: the bootstrap login-item hydration writes `settings.launchAtLogin` in memory
  without re-saving, so a login item removed externally is reflected in the UI but the
  stored flag updates only on the next user-driven save. Self-correcting; not worth a
  bootstrap write.

### ui-01 View settings foundation — done* (2026-06-09)

`done*` = code done, built, unit-tested, inline-reviewed; live UI screenshot
verification pending (see UI-automation decision below).

**What changed.**
- `AppSettings` gains six view fields + two enums (`RowDensity`, `TypeIndicator`)
  in `Settings.swift`: `previewPaneEnabled` (true), `rowDensity` (.comfortable),
  `typeIndicator` (.chip), `inlineActions` (true), `quickStripMode` (false),
  `pasteOnSelect` (false). Non-breaking field-addition pattern, persisted via infra-01.
- `HistoryPanelViewModel` holds `@Published var settings` + `setSettings(_:)` which
  publishes and propagates via an `onSettingsChange` callback. Non-breaking init
  (new params defaulted).
- `SettingsView`: new **View** tab. `ViewSettingsControls` (shared view) renders the
  six controls and is used verbatim by both the View tab and the panel popover, so
  they can't drift.
- `HistoryPanelView`: a view-options button (slider icon) in the search header opens
  a popover with `ViewSettingsControls`, bound through `setSettings`. Header buttons
  extracted to dodge a Swift type-check timeout.
- `HistoryRowView`: takes `density`, applies it to vertical padding (the proof-of-
  reactivity consumer).
- `AppDelegate`: `openPanel` seeds the VM with `settings` + an `onSettingsChange`
  that routes to `update(settings:)`; `update` pushes `panelVM?.settings` directly
  (no callback loop) so a Settings-window change reflects in an open panel live.
- Tests: 2 VM (`setSettings` propagates; direct assignment doesn't loop) + 2 settings
  (view-field round-trip/back-compat; enum rawValue stability). Suite 61 → 65, green.

**Scope boundary (important for the next UI plans).** ui-01 is the *foundation* plus
ONE visible consumer (`rowDensity` → row padding). The other five controls persist and
sync but have no visible panel effect yet; their behaviors land in their own plans:
preview pane → ui-05, inline actions + paste-on-select → ui-03, full density layouts +
type-indicator color bar → ui-04, quick strip → ui-06. Each reads the field ui-01
already wired. Don't re-add the fields; consume them.

**Sync model later plans rely on.** The panel VM's `settings` is the live source for
the open panel. Edit it from the popover via `setSettings` (publishes + propagates);
push external changes via direct `panelVM?.settings =` assignment (no propagate).

### infra-02 Panel paste wiring (inserted) — done (2026-06-09)

**What changed.** Wired the panel to the shipped paste engine. New
`HistoryQuery.pasteRequest(for:)` decrypts a row's full inline content into a
`PasteRequest` (formats + plainText + `concealed` + source). `PasteCoordinator`
refactored to take that request, with an injectable `NSPasteboard` (testable) and the
nspasteboard.org markers: `ConcealedType` for secrets, `source` for attribution. The
view model gets `pasteSelected(asPlainText:)` and `paste(rowID:asPlainText:)` plus an
`onPaste` callback; `AppDelegate.paste(rowID:asPlainText:)` decrypts via the query,
calls the coordinator, and hides the panel. The panel installs a `PanelWindow`-scoped
local key monitor: ↩ pastes the selected row, ⌥↩ pastes plain text. Tests:
`PasteCoordinatorTests` (5, incl. the concealed-marker proof), `HistoryQueryPasteRequestTests`
(5), 3 VM paste tests. Suite 65 → 78, green.

**Security decisions later plans must respect.**
- **Re-placing a secret stamps `ConcealedType`** so our own poller (and other managers)
  skip it. This is the safeguard that makes pasting a credential safe. Any future paste
  path MUST keep it. The `concealed` flag reuses the preview mask predicate
  (credential / redacted / isCredentialShape), so the two stay consistent.
- Pasting decrypts the row's FULL content (not the preview). In-memory only, never
  logged or persisted.
- **Touch-ID-gated credential paste is deferred to feature-05** (which owns Touch ID).
  Today a credential pastes on ↩ like any row, just marked concealed.
- The local key monitor is the shared mechanism ui-02 extends for ⌘1-9 / bare 1-9; it
  reads Sendable primitives off the NSEvent before hopping to the MainActor.

**UI verification:** the paste path's real proof is pasting into another app (needs the
running signed app + Accessibility). Deferred to the batched live UI pass; unit tests
cover the decrypt, the concealed marker, and the VM contract.

### ui-02 Quick numbers — done* (2026-06-09)

**What changed.** Quick numbers 1-9: `HistoryRowView` draws a slim index badge on the
first nine rows (reserving the slot so icons stay aligned), and the panel's key monitor
(from infra-02) now also handles ⌘1-9 always and bare 1-9 when search is empty, mapping
to `HistoryPanelViewModel.pasteRow(at:)` (bounds-checked). Footer collapsed from two
lines to one and dropped the non-functional ⌘P/⌫ hints (dead `FooterHint` removed).
Tests: 2 VM (`pasteRow(at:)` hits the Nth row; out-of-range no-ops). Suite 78 → 80, green.

**Caveats (the `*`).**
- "Fold the filter into the search header" (plan step 3) is DEFERRED. The category pill
  strip carries live per-category counts; replacing it with a header dropdown is an
  interaction redesign I'd want the UX mock (`docs/ui/ux-design.html` #3) for first. The
  footer collapse gains ~1 row, not the full two the done-criterion names.
- Live UI screenshot pending the batched UI pass.

**For later plans.** The key monitor in `HistoryPanelView.installKeyMonitor` is now the
home for panel keybindings (↩, ⌥↩, ⌘1-9, bare 1-9). ui-07 (⌘.) and any arrow-key nav
extend it there. Quick-number paste reuses infra-02's secure path, so a quick-pasted
credential still gets the ConcealedType marker.

### infra-03 Build tooling / Makefile entry point (user-requested) — done (2026-06-09)

The Makefile is now the single build entry point covering every variant; VS Code
tasks call into it. Targets: `build` / `build-release` / `build-tests` / `test`,
`run` (honors `.env`) / `run-capture` (explicit `--debug-allow-screen-capture`
flag), `app` / `app-release` (Xcode `.app`, signed iff `DEVELOPMENT_TEAM` is set),
`project` / `open` / `clean`, and a self-documenting `help` default.

Developer-only env vars now load from a gitignored `.env` (`-include .env` +
`export`), documented in the committed `env.example`: `COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE`
(the screen-capture opt-in the UI pass used) and `DEVELOPMENT_TEAM` (drives signing
via `$(if ...)`). Vars reach the recipe environment only, never a shipped build.
`.vscode/tasks.json` rewritten so every task runs `make <target>` (keeps the
`$swiftc` problem matcher). Verified: `make build`/`make test` (80) green, `.env`
ignored, `env.example` tracked, signing logic and `.env` export confirmed.

Note: `make xcbuild` kept as an alias for `app` so the `copynest-ui-automation`
skill's references still work.

### ui-04 Row density + type indicator — done (2026-06-09)

**What changed.** The single density→padding knob from ui-01 became three real row
layouts, and the shipped icon chip gained a color-bar alternative. New
`Sources/CopyNestUI/Panel/RowAppearance.swift` holds two extracted, unit-testable
helpers: `RowDensityMetrics.forDensity(_:)` (per-mode padding/font/lineLimit/slot/
single-line flag) and a shared `extension PrimaryType { indicatorColor; iconName }`.
`HistoryRowView` applies the full metrics and branches its leading element on
`typeIndicator`; `HistoryPanelView` threads `settings.typeIndicator` into the row
(mirrors the existing `density:` wiring); `SettingsView` un-disabled the Type
indicator picker. Tests: `Tests/CopyNestUITests/RowAppearanceTests.swift` (11 cases).
Suite 79 → 90 XCTest, green. Detail in `ui-04-row-density-type-indicator-detailed.md`.

**Orchestrator design decisions (locked in).**
- **Bar = bar-only.** In `typeIndicator == .bar` the colored SF Symbol is dropped; a
  3pt full-height `Capsule` in `primaryType.indicatorColor` carries the type signal
  (pin marker kept). `chip` is unchanged. Both branches read the one `indicatorColor`
  accessor, so chip and bar can't drift (the testable invariant).
- **Compact = a true single line.** Overrode the plan's "lineLimit(1) is enough":
  compact renders preview + condensed `source · time` on ONE line (preview holds
  layout priority and truncates first). `comfortable`/`rich` keep the two-line stack.
- **`comfortable` is byte-identical to the old look** (padding 10 / font 13 /
  lineLimit 2). Masked `▓` glyph stays fixed 13pt in every density (security branch
  left static).

**Key decisions later plans must respect.**
- **`PrimaryType.indicatorColor` / `iconName` are now the one per-type appearance
  source** (`Panel/RowAppearance.swift`, `internal`). ui-05 (preview pane), ui-07 (row
  menu), ui-08 (menu-bar) should reuse `indicatorColor` instead of re-deriving a color
  map. It lives in `CopyNestUI` because `Color` is SwiftUI; a non-UI consumer would
  need a core-side abstraction first.
- **The mask gate is shared by both layouts.** `HistoryRowView.content` is embedded in
  both the compact single-line `HStack` and the stacked `VStack`, so the
  `isMasked || redacted || primaryType == .credential → ▓` gate covers every density
  and both indicator modes. Any NEW row layout must keep routing preview through
  `content`, never render `row.preview` directly.
- **No new read/decrypt surface.** `rich` only grows padding/typography/slot; it does
  NOT load image thumbnails (that needs a blob/decrypt path — deferred to ui-05 / a
  future plan). Don't add `NSImage(contentsOf:)`/payload reads to the row.
- `RowDensityMetrics.forDensity(_:)` is the home for per-density numbers; a 4th density
  would extend the switch (guarded by `testMetricsForDensityCoversAllCases`).

**Review:** `copynest-review-changes` → SHIP. Mask gate intact and unbypassed in all
modes; no new read/decrypt/blob/entitlement surface; build + 90 tests green. Two
non-blocking nits left as-is: `testIndicatorColorIsStablePerType` asserts `x == x`
(trivially true, harmless, the real guard is `testKnownTypeColorsMatchSpec`); and the
compact name's `layoutPriority(-1)` is effectively inert under the parent's
`fixedSize` (cosmetic, confirmed a non-issue in the live pass).

**Live UI verification (real screenshots, capture opt-in).** Both done-criteria proven:
- Density re-lays live — compact ~13 single-line rows vs rich ~6 tall larger-type rows
  (`/tmp/cn-compact.png`, `/tmp/cn-comfortable.png`, `/tmp/cn-rich.png`).
- Bar colors match chip colors — link=blue, credential=red, text=gray in both modes
  (`/tmp/cn-bar-link-zoom2.png` vs `/tmp/cn-chip-link-zoom.png`). Purple-code /
  pink-image / indigo-color weren't demonstrable (no such rows in the store); covered
  by the shared code path + unit tests.
- Credential masking confirmed LIVE this pass (the store now has credential rows): ▓
  masked block, never preview, red lock chip / red bar + red TTL. Compact inlined
  metadata is clean (no orphan separator dot).

**Gotchas for the next UI pass.**
- The view-options **popover** picker and the Settings View-tab pop-ups are AX-present
  but flaky to click-drive (windows lose key focus via `hidesOnDeactivate`, and opening
  the popover writes the setting back, clobbering a seeded value). Reliable method:
  **pre-seed `AppSettings` JSON in UserDefaults** under `ai.copynest.settings.v1` in the
  `CopyNestApp` domain, then launch — `bootstrap()` loads it, exercising the real render.
- First launch of a freshly built binary stalls on a non-scriptable Keychain
  SecurityAgent "Always Allow" prompt (the ad-hoc cdhash isn't in the master-key ACL).
  With the login keychain unlocked it goes through on first approval and is remembered.
- Verification left two harmless rows in the real history (a `link` URL, 30-day TTL; an
  expired `credential`, 60-second TTL) — they age out. `cliclick` was installed via
  Homebrew during the pass (not ultimately needed).

### ui-03 Inline actions + paste-on-select — done (2026-06-09)

**What changed.** The selected/hovered row grows a trailing **Paste · Pin · Delete**
cluster (gated on `settings.inlineActions`, default on), and a body click pastes-and-
closes in the paste-on-select corner. `HistoryPanelViewModel` gained `togglePin(rowID:)`,
`delete(rowID:)`, `pasteRow(id:asPlainText:)`, a pure `tapAction() -> RowTapAction`
decision, and two new callbacks `onPin`/`onDelete` (mirroring `onPaste`). `AppDelegate`
supplies them and added `pin(rowID:)` (read `query.isPinned` → `store.setPinned(!current)`
→ refresh) and `delete(rowID:)` (`store.delete` → refresh), neither hides the panel.
New `HistoryQuery.isPinned(_:)` (one boolean column, no decrypt). `HistoryRowView` renders
the cluster as `.plain` Buttons with `.contentShape` so a button press consumes its own
hit; `HistoryPanelView` routes the body tap through `tapAction()`. Settings: **Inline row
actions** toggle un-disabled. Tests: 9 new VM/integration cases in
`HistoryPanelViewModelTests.swift`. Suite 90 → 99, green. Detail in
`ui-03-inline-actions-paste-on-select-detailed.md`.

**Orchestrator decisions (locked in).**
- **Delete = instant, no confirm** (genre-standard; no undo). The trash icon only shows on
  the active row and is a precise target, so accidental deletion is unlikely.
- **`onPin` = id-only + `HistoryQuery.isPinned`** (read-then-negate; single writer; callback
  symmetry with `onPaste`). Considered alternatives: a Bool from the VM's in-memory row, or
  an atomic `ClipStore.togglePinned` SQL (`SET pinned = NOT pinned`) — the latter is cleaner
  and drops `isPinned`, but is a Core change + test-contract change; deferred as not worth it
  for a single-writer app. Revisit if multi-window lands.
- **Selection after delete = `.first`** (existing `refilter` behavior). Same-index-next is
  noted as deferred polish.
- **Reveal on selected OR hovered**; **gesture precedence** via Button-consumes-hit.

**The paste-on-select split (important for ui-05).** Paste-on-select ships as LOGIC ONLY:
`tapAction()` returns `.paste` iff `pasteOnSelect && !previewPaneEnabled`, and the body-tap
handler honors it. But the `pasteOnSelect` and `previewPaneEnabled` Settings toggles stay
DISABLED, because `previewPaneEnabled` is locked-on (defaults true; the pane renders in ui-05)
so `!previewPaneEnabled` is unreachable in a shipping build — enabling either toggle now would
be a no-op switch (the codebase forbids that). **ui-05 owns flipping both toggles live** once
preview-off is reachable. Only **Inline row actions** went live here.

**Key decisions later plans must respect.**
- **`pin`/`delete` follow the `paste` pattern:** VM exposes a thin method → an `on*` callback →
  AppDelegate `Task { await store-op; refreshPanelIfNeeded() }`. The store is the single writer;
  the VM never mutates the store directly. ui-07 (row context menu) reuses these same VM methods.
- **Delete destroys the ciphertext today** via the `payloads` FK `onDelete: .cascade` (GRDB has
  `foreign_keys=ON` by default; verified). v0.1 is inline-only, so no orphaned blob file.
  **Forward note:** when `.blob` storage ships (feature-10 / large files), `delete` must also
  unlink the on-disk blob — the FK cascade only removes the DB row.
- **Pinning exempts a row from `enforceCapacity`/`purgeExpired`/`deleteAll(preservePinned:)`**,
  so a pinned credential survives past its TTL. Existing behavior, now reachable from the row;
  not a new leak.
- Inline buttons act on `row.id` only, never `row.preview`; the mask gate is untouched; inline
  Paste routes through the same ConcealedType-stamping `onPaste` path as ↩.

**Review:** `copynest-review-changes` → SHIP. All four pillars verified: delete cascades
(ciphertext gone), mask gate intact / no content leak, inline Paste stamps ConcealedType,
gesture precedence holds (plus defense-in-depth: paste-on-select defaults make an accidental
secret-paste impossible today). 0 strict-concurrency warnings, 99 tests green. Nit (noted, no
change): `inlineActions` defaults on, so the buttons appear by default — intended per the design
doc's checked default.

**Live UI verification (real SIGNED .app bundle, capture opt-in).** All 5 criteria proven:
inline cluster on the active row only (`/tmp/copynest-btn-zoom3.png`); **Pin flips the glyph,
moves the row to pinned-top, and keeps the panel OPEN** (gesture-precedence proof,
`/tmp/copynest-pin-glyph.png`); **Delete removes the row and keeps the panel open**, selection
repoints; **the cluster vanishes when Inline row actions is off** (`/tmp/copynest-inlineoff.png`);
**paste-on-select body click closes the panel AND rewrites the clipboard to the row content**
(pre-seeded `pasteOnSelect=true`+`previewPaneEnabled=false`). The reviewer drove inline buttons
with `cliclick` at coordinates from capture screenshots (the AX button-walk choked on recursion);
all throwaway test rows were deleted and settings restored to defaults.

**Gotcha for the next UI pass.** The SIGNED `.app` bundle reads `UserDefaults.standard` =
domain **`ai.copynest.CopyNest`** (not the `CopyNestApp` domain the unbundled `swift run` uses).
Pre-seed `ai.copynest.settings.v1` and the `CopyNestDebugAllowScreenCapture` flag in
`ai.copynest.CopyNest` when driving the bundle. Building the bundle (`make project` +
`xcodebuild ... CODE_SIGNING_ALLOWED=NO`) and running the real menu-bar agent is a stronger test
than `swift run` (the global ⌥⌘V still needs the fully signed/installed app to confirm).

### ui-06 Quick-strip mode — done* (2026-06-09)

`done*` = code done, built, unit-tested (113), simplified, security-reviewed (SHIP);
**live UI screenshot verification deferred at user request** (see caveat below).

**What changed.** A second, compact panel LAYOUT: a wide-short horizontal strip of the
9 most-recent clips, shown when `settings.quickStripMode` is on. ⌥⌘V (or the menu, both
now route through `AppDelegate.showOrToggleStrip()`) opens the strip; ⌥⌘V again expands it
to the full 520×560 panel (the window resizes); ⎋ closes it; ⌘1-9 / bare 1-9 / click paste
a cell. New `Sources/CopyNestUI/Panel/QuickStripView.swift` (`QuickStripView` + `StripCell`)
over the SAME `HistoryPanelViewModel`. The VM gained `@Published displayMode: PanelDisplayMode`
(`.strip`/`.full`, default `.full`), `openModeForCurrentSettings()`/`requestOpen()`/`expandToFull()`,
`stripRows` (first ≤9), and — security-critical — a FREE `maskedDisplay(for:isMasked:) ->
RowDisplayText` gate that BOTH the list row and the strip cell now call (the old inline
`HistoryRowView.content` `if` was refactored onto it, behavior-preserving). `PanelWindow`
gained `setContentSize(_:anchoredTopLeft:)` + `clampOntoActiveScreen()`; `AppDelegate`
observes `vm.$displayMode` and resizes. `installKeyMonitor` moved to the outer container so
it (and the new ⎋→close) fire in both modes. Quick-number badge de-duped into
`RowAppearance.QuickNumberBadge`. Settings: Quick-strip toggle un-disabled. Tests: 14 new
cases. Suite 99 → 113, green. Detail in `ui-06-quick-strip-mode-detailed.md`.

**Orchestrator decisions (locked in).**
- **full + ⌥⌘V = re-show** (raise/focus, never close); **⎋ wired to close** (new, both modes —
  fixes the advertised-but-unwired ⎋ affordance and suits the strip's glance-and-dismiss).
- **Quick-strip takes effect on NEXT open**, not by snapping a live panel (`displayMode`
  re-derives only on open via `requestOpen()`, called in BOTH the build and re-show branches
  of `openPanel`, so a session that expanded to full re-opens as a strip; `resetForClose()`
  omitted as redundant).
- **N = 9 cells** (one per quick-number key). **Strip = 1040×96** (widened from the plan's 560
  so 9 cells render side by side; see legibility caveat). **Strip cells always use the chip**
  form (a full-height bar has no meaning in a card). **Window resize = AppDelegate observes
  `$displayMode` + `setContentSize`, top-left anchored, screen-clamped.**

**Key decisions later plans must respect.**
- **`maskedDisplay(for:isMasked:)` is now THE shared mask gate** (free function in
  `HistoryPanelViewModel.swift`, returns `.masked(count:)`/`.text`). ui-05's preview pane MUST
  route its preview text through this same helper, never render `row.preview` directly. The gate
  condition is unchanged (`isMasked || row.redacted || primaryType == .credential`).
- **`displayMode` + the `$displayMode` resize sink + `PanelWindow.setContentSize`** are the
  window-mode mechanism. ui-05 (master-detail preview pane) is another layout/size of the SAME
  window — reuse this resize seam rather than inventing a second one; if it adds a third mode,
  extend `PanelDisplayMode`.
- The strip reuses `pasteRow(at:)` (secure, ConcealedType-stamped), `QuickNumberBadge`, and
  `PrimaryType.indicatorColor`/`iconName`. The key monitor lives on the outer `Group` now.

**Review:** `copynest-review-changes` → SHIP. Verified by reading: (a) the strip masks
credentials (renders `▓` via the shared gate; a credential's `preview` is empty at the source
anyway), (b) the `content` refactor is byte-for-byte behavior-preserving (mask gate unchanged),
(c) screen-capture protection holds (same `PanelWindow`, `sharingType` untouched, no second
window), (d) no new read/decrypt/entitlement surface. `[weak self]` resize sink, no
double-subscription, Swift 6 clean. 113 tests green. The `maskedDisplay` gate is now a UNIT
TEST (credential/redacted/recording all mask; block count clamped [8,28]) — stronger than
ui-04's live-only check.

**Live verification by the user + post-review fixes (2026-06-09).** The user ran the app
themselves (preferring that over the automation pass) and reported three issues, all fixed
before commit:
1. **Quick-strip toggle didn't change the open panel.** It was set to apply only on the next
   open (the original "next-open" decision). FIXED: `HistoryPanelViewModel.settings` gains a
   `didSet` that live-snaps `displayMode` to/from `.strip` when `quickStripMode` flips (from the
   popover or Settings); the `$displayMode` sink then resizes the open window in place. This
   REVERSES the "takes effect on next open" decision. Locked in by 2 tests
   (`testQuickStripToggleSnapsDisplayModeLive`, `testUnrelatedSettingsChangeDoesNotResetExpandedMode`).
2. **Strip cards cropped at the bottom.** The frame (96pt) and the `StripCell` (80pt) were both
   shorter than their content (header + cell ≈ 134pt; cell content ≈ 93pt). FIXED: `StripCell`
   80 → 98, `stripSize.height` 96 → 140. Width unchanged (1040).
3. **Panel didn't show immediately from the menu (needed extra clicks / opening Settings).**
   Most likely a knock-on of (2) — the cropped strip didn't read as "opened", so a second click
   `expandToFull`'d it. HARDENED: `dropFirst()` on the `$displayMode` observer so the open is
   sized once synchronously before `show()`, with no deferred async resize racing the show from
   the status-menu tracking run loop. **Re-verification of (3) by the user is still pending** —
   if it persists it's a deeper `hidesOnDeactivate`/menu-tracking show issue (the status item is
   `statusItem.menu = menu`, so the action fires during menu tracking), addressable separately.

Suite 113 → 115, green. The SECURITY masking is covered (unit tests + review); remaining open
item is the user's re-test of the three fixes (esp. #3) and a call on the 1040pt strip width.
Driving note: both the menu and ⌥⌘V call `showOrToggleStrip`; the strip→full expand likely needs
the global ⌥⌘V (signed bundle + Accessibility), since opening the menu bar can hide the strip.

### fix-01 Panel show / hotkey / paste / capture — implemented* (2026-06-11)

`implemented*` = code done, built, unit-tested (133), user live pass pending. Resolves the
three user-reported regressions and the open ui-06 item #3 (panel not showing immediately).

**Root causes found (code read + live machine state).**
- **Panel ghosting / shows only with Settings, hotkey "dead".** `PanelWindow.hidesOnDeactivate`
  was `true`. CopyNest is `.accessory` showing a `.nonactivatingPanel`, so it's almost always
  inactive; once Settings/About activated the app and it deactivated, AppKit captured the panel
  into its hide-on-deactivate set, `makeKeyAndOrderFront` while inactive stopped surfacing it,
  and it re-appeared on the next activation (i.e. with Settings). This is the deeper issue ui-06
  flagged as pending.
- **"Needs several calls".** Leftover defaults from the ui-06 automation session
  (`{"quickStripMode":true}`, plus `CopyNestDebugAllowScreenCapture=1`) made ⌥⌘V open the strip;
  a second press expanded it. Cleaned from the user's `ai.copynest.CopyNest` domain; quick-strip
  off by default again.
- **Paste lands in the wrong app.** `rememberActiveApp()` ran only on the panel's first creation,
  so later pastes re-activated a stale app before ⌘V.
- **Paste silently no-ops.** `AutoPasteResult` was discarded; a missing Accessibility grant gave
  no feedback (common with dev-build TCC churn).
- **Capture had no observability.** `onSkip` nil and `store.insert` errors swallowed in an empty
  catch — a skip or failure was invisible. No static capture defect found; DB mtime matched the
  test-session evening (consistent with "app wasn't running").

**What changed.**
- `PanelWindow`: `hidesOnDeactivate = false`; `resignKey()` closes on click-away, gated by
  `keyWindowBelongsToPanel` (pure `ancestryContains` core) so the view-options popover (a child
  window) doesn't dismiss the panel.
- New pure `PanelShowPolicy.steps(isVisible:mode:)`: every invocation re-targets paste, every
  visible one re-raises. `showOrToggleStrip` interprets it (the visible-strip branch now raises,
  not just resizes). `openPanel` re-show refreshes the Accessibility hint.
- `PasteCoordinator.rememberActiveApp`: injectable `frontmost`; ignores our own pid so a
  CopyNest-frontmost moment (Settings up) doesn't clobber the real target.
- `HistoryPanelViewModel.notePasteResult` + `AppDelegate.paste`: `.notPermitted` keeps the panel
  open with the hint and prompts for Accessibility once per session; else hide as before.
- Capture observability: privacy-safe `onSkip` log (reason + UTI types only) and an error-TYPE
  log in the catch. Never clipboard content (CLAUDE.md §6 telemetry).
- Self-recapture skip: `PasteCoordinator` reports its write's changeCount to
  `PasteboardPoller.skipChangeCount`, so a pasted older clip isn't re-captured as a duplicate.

**Arrow-key selection (found in the user's live pass).** The panel's key monitor never
handled arrows, though `ui-design.md` specs "keyboard-first… move with arrows". Added
`HistoryPanelViewModel.moveSelection(by:)` (clamped, no wrap, lands on first when nothing
selected) and a pure `ArrowNavigation.selectionOffset(keyCode:mode:)` that matches the axis
to the layout — ↑/↓ in the full list, ←/→ in the quick strip. `moveSelection` clamps to the
navigable set (all rows in full, the visible cells in strip), and the full list is wrapped
in a `ScrollViewReader` so the selection stays visible. +8 tests.

**Tests.** +26 (115 → 141): `PanelDismissalTests` (ancestry walk + window-flag lock),
`PanelShowPolicyTests` (the matrix + arrow-axis mapping), `PasteCoordinatorTests` (paste targeting
incl. own-pid guard), `HistoryPanelViewModelTests` (`notePasteResult` + `moveSelection`), `CaptureCoordinatorTests`
(throwing store doesn't crash/skip), `PasteboardPollerTests` (skipChangeCount). Note: `addChildWindow`
segfaults under `swift test`, so the ancestry test uses a fake node tree, not real windows.

**Skill hardening.** `copynest-ui-automation` gained a defaults snapshot/restore teardown so a
live pass can't leave `quickStripMode`/debug flags in the user's real domain again; its stale
`hidesOnDeactivate` guidance was updated (the panel now closes on click-away).

Detail in `fix-01-panel-show-paste-capture.md`. Branch `claude/fix-01-panel-show-paste-capture`.

### fix-02 TTL enforcement / recording mask / doc sync — implemented* (2026-06-13)

`implemented*` = code done, built, unit-tested (159), simplified, security-reviewed
(SHIP); user live pass of the recording mask pending. Born from a repo audit
(code vs docs vs this ledger) that found two security gaps and a stale doc chain.

**What changed.**
- **TTL is now enforced** (it was dead code: `purgeExpired` had zero callers and no
  query filtered `expires_at`, so a 60-second credential sat visible and pasteable
  forever). Three layers: `ClipStoring` gained `purgeExpired(now:)` and
  `CaptureCoordinator` calls it between `insert` and `enforceCapacity` (purge FIRST
  so an expired row can't hold a capacity slot and evict a live one — order-locked
  by `testSuccessfulCaptureRunsPurgeThenCapacity`); `HistoryQuery.recent(now:)` and
  `pasteRequest(for:now:)` share one `notExpiredCondition` predicate
  (`pinned = 1 OR expires_at IS NULL OR expires_at >= ?`) hiding expired unpinned
  rows the instant they expire; `AppDelegate.openPanel()` fires a background
  `purgeExpiredClips()` (no refresh — onAppear reloads on every open; the query
  gate is the visibility guarantee, the purge is the ciphertext-deletion cadence).
- **Recording mask engages.** One Combine sink in the panel-creation branch binds
  `recordingDetector.$isRecording` → `panelVM.isMaskedForRecording` (no `dropFirst`,
  so a panel built mid-recording starts masked; both `@MainActor`, delivery stays
  synchronous on main). The banner + `maskedDisplay` gate were already built/tested.
- **Marker skips are now proven, not assumed.** New `ContentReadRecordingPasteboard`
  permits `types()` but records every content accessor; the concealed test asserts
  zero reads and a new sibling covers transient/auto-generated. Verified by mutation:
  moving the marker check below a content read fails all three tests.
- **Doc chain synced** (was frozen pre-2026-06-09): `design.md` §0 macOS-floor claim
  (Package floor is 15, not 14), §0.5 Shipped/Stubbed/UX-surfaces lists;
  `ui-design.md` hotkey caveat + 8 stale statuses; `feature-implementation.md`
  status sheet; README "What's in v0.1" (it over-claimed "masked recording mode" and
  "TTL" as Done before they worked); CLAUDE.md §2 docs/ tree + §6 expiry bullet.

**Key decisions / invariants later plans must respect.**
- **`HistoryQuery.notExpiredCondition` is the one expiry predicate.** Any new
  content-returning query against `items` must include it (and bind `now`). Its `>=`
  deliberately mirrors `purgeExpired`'s `<` so filter and purge can never disagree
  at the boundary (`testRowExpiringExactlyNowIsStillVisible`).
- **Pinned rows survive TTL everywhere** (visibility, purge, capacity — the ui-03
  rule). Consequence, confirmed intentional: pinning a stale expired row that's
  still rendered resurrects it; pin is an explicit user keep.
- **Purge cadences:** every successful capture (before `enforceCapacity`) and every
  panel open. No background timer — an idle app retains expired ciphertext until the
  next cadence; rows are never visible or pasteable meanwhile. Revisit (timer or
  `items_expires_at_idx` in an append-only migration) only if profiling demands.
- `recent()` always has a WHERE clause now; the old `conditions.isEmpty` check is gone.

**Review (engineering + security, both SHIP).** Reviewer independently re-ran the
mutation proof and the suite. Tracked follow-ups, not blockers: (a) a row that
expires while the panel sits open stays rendered until the next reload and Paste
on it silently no-ops (`pasteRequest` → nil) — consider feeding that into
`notePasteResult` or dropping the row when its TTL badge hits zero; (b)
`purgeExpiredClips()` swallows errors (`try?`, matches pin/delete) — the capture
cadence logs failures (`store write failed`, type-only) so purge failure is
observable there.

**Verification.** `swift build` + `swift test` green: 159 tests (149 → 159: 8
`HistoryQueryExpiryTests` incl. ciphertext-cascade-on-purge, 1 purge-order, 1
marker no-read). **Manual acceptance pending (user):** copy a credential → masked
row with 60s TTL → gone after expiry + reopen; pinned row survives TTL; QuickTime
recording → rows mask + banner, stop → restore. The mask needs the live app; the
detector is heuristic (CGWindowList + app-name hints), so prefer QuickTime for
the check.

### fix-03 Expired-row UX in open panel + purge observability — done (2026-06-13)

Closes both fix-02 review follow-ups. Detail in `fix-03-expired-row-ux-detailed.md`.

**What changed.**
- **An open panel now drops expired rows live.** After every `reload()`,
  `HistoryPanelViewModel.scheduleExpiryReload()` schedules ONE follow-up reload at
  the earliest `expiresAt` among the loaded UNPINNED rows plus a 0.1 s slack
  (`expiryReloadSlack`, internal for tests). The fire just re-runs `recent(now:)`;
  fix-02's query gate does the hiding, so there is no second expiry predicate. No
  per-second timer; an all-pinned or no-TTL row set schedules nothing; each fire
  re-derives the next boundary, so an open panel walks TTL boundaries one shot at
  a time. Seams: injected `now: () -> Date` + `scheduleReload: ExpiryReloadScheduler`
  (defaulted init params after `settings:`, non-breaking), `AnyCancellable` handle
  (release-cancels = cancel-on-reschedule and cancel-on-hide in one mechanism).
  Production `Task.sleep` lives only in the static `systemExpiryScheduler`.
- **Hide cancels the schedule.** New `PanelWindow.onHide` callback fired at the end
  of `hide()` (the single funnel all four dismiss paths use: X/⎋, paste success,
  lockNow, resignKey click-away), wired to a new idempotent `vm.panelDidHide()`.
  SwiftUI `.onDisappear` does NOT fire on `orderOut`, hence the window-level hook
  (see `findings.md`).
- **Pasting a just-expired row no longer silently no-ops.** The nil-`pasteRequest`
  guard in `AppDelegate.paste` now calls `refreshPanelIfNeeded()`; the stale row
  drops and the panel stays open. The disappearance is the feedback; no alert, no
  decrypt (the nil came before `crypto.open`).
- **Purge failures on the panel-open cadence are observable.**
  `purgeExpiredClips()` swapped `try?` for do/catch logging the error TYPE only
  (`String(describing: type(of: error))`, `privacy: .public`) on a new
  `Logger(subsystem: "ai.copynest.CopyNest", category: "maintenance")`.

**Key decisions / invariants later plans must respect.**
- **The slack exists because the gate is `>=`.** A reload at exactly `expires_at`
  still sees the row and would loop. Don't "fix" by changing the predicate; fix-02
  paired `>=` with purge's `<` deliberately.
- **Schedule derivation reads `allRows`, not `rows`** (filtered-out rows still feed
  pill counts) and touches only `pinned`/`expiresAt` metadata; no content, no decrypt.
- **`PanelWindow.onHide` is now THE hide hook.** Anything that must react to the
  panel hiding (including click-away, which never reaches AppDelegate) goes through
  it, not through per-call-site code.
- **The `maintenance` log category is the home for AppDelegate store-upkeep logging**
  (capacity, deleteAll); `capture` stays the coordinator's.
- **`now`/`scheduleReload` pair.** Inject both or neither; production reads the real
  clock in both.

**Verification.** `swift build` + `swift test` green: 166 tests (159 → 166, new
`HistoryPanelExpiryReloadTests`, 7 cases, injected clock, zero sleeps). Review
(`copynest-review-changes`): SHIP, no findings; reviewer independently re-ran the
suite and spot-checked the boundary-drop tests against the real query gate. /simplify
applied one test-harness hoist; production diff untouched. Optional nice-to-see for
the next live pass (not blocking, fully unit-covered): a 60 s credential visibly
vanishing from an open panel at its boundary.

### ui-05 Preview pane + Space peek — done* (2026-06-13)

`done*` = code done, built, unit-tested (188), simplified, security-reviewed (SHIP);
**user live pass pending** (this loop runs no live automation; checklist below).

**What changed.** The panel gained a master-detail preview pane (pane on) and an
in-list Space peek (pane off), both reading ONE new mask-gated read. Detail in
`ui-05-preview-pane-peek-detailed.md` (revised 2026-06-13 against fix-01/02/03
before implementation; the security fork was taken to the user, who chose the
full-content Option B).

- **`HistoryQuery.fullPreview(for:now:)` + `ItemDetail`** (Core): the one new
  decrypt-for-display surface. Ordering locked: expiry gate (`notExpiredCondition`
  bound to `now`, the fix-02 rule — expired unpinned → nil, no metadata, no decrypt)
  → `shouldMaskPreview` BEFORE any ciphertext read (credential/redacted/shaped-label
  → `body == .masked`, never reaches `crypto.open`) → full un-capped multi-line
  decrypt for non-secret rows only. Formats/UTIs from a metadata-only SELECT.
  /simplify extracted a shared `decryptPreviewText` prologue used by `previewText`
  and `fullText`; the mask gate stays OUTSIDE the helper (callers gate first; the
  review verified `previewText` byte-identical).
- **VM state**: `@Published peekedID`/`detail`, internal awaitable `detailTask`
  (test seam, fix-03 determinism style), `loadDetail` with the stale-result discard
  (`!Task.isCancelled && selectedID == id`), `togglePeek()` (pane-on no-op; close
  drops the detail), a `selectedID` `didSet` (the ONE seam covering all three
  selection writers: arrows, clicks, refilter re-point) that clears the peek and
  re-targets the detail, and the `settings` didSet branch for pane flips.
  `detailDisplay(for:isMasked:)` sits next to `maskedDisplay`: same predicate
  family, constant block count 12 (no length signal; the Core gate already
  guaranteed a masked detail carries no content — the shim is defense in depth +
  the recording mask).
- **`DetailPaneView`** (new, shared by pane and peek): renders only `detailDisplay`
  output, never `detail.body`; lock + "Hidden (credential)" + metadata (size, UTI
  list, source + bundle, captured absolute, TTL) for masked rows.
- **Layout/window**: pane-on `HStack` (list | divider | 200pt pane), window
  520↔721 from `(displayMode, previewPaneEnabled)` — no third `PanelDisplayMode`
  case; resize via `$displayMode.combineLatest($settings.map(\.previewPaneEnabled))`
  (values read off the publishers, dodging the willSet trap). Space (keyCode 49)
  peek gated like bare-1-9 (`displayMode == .full && searchText.isEmpty`).
- **Settings**: `previewPaneEnabled` + `pasteOnSelect` toggles un-disabled (the
  empty `.disabled` group removed). All six ui-01 view controls now live.
  paste-on-select stays click-safe: `.paste` only when `pasteOnSelect &&
  !previewPaneEnabled`, defaults unchanged.

**Key decisions / invariants later plans must respect.**
- **`fullPreview` is the third content query carrying `notExpiredCondition`**
  (with `recent` and `pasteRequest`). Any future content query joins them.
- **The detail predicate family must not fork**: `shouldMaskPreview` (Core) +
  `maskedDisplay`/`detailDisplay` (UI). New surfaces render through one of these,
  never a local `if`.
- **`decryptPreviewText`'s contract**: caller MUST run `shouldMaskPreview` first;
  the helper itself does not gate.
- **`ItemDetail` deliberately carries no pinned flag** (every field immutable for a
  row's lifetime, so a reload that keeps the selection never re-fetches).
- **Closed-panel plaintext retention (accepted residual risk, review nit):**
  `panelDidHide()` keeps `detail` for the next open. feature-05's lock/panic wipe
  list MUST clear `detail` + `peekedID` — noted in `feature-05-lock-touchid-panic.md`.
- ⌥⌘V cycle, strip behavior, purge cadences, screen-capture protection: untouched.

**Verification.** `swift build` + `swift test` green: 188 tests (166 → 188: 9
`HistoryQueryFullPreviewTests` security cases incl. the expired-unpinned-nil /
expired-pinned-works pair, 12 VM peek/detail cases incl. stale-discard, 1 expiry
case: a selected row expiring out via the fix-03 fire clears its detail). Review
(`copynest-review-changes`): SHIP; reviewer independently re-ran the suite,
traced the gate ordering in SQL/control flow, and spot-checked that the security
tests fail under the bugs they lock out.

**User live checklist (the done-criteria items with no headless surface):**
1. Pane on: ↑/↓ arrows move the selection and the right-hand detail follows.
2. Pane off: Space expands the in-list peek on the selected row; Space again
   closes it; typing a space in search still inserts a space.
3. A credential row's pane/peek shows lock + metadata only (▓ blocks, no content).
4. Toggling "Show preview pane" live grows/shrinks the window 520↔~721, top-left
   anchored, staying on-screen.
5. Pane off + "Paste on select" on: a body click pastes and closes; pane on: a
   click only selects.

### feature-03 FTS5 search — done (2026-06-13)

Content search is real: an in-memory trigram FTS5 index over decrypted clip text,
never on disk, gated everywhere by the shipped predicates. Detail in
`feature-03-fts5-search-detailed.md` (8 locked decisions).

**What changed.**
- **`SearchIndex` (new Core actor):** optional in-memory GRDB `DatabaseQueue`
  (`PRAGMA temp_store = MEMORY` on every connection, so sort/merge scratch can't
  spill to /tmp) holding one trigram FTS5 table (`text` + UNINDEXED `id`).
  `rebuildIfNeeded`/`add`/`remove`/`matchingIDs`/`wipe`. Any index error degrades
  to unavailable (search falls back, type-only log on the new `search` category);
  the index can never crash or fail anything else. Trigram = true case-insensitive
  substring + multi-term AND; every term must be >= 3 chars or `matchingIDs`
  returns nil (unqualified) and the VM falls back to the old preview-substring
  path. Fuzzy matching is NOT delivered (FTS5 has none); named non-goal.
- **`HistoryQuery.indexableEntries(now:)`:** the populate read, FOURTH carrier of
  `notExpiredCondition` (expired unpinned rows are never decrypted even for
  indexing) with `shouldMaskPreview` (promoted to internal) BEFORE any decrypt:
  masked rows contribute NOTHING to the index, not even their id.
- **Incrementality:** `ClipStore.purgeExpired`/`enforceCapacity` now return the
  deleted `[UUID]`s (SELECT-then-DELETE in one transaction, `@discardableResult`);
  `CaptureCoordinator` takes an `indexer:` seam, adds after a successful insert
  (reusing the in-memory plaintext, same mask gate) and forwards purge+capacity
  removals; index failures are absorbed, capture is insulated.
- **VM search flow:** content half (FTS ids when the index answers, preview-
  substring fallback when nil) union'd with the existing source-app metadata
  predicate, so masked/empty/image rows stay findable by source exactly as today.
  **The FTS id set only ever FILTERS the gated `allRows` (narrows-never-adds)**:
  a stale index entry cannot surface a row `recent(now:)` wouldn't return. Pill
  counts moved to the matched superset (`searchMatchedRows`) — identical to old
  behavior when search is empty. Injected `SearchIndexing` seam + awaitable
  `searchTask`; `refilter` promoted to internal as the debounce-bypassing test
  entry.
- **Highlighting v1:** client-side `highlightedPreview` on the row's `.text`
  branch only; masked output untouched. FTS `snippet()`/`highlight()` deferred
  (offsets map to index text, not the rendered preview).
- **Wiring:** AppDelegate builds the index, populates in the background on launch
  and `rebuildIfNeeded` on panel open (search degrades gracefully until ready);
  `lockNow()` calls `wipe()`.

**Key decisions / invariants later plans must respect.**
- **The index is a cache of gated reads, never an authority.** Visibility always
  comes from `recent(now:)`; FTS results only narrow it. Any future search surface
  must keep this shape.
- **Four `notExpiredCondition` carriers** now: `recent`, `pasteRequest`,
  `fullPreview`, `indexableEntries`.
- **`deleteAll` (Clear History) does NOT prune the index** — it has zero call
  sites today; the future Clear-History plan MUST `wipe()` or forward ids (inline
  doc comment at the method + `findings.md` entry; review nit, accepted).
- **feature-05 (lock) wipe list:** `searchIndex.wipe()` is already wired in
  `lockNow`; the VM-side `detail`/`peekedID` note from ui-05 still stands.
- **feature-09 (OCR)** adds its text through `indexableEntries`/the capture add,
  inheriting the same gates; it must not invent a second populate path.
- Search reach is bounded by the panel's `recent(limit: 500)` window (moot at
  maxItems 25; revisit if capacity grows past 500).

**Verification.** `swift build` + `swift test` green: 226 tests (188 → 226: 12
SearchIndex contract incl. in-memory/wipe/escaping/diacritic-sensitivity, 9
populate-gate security cases incl. the end-to-end build-real-index-and-query-for-
the-secret proof, 2 id-return, 4 capture hooks incl. credential-adds-nothing and
throwing-index-never-fails-capture, 10 VM flow incl. narrows-never-adds, 1
expiry-fire-vs-active-search). Review (`copynest-review-changes`):
SHIP-WITH-NITS — all invariants verified incl. the wipe-during-rebuild race
(traced safe); nits triaged: Clear-History gap documented (above), pill-count
semantics noted, `panelDidHide`/`searchTask` asymmetry got its why-comment.

### feature-09 OCR image text — done (2026-06-13)

Image clips are searchable by the text inside them, opt-in, with the recognized
text treated as derived clipboard content end to end. Detail in
`feature-09-ocr-image-text-detailed.md`.

**What changed.**
- **`OCRExtracting` seam + `VisionOCRExtractor`** (new, Core): the macOS 15
  struct `RecognizeTextRequest` API (`.accurate`, auto language detection +
  correction), `perform(on: Data)` in-memory, no temp files. Unit tests inject
  fakes; real Vision never runs headless.
- **Capture hook:** opt-in (`AppSettings.ocrImageText`, default FALSE,
  consent-first decode pattern). The pure `ocrCandidate` gate runs
  `shouldMaskPreview` BEFORE recognition (a screenshot of a password manager is
  never OCR'd) and only fires for image-only clips. Recognition runs post-insert
  in an awaitable `ocrTask` (capture never blocked or failed by OCR; the task
  captures only `itemID`, not the clip). Recognized text is re-run through the
  classifier: **any credential-shaped hit drops the text entirely** (no store, no
  index, fixed-string log only).
- **Storage:** `ClipStore.attachOCRText(itemID:text:now:)` writes a SECOND
  `payloads` row under `PasteboardUTI.ocrText` (`ai.copynest.ocr-text`), sealed
  with the standard `id + uti` AAD, INSERT OR REPLACE, FK-cascaded on delete.
  Its liveness check is the FIFTH `notExpiredCondition` carrier (expired
  unpinned rows refuse the attach; `notExpiredCondition` promoted to internal).
- **Search integration, no second populate path:** capture-side `indexer.add`
  after a successful attach; rebuild-side `indexableEntries` prefers the plain
  text payload, falls back to the OCR payload (`decryptPreviewText` generalized
  to `decryptPayloadText(uti:)`). The read-side mask gate covers OCR payloads.
- **Boundaries:** the OCR payload is search-only. `pasteRequest` and
  `fullPreview.formats` exclude it via the shared `publicPayloadCondition` (the
  derivative never reaches the pasteboard or the detail pane); the preview path
  reads only the preview UTI. Image rows still render as today.
- Settings: Capture-tab "Image text" toggle; help text states no-backfill (only
  new captures) and the credential-discard rule. Toggle-off stops extraction but
  keeps already-stored OCR payloads.

**Key invariants later plans must respect.**
- **Five `notExpiredCondition` carriers**: `recent`, `pasteRequest`,
  `fullPreview`, `indexableEntries`, `attachOCRText`.
- **`publicPayloadCondition` is the one exclusion predicate** for internal/
  derived payload UTIs in content-returning reads; any new payload enumeration
  must use it (or justify why not).
- **OCR text is derived clipboard content**: any future surface for it (preview,
  detail, FTS snippets) must route through the predicate family and re-run the
  classifier question.
- **feature-08 (PII/NL tagging) owns image masking policy** — the v1 credential-
  shape drop on OCR text is the conservative placeholder; the single-token
  entropy-fallback gap (high-entropy secret among other OCR lines) is feature-08
  territory, documented in the plan's risks. UPDATE (2026-06-14): feature-08
  shipped tag-only and did NOT take this masking/entropy-fallback decision; it
  stays open under feature-08b (gaps section).
- No backfill in v1: flipping the toggle on OCRs only new captures.

**Verification.** `swift build` + `swift test` green: 250 tests (226 → 250: 10
coordinator incl. masked-never-OCR'd / credential-drop / opt-out-default /
throwing-extractor-never-fails-capture, 6 attach incl. ciphertext-at-rest read
from the raw column + expired-row refusal + FK cascade, 4 indexableEntries incl.
the end-to-end real-index screenshot-word proof, 2 exclusions (paste + detail
formats), 1 watcher relay, 1 settings back-compat). Review
(`copynest-review-changes`): SHIP, no actionable findings; reviewer verified
only three `FROM payloads` reads exist and all are gated, and that the
credential-drop has no partial-store path. Manual nice-to-have (not blocking):
live Vision recognition quality on a real screenshot.

### feature-04 Masked-while-recording — done* (2026-06-13)

`done*` = scope satisfied at HEAD by audit; user live pass pending (the detector
heuristic and the no-prompt claim need a real recording to prove).

**What happened.** An Opus audit against HEAD found all three plan steps already
shipped: fix-02 bound `recordingDetector.$isRecording` → `isMaskedForRecording`
(no `dropFirst`, so a panel built mid-recording starts masked); the flag threads
to ALL five content surfaces (list rows, banner, strip cells, ui-05 detail pane,
in-list peek); and the detector reads only `CGWindowList` owner names + sharing
state (no SCStream, no window titles, so no Screen Recording TCC prompt). No
plan-detail or implement cycle was warranted. Two additions landed:

- **Detector testability seam** (the one untested link in the masking chain):
  `ScreenRecordingDetector.detect()` split into a thin live-fetch caller and a
  pure internal `detect(windows:)` with identical logic. 5 new tests, including
  the one locking the sharing-state AND condition. Suite 250 → 255.
- **Doc de-conflation:** README, `feature-implementation.md`, and `plan/README.md`
  wrongly said "SCStream lifecycle + Touch ID re-reveal are feature-04". SCStream
  is deliberately NOT used (TCC prompt; `feature-implementation.md` §risk table
  already said so), and Touch ID re-reveal belongs to feature-05. Fixed.

**Detector-quality observations (logged in `findings.md`, NOT fixed — tuning
needs live evidence, and loosening the AND risks false positives):** the hint
list misses CleanShot and probably normal Zoom screen-share (hint is
"ZoomShare", typical owner is "zoom.us"); the `kCGWindowSharingState != .none`
AND-condition may suppress true positives (a recorder's own windows can report
`.none`); the detector polls every 2 s for the app's lifetime regardless of
panel visibility (cheap, but gate-on-visibility is a candidate optimization).

**User live checklist:** start a QuickTime (or ⇧⌘5) recording → open the panel →
rows/strip/pane mask + banner shows; stop → restore; no Screen Recording
permission prompt on a clean TCC state.

### feature-05 Lock, Touch ID & panic — done* (2026-06-13)

`done*` = code done, built (0 warnings), unit-tested (292), simplified, reviewed
(S1 fixed); **user live pass pending** (real Touch ID/password prompts need the
live machine; checklist below). Detail in `feature-05-lock-touchid-panic-detailed.md`.

**What changed.**
- **Auth seam:** `AuthGating` + `SystemAuthGate` (Core/Security):
  `.deviceOwnerAuthentication` (biometry with password fallback per ux #9), a
  FRESH `LAContext` per evaluation (no grant caching), fail-closed on every
  error path, no entitlement. Never constructed in tests.
- **Locked state:** VM `isLocked`; **`setLocked(true)` always runs the full
  plaintext wipe** ("locked implies wiped" is the single invariant): detail,
  peekedID, revealedContent, allRows/rows/searchMatchedRows, selectedID,
  searchText, and ALL task handles cancelled (incl. `unlockTask`, so a resolving
  gate can't unlock a wiped panel). Locked panel renders only `LockView` (same
  capture-protected window), forced `.full`; key monitor passes only ⎋/↩; no
  reload (guarded AT `reload()` itself — see S1 below), no index rebuild while
  locked; launch index build gated when `requireTouchIDOnOpen`.
- **The reveal:** `HistoryQuery.revealContentBypassingMask(for:now:)` — THE one
  sanctioned `shouldMaskPreview` bypass (sixth `notExpiredCondition` carrier, so
  an expired secret can't resurrect; loud contract comment; exactly one call
  site). `toggleReveal` runs the auth gate FIRST; revealed plaintext lives in
  one VM dict, rendered via the `revealedText:` slot on `maskedDisplay`/
  `detailDisplay`. Precedence: **recording mask > reveal > credential mask**.
  The strip never receives `revealedText`. Cleared on hide and lock, pruned on
  reload.
- **Gated credential paste** (closes the infra-02/ui-03 deferral): all three
  paste methods funnel through `requestPaste`; secret-shaped rows (shared
  `isSecretShaped` predicate) consult the gate when `requireTouchIDForCredentials`
  is on; a revealed row pastes without a second prompt; non-secrets never prompt.
- **Panic:** `.panicLock` (⌃⌥⌘L, global, rebindable Recorder in Keyboard tab);
  menu Lock Now shares `lockNow(forceReauthOnNextOpen: true)`: flag → hide →
  wipe → `searchIndex.wipe()`. `mustAuthenticateOnOpen` clears only on
  successful auth. In-flight `ocrTask` deliberately untouched (late index add
  no-ops against the wiped queue; the encrypted attach is wanted).
- **Idle auto-lock:** `idleLockSeconds` (existing setting) armed in
  `panelDidHide` via the fix-03 scheduler seam, cancelled on open;
  `idleLockSeconds = 0` arms nothing.
- **Sendable cleanup:** `restoreAccessoryPolicyWhenSettingsCloses` rebuilt with
  an instance-stored observer — kills the last two build warnings (suite now
  builds at ZERO warnings) and fixes the latent restore-once bug (the
  activation policy stopped restoring after the first Settings close).

**Review (SHIP-WITH-NITS → fixed).** S1 (medium): `reload()` had no `isLocked`
guard, so a capture tick during the pre-auth window repopulated decrypted
previews behind the lock screen. Fixed at the source (`guard !isLocked` in
`reload()`, covering every caller) + `testReloadWhileLockedStaysEmpty`. The
unlock-task hardening nit applied. Reviewer verified auth-before-decrypt on all
three gates, the bypass's single call site, wipe completeness, and
recording>reveal precedence in both shims.

**Key invariants later plans must respect.**
- `revealContentBypassingMask` keeps exactly ONE call site (post-gate
  `toggleReveal`). Any new reveal surface reuses `revealedContent`, never the
  read directly. The API isn't compiler-gated; review + the single-call-site
  check are the protection.
- Six `notExpiredCondition` carriers now: recent, pasteRequest, fullPreview,
  indexableEntries, attachOCRText, revealContentBypassingMask.
- Security-state guards live AT the data entry point (`reload()`), not only at
  UI callers (the S1 lesson, see findings.md).
- `isSecretShaped` (UI) is the one secret-shape predicate for gates (paste,
  reveal, row eye); don't re-derive.

**User live checklist:** ⌥⌘V with `requireTouchIDOnOpen` on → LockView → Touch
ID/password unlocks (cancel keeps it locked+empty); eye on a credential row →
prompt → plaintext until panel close; credential ↩ with
`requireTouchIDForCredentials` on → prompt (revealed row: no second prompt);
⌃⌥⌘L anywhere → panel gone, reopen requires auth regardless of the open flag;
idle: open+close, wait `idleLockSeconds`, reopen requires auth iff the open
flag is on; Settings open/close twice → menu-bar-only mode still restores.

### ui-07 Row action context menu — done* (2026-06-13)

`done*` = code done, built (0 warnings), unit-tested (329), simplified, reviewed
(SHIP); **user live pass pending** (menu placement / ⌃click-vs-paste-on-select are
visual). Detail in `ui-07-row-action-menu-detailed.md`.

**What changed.**
- **One menu, two surfaces.** `RowMenuModel.sections(for:isLocked:)` (pure, UI
  layer) is the single source of truth, rendered by both the SwiftUI `.contextMenu`
  (⌃click / right-click) and an AppKit `RowMenuPresenter` NSMenu popped from the
  key monitor on ⌘. at the selected row's frame. `performMenuAction` is the one
  dispatch, so the surfaces can't drift.
- **9 entries wired:** Paste, Paste as plain text, Copy without pasting, Pin/Unpin,
  Set TTL (1h/1d/7d/30d/Keep forever), Open URL (link rows only), Never capture
  from this app, Show details, Delete. **5 hidden, not disabled** (Add tag, Move to
  Secure, Edit before paste, Save to file, Paste with transform) — macOS reserves
  disabled for "not applicable now"; the owning plans add them. Locked by
  `testUnbuiltEntriesAreAbsent`.
- **Copy without pasting** is a new full-content-to-pasteboard path, routed through
  the SAME feature-05 `deliverGated` funnel as paste (generalized from `requestPaste`):
  a secret-shaped row demands Touch ID when `requireTouchIDForCredentials`, a
  revealed row skips the second prompt, nil gate fails closed. `PasteCoordinator.copyToClipboard`
  stamps `ConcealedType` + `source` via the shared write path and reports its
  changeCount to the poller (no self-recapture), with NO ⌘V synthesis (the
  structural difference from paste IS the feature).
- **Open URL** reads via the double-gated `fullPreview` (expiry, then mask before
  decrypt), only for `.link` rows that aren't secret-shaped, and only opens
  http/https (`openableURL` rejects every other scheme — a clipboard string can't
  fire `file://`/`javascript:`/etc).
- **Set TTL** is `ClipStore.setExpiry` (one UPDATE, concrete class only, no
  `ClipStoring` ripple), intervals counted FROM NOW so a choice can't instantly
  expire a row; pinned rows still survive past expiry; the new value flows through
  the existing query gate + purge.
- **Never capture from this app** inserts the row's `sourceBundleID` into
  `deniedBundleIDs` via `setSettings` (publishes + persists + reaches the live
  coordinator); a no-bundle row hides the entry. **Show details** selects (pane on)
  or selects + opens the peek (pane off), idempotent.
- **Lock gating at three layers:** the model returns `[]` when locked, the ⌘.
  handler sits behind the lock branch, and every VM action method guards `!isLocked`.

**Key invariants later plans must respect.**
- `RowMenuModel` is the ONE place that decides which entries a row shows; add new
  entries there (and route through an existing or clearly-gated VM method), never a
  second menu builder.
- A copy of a credential is as sensitive as a paste: any new pasteboard-write path
  goes through `deliverGated` + the ConcealedType-stamping write, never a bare
  `NSPasteboard` write.
- `performMenuAction` decrypts/mutates nothing inline; it dispatches to gated
  methods. Keep it that way.
- `setExpiry` lives on the concrete `ClipStore` (it's an app-driven edit, not a
  capture-seam concern); don't push it onto `ClipStoring`.

**Review (SHIP).** Reviewer traced the copy chain (decrypt strictly after the
gate), the ConcealedType stamp, the URL scheme allowlist, and the three lock
layers; all hold. Non-blocking nit (now closed): the plan's doc-sync step was
done after review — `ui-design.md` §6.4 / §6.5 and `feature-implementation.md`
updated to SHIPPED. The hidden set was already locked in code, so the product
never misadvertised.

**User live checklist:** ⌃click a row → menu; ⌘. on the selected row → same menu
at the row; Copy without pasting a credential → Touch ID prompt, clipboard holds
it ConcealedType-marked (CopyNest doesn't re-capture); Open URL on a link →
browser opens, panel closes; Set TTL → the row's countdown updates; Never capture
from X → copying from X stops appearing; a ⌃click doesn't trigger paste-on-select.

### feature-06 Paste transform engine — done (2026-06-13)

Reshape a clip just before it pastes, with the credential-skip and the runaway-script
abort both real. Detail in `feature-06-paste-transform-engine-detailed.md`. Planning ran
on Opus this round (Fable was unavailable in the session); all other steps Opus per the
user's mid-session routing change.

**What changed.**
- **`TransformEngine` actor** (Core/Transform): 8 PURE-Swift built-ins (trim/collapse,
  strip-rich→plain, smart→straight quotes, JSON pretty/minify, base64 enc/dec, URL
  decode) that never touch JavaScriptCore, plus a user-JS path. The JS runs in a FRESH
  `JSContext` per call with NO host objects added (the whole sandbox is "add nothing":
  no require/fetch/process/fs/net), the input bound as a JS VALUE argument (never
  string-interpolated into source, so a clip can't inject code), and the output
  validated as a string.
- **The watchdog is real.** A ~200 ms abort via `JSContextGroupSetExecutionTimeLimit`
  on a C-API-constructed context group (`JSContextGroupCreate` →
  `JSGlobalContextCreateInGroup` → `JSContext(jsGlobalContextRef:)`). That symbol is
  private (declared only in WebKit's `JSContextRefPrivate.h`), so a new `CJSCPrivate`
  C target re-declares the exact prototype and links JavaScriptCore. A `while(true)`
  script is interrupted and throws in ~0.2 s, proven by a REAL-JSContext test.
- **THE security invariant: a concealed paste is NEVER transformed.** Guarded at three
  layers: `RowMenuModel` hides "Paste with transform" for secret-shaped rows;
  `AppDelegate.paste` guards `!request.concealed` before resolving any transform; and
  `TransformEngine.transformedPaste` returns the ORIGINAL bytes for a concealed request.
  Proven by byte-equality tests. A transformed paste is plain-text-only (the transform
  operated on plain text; rich/image formats are dropped) and `concealed: false`.
- **Transform output never persists** (stored clip stays the original ciphertext;
  transform runs on the decrypted copy at paste time, in memory, never logged).
- **`TransformStore`** (JSON→UserDefaults like SettingsStore): user scripts default
  DISABLED, per-`sourceBundleID` auto-apply rules; resolution (explicit pick → rule →
  none) lives in Core (`TransformConfig.resolve`), unit-tested for precedence.
- **ui-07 menu + hotkey:** the previously-hidden "Paste with transform" submenu now
  lists the built-ins + enabled user scripts; ⌥⌘↩ pastes with the last transform
  (session-only `lastTransformID`, cleared on lock).

**Key invariants later plans must respect.**
- A concealed/secret-shaped request is never transformed (the done-criterion). Any new
  transform trigger reuses the engine guard, never bypasses it.
- The JS sandbox adds NO host objects and binds input as a value. Never `setObject` a
  host bridge onto the context; never `evaluateScript` a string built from clip content.
- The watchdog must stay armed for every JS path. Don't add a JS execution path that
  skips the group/time-limit setup.
- **App Store 2.5.1 (private symbol):** distribution decision recorded in `findings.md`
  and `feature-implementation.md` §4. Recommendation: ship Developer ID / notarized
  (App Sandbox kept, not 2.5.1-gated); if MAS is required, swap to a public-API
  cooperative interrupt behind the engine seam. Don't drop the shim without a
  replacement watchdog.
- The authoring UI (a script manager window) is DEFERRED to a follow-up; the engine,
  built-ins, rules, menu entry, and hotkey ship now.

**Verification.** `swift build` (0 warnings) + `swift test` green: 372 tests (329 → 372:
14 built-ins, 8 real-JSContext sandbox/watchdog incl. the `while(true)` abort, 5+1
concealed/resolve invariant, 6 store, 9 menu model+action). Review
(`copynest-review-changes`): SHIP-WITH-NITS — all four high-risk axes (concealed skip,
no JS injection, real watchdog, C-shim ABI) verified clean; the only finding was the
2.5.1 distribution call-out above (not a code defect). simplify consolidated resolution
into Core + dropped a dead `@Published`.

### ui-08 Menu-bar icon states + rich popover — done* (2026-06-13)

`done*` = code done, built (0 warnings), unit-tested (400), reviewed (SHIP after the
nit-1 fix); **user live pass pending** (the NSStatusItem/NSPopover/badge rendering and
the one-frame capture behavior aren't unit-reachable headless). Also closes the
"menu-bar header count is stale" cross-cutting gap. Detail in
`ui-08-menubar-icon-popover-detailed.md`.

**What changed.**
- **Rich popover replaces the `NSMenu`.** Left-click the menu-bar icon opens an
  `NSPopover` (last clip + one-tap Paste, quick row Pause · Lock · Settings, count
  header, Open history, iCloud status line, About, Quit); right-click keeps a minimal
  fallback `NSMenu` (Open history · Settings · Quit) built with the shared
  `ClosureMenuItem` (ui-07's `RowMenuPresenter` keeps compiling). Click model moved off
  `statusItem.menu` to `statusItem.button.action` (the fix-01 menu-tracking-runloop
  trap is gone). The popover rebuilds from live `paused`/`isLocked` on every open.
- **The popover is a new clipboard-content surface, gated like the panel:**
  (1) the last-clip preview routes through the shared `maskedDisplay` gate — a
  credential/recording last clip renders masked, never plaintext (no new decrypt);
  (2) its backing window gets `sharingType` from `ScreenCapturePolicy` in
  `popoverDidShow` (release `.none`, never hard-coded, so the DEBUG opt-in still works);
  (3) one-tap Paste routes through the SHIPPED gated funnel (`pasteRow` → `deliverGated`
  → Touch ID for secrets → ConcealedType), a locked VM no-ops it.
- **Icon states:** pure `MenuBarIconState` enum + a pure state→SF-Symbol map with
  precedence locked > capturing > syncBusy > updateAvailable > idle; the ~150 ms
  capture pulse uses an injected scheduler seam (pure state, impure timer). sync-busy
  and update-sparkle are modeled but never set true (feature-12 / ui-10 stubs);
  "What's New" hidden until ui-10.
- **Stale-count fix (the cross-cutting gap):** new metadata-only `HistoryQuery.count(now:)`
  (the 7TH `notExpiredCondition` carrier, no decrypt), fed on launch, after every
  capture, and on popover-open; `togglePause` now passes the real count instead of 0.

**Review (SHIP-WITH-NITS → nit-1 fixed).** The reviewer verified all seven security
areas clean. Nit 1 (closed here): `pasteLastClip` resolved the last-clip id via a SECOND
`recent(limit:1)` query after `reload()`, so a credential captured in the microsecond
gap could skip Touch ID. Fixed with `HistoryPanelViewModel.newestRowID` (reads the head
of the SAME `allRows` snapshot `reload()` built), + a regression test. The orchestrator
also added (pre-review) the `onPopoverWillShow → rememberActiveApp` paste-target capture,
so a one-tap Paste auto-pastes into the previously-focused app, not a stale target
(mirrors the panel; the own-pid guard from fix-01 applies). Nit 2 (the one-frame capture
window on popover show, before `sharingType` lands) is the plan's accepted Risk 1: the
masked credential case is immune (no plaintext ever); deferred for v1 with a
pre-built-`.none`-window mitigation noted.

**Key invariants later plans must respect.**
- The popover masks the last clip through `maskedDisplay` and pastes through
  `deliverGated`. Any new menu-bar content surface reuses both, never a raw read/write.
- Seven `notExpiredCondition` carriers now: recent, pasteRequest, fullPreview,
  indexableEntries, attachOCRText, revealContentBypassingMask, count.
- `MenuBarController` can't be constructed under `swift test` (real `NSStatusItem`),
  so menu-bar logic lives in pure seams (`MenuBarIconState`, the pulse scheduler, the
  popover model, `count`) that ARE testable. Keep new logic in those seams.
- `newestRowID` is the single-snapshot last-clip resolver; don't reintroduce a second
  `recent` read for the one-tap Paste.

**Verification.** `swift build` (0 warnings) + `swift test` green: 400 tests (372 → 400:
10 icon-state, 13 popover model incl. masked-last-clip + gated-paste, 4 `count` gate, 1
`newestRowID`). Docs synced (`ui-design.md` §2/§5, `feature-implementation.md` §9), and
the §2 surface inventory's other stale rows (preview pane, recording mask, lock,
transform) brought to shipped reality while there.

### ui-09 Settings sidebar nav — done* (2026-06-13)

`done*` = code done, built (0 warnings), unit-tested (405), self-reviewed (SHIP, no
security surface); user live pass of the sidebar pending. Small shell refactor.

**What changed.** The Settings window moved from a top `TabView` to a
`NavigationSplitView` (sidebar `List` + grouped-form detail), driven by a new pure
`SettingsSection` enum (General · View · Capture · Security · Sync · Keyboard, titles +
SF Symbols lifted verbatim from the old `.tabItem` labels). Selection persists via
`@SceneStorage`, default General. Window widened to ~720pt. ONLY `SettingsView.body`
changed: the six tab body structs, `ViewSettingsControls` (the ui-01 shared view), and
every `$settings` binding are byte-for-byte preserved, so the View-tab/panel-popover
sharing can't drift and no data flow changed. No `AppDelegate` change (the window
derives size from the root frame).

**Verification.** `swift build` (0 warnings) + `swift test` green: 405 tests (400 → 405,
`SettingsSectionTests`: order, titles, symbols, rawValue stability for `@SceneStorage`,
round-trip). Review: SHIP (read the diff; the six bodies and bindings are untouched, the
`detail(for:)` switch keeps each branch one subview to dodge a type-check timeout). Docs
synced (`ui-design.md` §3/§8, `feature-implementation.md` §2/§9). No security surface
(no clipboard content, paste path, or crypto touched).

### ui-10 Update notes — done* (2026-06-13)

`done*` = code done, built (0 warnings), unit-tested (438), reviewed (SHIP after the
project.yml guard-comment nit); user live pass of the What's New window pending. Detail
in `ui-10-update-notes-detailed.md`. Low security surface (bundled notes, no network, no
clipboard content).

**What changed.**
- **Version-compare + decision (pure, the core):** `Version.compare` is numeric per dotted
  component (`1.10 > 1.9`, not lexical; zero-pads; non-numeric → 0), feeding
  `UpdateNotesDecision.evaluate(current:lastSeen:showOnLaunch:) -> (autoShow, badge,
  storeSilently)`. Fresh install (nil lastSeen) NEVER auto-pops and never badges, but
  stores the current version silently, so the first real upgrade is the first pop
  (onboarding greets a first-run user, not a changelog). Opt-out (flag off) → no auto-pop
  but the badge + menu stay until viewed (the done-criterion).
- **`ReleaseNotes` + bundling:** a Codable (versions → {features, fixes}) loaded from a
  bundled `release-notes.json` (features above fixes; v0.1.0 entry shipped). The loader is
  injectable (`init(data:)` for tests) with a production `init()` reading `Bundle.module`.
  The JSON ships on the `CopyNestCore` SPM target via `.process`; project.yml pulls
  CopyNestCore as a package PRODUCT so the resource travels into the .app automatically
  (NO sources entry, which would double-bundle and break `Bundle.module`). A real-bundle
  canary test proves it ships.
- **`lastSeenVersion`** lives in a tiny `UpdateNotesStore` (UserDefaults key
  `ai.copynest.lastSeenVersion.v1`), NOT in AppSettings — it's app-version bookkeeping, not
  a preference (so it won't ride feature-12's iCloud settings sync). `showUpdateNotesOnLaunch`
  IS a preference (AppSettings, default true, three-touch-point pattern).
- **What's New window (form A)** reused for the launch auto-show and the menu trigger;
  viewing writes `lastSeenVersion = current` ON SHOW, then re-feeds the menu bar so the
  sparkle + entry clear. Its OWN close observer (`whatsNewCloseObserver`), separate from
  the Settings one, so one window's close can't clobber the other's Dock-icon restore.
- **ui-08 activation:** `updateState` gained `updateAvailable` (sets the ex-stub → indigo
  sparkle); the popover un-hides "What's New" when set; `Action.whatsNew` dispatches.
  `refreshMenuBarCount` passes `hasUnseenUpdateNotes`, so launch/capture/open/lock/pause
  all feed the real badge.

**Deferred (non-goals):** popover form B and panel banner form C (the window covers both
the auto-show and manual-open need); no remote changelog (bundled only).

**Verification.** `swift build` (0 warnings) + `swift test` green: 438 tests (405 → 438:
17 decision/version-compare incl. `1.10 > 1.9` and fresh-install-no-pop, 9 loader incl.
malformed-degrades + the real-bundle canary, 4 store, 3 settings back-compat). Review:
SHIP; the observer fix is correct (separate restorers), bundling correct, fresh-install
policy correct. Added the project.yml guard comment the review flagged.

**Key invariants later plans must respect.**
- `lastSeenVersion` stays OUT of AppSettings (app-version state, not synced preference).
- A bundled resource read by Core code rides `Bundle.module` on the CopyNestCore SPM
  target; never add it to the app target's project.yml sources (double-bundle trap).
- Version comparisons go through `Version.compare` (numeric), never string `<`.

### ui-12 User notifications + clipboard image capture fix — done* (2026-06-21)

`done*` = code done, clean build, unit-tested (521), simplify pass applied; user live pass of
the badge/popover/banner/Settings pending (UI-verification note in `ui-12-user-notifications-detailed.md`).
This shipped ui-12 plus the screenshot-capture fix that prompted it, with a few deltas from the
original plan, all recorded here.

**The capture fix (the bug that started this).**
- A real clipboard screenshot carries a huge `public.tiff` AND a smaller `public.png`.
  `CaptureCoordinator.handle()` used to `return` (drop the whole capture) on the first oversized
  representation, so retina screenshots never stored. The loop now skips an oversized
  representation and keeps the ones that fit; the oversize advisory fires only when NO image
  representation fits. (`Sources/CopyNestCore/Capture/CaptureCoordinator.swift`)
- TIFF→PNG transcoding for the only-an-oversized-TIFF case is a tracked follow-up, not in scope.

**New setting `captureClipboardImages` (default ON, opt-out).**
- Gates all clipboard IMAGE capture (there is no reliable screenshot-vs-pasted-image signal),
  independent of the folder-watch `screenshotAutoCaptureEnabled`. The gate sits before the size
  check, so a disabled feature emits no oversize/failure notice. New `SkipReason.clipboardImageDisabled`
  (logged, never a notice). Capture-tab toggle replaces the old false "already captured
  automatically" static line.

**The notification subsystem (ui-12).**
- Core, UI-free: `NoticeKind`/`NoticeSeverity`/`UserNotice` (metadata only, no content field),
  pure `NoticeDecision`, `@MainActor NoticeCenter`. `AppSettings.suppressedNotices` persists muted
  advisory kinds; the suppression guard (a permission kind can never be muted) is unit-pinned.
- Three kinds (the plan had two): `oversizedImageSkipped` (advisory, suppressible, req-3),
  `watchedFolderAccessLost` (permission, req from ui-12), and `clipboardCaptureFailed` (permission,
  req-4, fired on a store-write failure or an unreadable image). The req-3 advisory gained a
  "Disable capture" action beyond raise-cap + don't-show-again.
- Surfaces: menu-bar badge (amber advisory / red permission, with precedence), the popover renders
  the `UserNoticeView` card inline, the right-click menu shows a notice row, and the panel shows
  `NoticeBanner`. One `NoticeAction` handler serves the popover card and the banner.
- Deltas from the plan: the popover renders the card inline (not a second NSPopover); a trailing ✕
  is the universal dismiss/Later (no auto-clear-on-view); `clipboardCaptureFailed` is the new
  third kind. `ScreenshotWatcher` gained the `onNotice` callback (stale bookmark + oversized
  watched image) the plan specified.

### ui-11 Custom About + Acknowledgements — done* (2026-06-14)

`done*` = code done, clean build (0 warnings), unit-tested (452), reviewed (SHIP after the
multi-window activation-policy fix); user live pass of the About + Acknowledgements windows
pending. Detail in `ui-11-about-window-detailed.md`. Low security surface (static app
metadata + bundled license text; no clipboard content, no crypto, no network).

**What changed.**
- **The acronym (the load-bearing detail):** `AboutCopy.acronymAttributed()` renders the
  CLAUDE.md §1 promise `Copy Once · Paste Your Needs · Secure and Trust` from an explicit
  run list; the bold runs spell the literal `COPYNeST` — sixth letter the LOWERCASE `e` from
  "Ne**e**ds", NOT `COPYNEST`. A test reconstructs the plain text (== the promise) AND the
  bold concatenation (== `COPYNeST`) AND asserts exactly 8 bold runs, so a stray or missing
  emphasis fails even if the strings coincidentally lined up.
- **Custom About window** replaces `orderFrontStandardAboutPanel`: a retained NSWindow
  hosting `AboutView` (icon, name, version line, tagline, the acronym, a one-line security
  statement, two button rows, copyright), built once and reused. Buttons: Website / Source
  (`NSWorkspace.open` placeholder URLs), License + Acknowledgements (open the bundled-text
  reader), What's New (the existing `showWhatsNew()`). Check-for-Updates is omitted (no
  network updater).
- **Acknowledgements reader** (`AcknowledgementsView`) lists `Acknowledgement.all` and shows
  each full license text, scrollable and selectable. GPL compliance is the point: the app's
  own GPL v3 plus both dependency licenses (GRDB MIT, KeyboardShortcuts MIT) all ship and are
  viewable from the running app.
- **Bundling:** the three license `.txt` files ride the `CopyNestCore` SPM target via
  `.process` (NO project.yml sources entry — the ui-10 double-bundle trap), read through an
  injectable `LicenseTextLoader` mirroring `ReleaseNotesLoader`'s three-init shape. A
  real-bundle canary asserts each text ships with its signature substring.
- **Multi-window activation policy (review fix):** all four windows that flip the app to
  `.regular` (Settings, What's New, About, Acknowledgements) now share
  `restoreAccessoryUnlessOtherPolicyWindowVisible(closing:)` — restore `.accessory` only when
  no OTHER policy-window is still visible, excluding the just-closing one (willClose fires
  while it's still `isVisible`). Closing one while another is open keeps the Dock icon;
  closing the last drops it. Each window keeps its OWN close observer (the ui-10 own-observer
  invariant is untouched).

**Deferred (non-goals):** the placeholder Website/Source URLs (`copynest.ai`,
`github.com/copynest/CopyNest`) are `TODO(ship)` — for a GPL app the Source button must point
at the real public repo before any distribution (release-checklist gate, not a dev gate).

**Verification.** Clean `swift build` (0 warnings) + `swift test` green: 452 tests (438 →
452: 6 AboutCopy incl. the acronym exactness + version-line formatting, 8 Acknowledgements
incl. model order + injectable loader + the real-bundle canaries). Review: SHIP, no
security/GPL/correctness blocker; the one HIGH (multi-window Dock-icon early-restore) was
fixed and verified.

**Key invariants later plans must respect.**
- New policy-flipping windows must restore `.accessory` through
  `restoreAccessoryUnlessOtherPolicyWindowVisible(closing:)` (excluding the closer), and own
  their own close observer — never a shared one (ui-10 clobber bug).
- The About/Acknowledgements path shows only static metadata + bundled license text: keep
  clipboard content, decrypt, and HistoryQuery out of it (that's why it correctly needs no
  screen-capture exclusion).
- Dependency licenses ship via `.process` on CopyNestCore and load via `Bundle.module`; the
  app's own GPL must stay reachable from About → Acknowledgements (GPL compliance).

### feature-07 macOS detect APIs (accessBehavior core) — done* (2026-06-14)

`done*` = code done, clean build (0 warnings), unit-tested (460), reviewed (APPROVE, no
findings); the on-Tahoe ≤50-LOC no-byte-read prototype is the one MANUAL verification still
pending (it can only run on real macOS 26 / a 15.4 dev-preview host, NOT in CI). Detail in
`feature-07-macos26-detect-apis-detailed.md` (SDK-revised). This is a SECURITY feature.

**The SDK reality (why the plan was revised before coding).** The first detailed plan was
written without the SDK headers and modeled the API wrong. This machine has the macOS 26.2
SDK; the real surface is: `accessBehavior` is a SYNCHRONOUS readonly property
(`API_AVAILABLE(macos(15.4))`) with cases `default/ask/alwaysAllow/alwaysDeny`; the three
detection methods (`detectPatterns`/`detectMetadata`/`detectValues`) are ALL async
(`NS_REFINED_FOR_SWIFT` → Swift `async throws`) and pattern/metadata-based, and `detectValues`
READS contents + alerts (the other two don't). The existing synchronous `types()` UTI list is
already the no-read shape-learning channel the markers→denied→classifier funnel runs on.

**What shipped (the sync core).**
- **`PasteboardAccess`** enum (`allow`/`ask`/`deny`/`unknown`, `Sendable`) + a 15.4-gated
  mapper from `NSPasteboard.AccessBehavior`: `.alwaysDeny→.deny`, `.alwaysAllow→.allow`,
  `.ask→.ask`, `.default→.ask` (an UNSET choice must PROCEED, never silently stop capture),
  `@unknown default→.unknown` (a future OS value degrades to proceed, never silently `.deny`).
  AppKit is confined to the mapper edge (`#if canImport(AppKit)`).
- **Seam:** `pasteboardAccess` is a new read-only member on `PasteboardSnapshotting` with a
  protocol-extension default `.unknown`, so every existing conformer and test fake compiles
  UNEDITED. Only `SystemPasteboardSnapshot` overrides it, reading `NSPasteboard.general.accessBehavior`
  behind `if #available(macOS 15.4, *)` (`.unknown` below 15.4 — those OS versions have no
  privacy alert to honor). Review traced the live wiring and confirmed the real app honors
  `.deny` (the default does NOT silently no-op the override).
- **Capture short-circuit:** a new `accessDenied` `SkipReason`; `CaptureCoordinator.handle`
  returns at its FIRST statement when `pasteboardAccess == .deny`, before `types()` and before
  any `data(forType:)`/`string(forType:)` read. `noteSkip` logs reason + UTI only, never
  content. `.allow`/`.ask`/`.unknown` fall through to the unchanged funnel.

**Deferred (feature-07b, recorded below, NOT scheduled):** the async
`detectPatterns`/`detectMetadata`/`detectValues` probe. It's async (the poll tick is sync),
its 11 patterns contain no secret shape (marginal for our classifier model), `detectValues`
reads+alerts, and none of it is headless-verifiable — so it's deliberately out of feature-07.

**Verification.** Clean `swift build` (0 warnings) + `swift test` green: 460 tests (452 → 460:
5 capture cases incl. the `.deny` zero-content-read proof that fails iff the short-circuit is
removed, + `.deny` beating a concealed marker AND a denied source; 3 mapper cases, 15.4-gated
with an `XCTFail` else so they can't pass vacuously). Review: APPROVE, no findings; confirmed
no poller busy-loop (the poller advances `lastChangeCount` before the tick, so a `.deny` clip
is handled once per real copy, not once per poll).

**Key invariants later plans must respect.**
- `.alwaysDeny` is the HARDEST stop: read `pasteboardAccess` (sync, no byte read, no alert)
  first, skip before any content read. Never weaken this to a post-read check.
- New `PasteboardSnapshotting` members that touch the OS go on `SystemPasteboardSnapshot` with
  a safe protocol-extension default; the default must PROCEED (`.unknown`-like), never fail
  toward stopping capture or toward reading.
- 15.4+ AppKit symbols compile against the 26.2 SDK but gate at runtime with
  `#available(macOS 15.4, *)`; the deployment floor stays 15.0 (legacy path = `.unknown`).

### feature-08 NaturalLanguage PII tagging (tag-only) — done* (2026-06-14)

`done*` = code done, clean build (0 warnings), unit-tested (475), reviewed (SHIP, no
blockers, two small fixes applied); user live pass of the new "Personal" filter pill +
Settings TTL row pending. Detail in `feature-08-natural-language-pii-detailed.md`. The
model layer was already pre-wired (the PII `ClassifierLabel` cases existed); this built the
EMITTING stage + filter/TTL integration.

**Framework split (the light plan conflated two frameworks).** `NLTagger` `.nameType` does
person/place/org NAMES, not phone numbers or addresses; phone + postal address are
`NSDataDetector` (Foundation) result types. So person names come from `NLTagger`
(`.personalName` only, EN-gated via `NLLanguageRecognizer`), and phone/address from
`NSDataDetector` (`.phoneNumber`→`.phoneNumber`, `.address`→`.postalAddress`). `.email`
stays owned by `FormatMatcher` (runs first, returns early — no double-emit). `.placeName`/
`.organizationName` are EXCLUDED in v1 (noisy: "London"/"Apple", not personal-contact PII).

**What shipped.**
- **`PIITagging` seam** + real `SystemPIITagger` (the only NaturalLanguage/NSDataDetector
  surface; mirrors the `ScreenRecordingDetector` live-edge/pure-decision split). `NSDataDetector`
  is a `static let try?` that degrades to a no-op on a malformed mask (no crash); reused for
  matching (thread-safe for read-only `enumerateMatches`).
- **Classifier stage** injected via `pii: PIITagging = SystemPIITagger()` (DEFAULTED, so every
  existing `Classifier()` call site — incl. the one production site `AppDelegate.swift:132` —
  compiles unedited and is on-by-default). The stage runs AFTER entropy, before `.none`, caps
  input at 8 KB (`String(text.prefix(8192))`, O(cap) not an O(n) `count` walk), emits rule
  `.tag` ONLY.
- **`PrimaryType.personalInfo`** derived from PII labels at the credential-derivation point
  (`isCredentialShape` checked FIRST, then `isPII` — credentials always win). Makes the clip
  filterable (the "Personal" pill; filter/count are PrimaryType-keyed, data-driven) and gives
  it the default `.days(7)` category TTL. Row indicator teal + `person.text.rectangle` icon.
  Nothing is auto-dropped.

**Scope it shipped as: TAG-ONLY.** Two earlier ledger notes (feature-01 invariants;
feature-09 OCR) had punted MASKING-policy decisions to "feature-08" (mask SSN/IBAN/email in
preview? OCR single-token entropy-fallback?). feature-08 deliberately did NOT take them — it
tags, it does not redact or mask. Those decisions stay OPEN as **feature-08b** (gaps section).
So today: an SSN/IBAN clip files under `.text` (not PII, not masked); an email tags
`.personalInfo` but previews in plaintext like any non-credential row. Only credentials mask.

**Security.** Runs on the SAME decrypted text the classifier already sees, fully on-device
(NaturalLanguage + NSDataDetector, no network, no new permission/entitlement, no telemetry);
the detection text is never logged (only labels/PrimaryType, and a stored PII clip never hits
`noteSkip`). PII labels land in cleartext metadata columns (the documented posture until
feature-10/SQLCipher); they're a low-sensitivity category flag (a name/phone/address is
PRESENT), not the PII text. All three APIs are far below the 15.0 floor — no `#available`.

**Verification.** Clean `swift build` (0 warnings) + `swift test` green: 475 tests (460 → 475:
10 fake-tagger `ClassifierPIITests` incl. stage-ordering 0-call proofs + the 8 KB cap proof +
credential precedence + no-auto-drop, 5 drift-tolerant real-tagger `SystemPIITaggerTests`
contains-only). Review: SHIP. Fixes applied: de-fragilized the pre-existing
`testPlainProseIsNotFlagged` (it ran the real default NER and asserted strict emptiness — now
injects a `NoopPIITagger`), and clarified the `isPII` v1-scope doc-comment.

**Key invariants later plans must respect.**
- PII is TAG-ONLY: rule `.tag`, never drop/mask/shortTTL, never promote to `.credential`
  (`isCredentialShape` precedence). Do not silently change this to masking — that's feature-08b.
- New classifier detectors that touch the OS go behind the `PIITagging`-style seam with a
  defaulted real impl, so `Classifier()` call sites and headless tests stay stable.
- Real-OS-model assertions are drift-tolerant (`contains`-only, never set-emptiness); a strict
  emptiness assert on the default `Classifier()` is now a live-NER assert and will flake.

### feature-11 Secure Enclave key wrap — done* (2026-06-14)

`done*` = code done, clean build (0 warnings), unit-tested (493), reviewed (one HIGH +
two LOW found, HIGH and one LOW fixed); the permanent persisted SE key is the one MANUAL
signed-app verification pending (it cannot run under `swift test`/`make run` — see below).
Detail in `feature-11-secure-enclave-detailed.md` (probe-revised). The most security-critical
change in the project: how the master encryption key is stored.

**Probe findings that shaped it.** A live SE probe on the build host (Apple silicon) settled
two things: (1) ECIES wrap/unwrap of the 256-bit master key works exactly (32 B → 113 B,
round-trip); (2) a PERMANENT SE key (`isPermanent: true`) CANNOT be created from a `swift
test`/unsigned/ad-hoc binary — it returns `-34018 errSecMissingEntitlement` (ad-hoc claiming
`keychain-access-groups` gets SIGKILLed by AMFI). So the real persisted SE key is signed-app
only; the transient-key crypto + the migration/fallback LOGIC are headless-testable.

**What shipped.**
- **`SecureEnclaveKeyWrap`** (the only `SecKey…` edge): a permanent, non-extractable SE P-256
  key (`kSecAttrTokenIDSecureEnclave`, `.privateKeyUsage` ONLY — silent unwrap, NOT the
  Touch-ID lock, which is feature-05; `WhenUnlockedThisDeviceOnly`), ECIES
  (`.eciesEncryptionCofactorVariableIVX963SHA256AESGCM`): wrap with the public key, unwrap
  inside the enclave. Behind a `KeyWrapping` protocol (injectable, mirrors
  `ScreenRecordingDetector`). `SecureEnclaveProbe.isAvailable()` = a transient-key probe.
- **`SecureEnclaveMasterKeyStore`** (a NEW `MasterKeyStoring` conformer) persists ONLY the
  wrapped blob + `keyID`. Migration is idempotent and `keyID`-PRESERVING: raw → wrap →
  storeWrapped → delete-raw-LAST (crash-safe) → return the same `(key, keyID)`, so `CryptoBox`'s
  AAD and every existing sealed row are unchanged.
- **`MasterKeyStoreFactory.make()`** picks the SE store on SE hardware, else the existing
  `KeychainMasterKeyStore` (software, unchanged). AppDelegate swaps its one construction line.
- **Runtime fallback (review-corrected, the subtle part):** the SE store falls back to the
  software store ONLY on the create/migration paths when the permanent key can't be made
  (`-34018`/`errSecUnimplemented` — i.e. unsigned `make run`/`swift test`, so the smoke run
  still works). The steady-state (wrapped-present) unwrap THROWS LOUD on failure and never
  mints a new key — the review caught that a broad fallback there would silently orphan
  SE-wrapped history and downgrade to an unwrapped key at rest.

**Verification.** Clean `swift build` (0 warnings) + `swift test` green: 493 tests (475 → 493:
12 fake-provider store cases incl. keyID/AAD continuity, raw-deleted-last crash safety, the
`-34018`/`errSecUnimplemented` fallback, non-fallback-error propagation, and the new
steady-state-unwrap-throws regression; 2 factory; 3 availability-gated transient-SE crypto,
residue-free). Review: SHIP after the HIGH fix. No key material is ever logged (the one new
log is `type(of:)` only).

**Open / follow-on (NOT done here).**
- **MANUAL signed-app gate:** verify the permanent SE key + the `keychain-access-groups`
  access group behave correctly under the App Sandbox in the provisioned `.app`, and that the
  software fallback works on a non-SE Mac. Cannot be CI'd.
- **SE-key-loss = data-loss (product decision):** a Keychain reset / Erase-All-Content / new
  machine makes the wrapped master key unrecoverable — same device-bound property the raw key
  already had, but worth a decision: optional user-passphrase escrow? This pairs with the
  planned iCloud sync (key portability). Tracked, not scheduled.
- **`rotate()` latent (LOW, review):** `rotate()` on an SE store that already holds wrapped
  history still falls back to software on an SE fault (downgrade). No production caller fires
  it mid-history today; revisit when a "Rotate encryption key" UI lands (re-wrap under the SE
  key, don't silently fall back).
- **NIT:** `isAvailable()` mints+discards a transient SE key per call; could cache.

**Key invariants later plans must respect.**
- The master `keyID` is `CryptoBox` AAD: NEVER change it except via `rotate()`, or every sealed
  row becomes undecryptable. Migration must stay keyID-preserving.
- Once a WRAPPED item exists, a failed unwrap must FAIL LOUD — never fall back to minting a new
  key (silent history loss + at-rest downgrade). Software fallback is for create/migration only.
- The SE wrap is silent (`.privateKeyUsage`, no biometric); the Touch-ID gate is feature-05's.

### feature-15 Generic notice engine (actions as data) — done (2026-06-27)

First plan of the notice rebuild (F15 → F16 → ui-18 → ui-19). Rebuilds the ui-12 /
extra-04 notice core into a generic, data-driven engine with a four-state lifecycle.
Detail in `feature-15-notice-engine-detailed.md`. Scope was Core + the model + the
badge-source change; the cross-surface rendering is ui-18, the log store is feature-16.

**What changed.**
- **`NoticeAction` moved from CopyNestUI to CopyNestCore** (`Notifications/NoticeAction.swift`),
  gained `.later`, became `Hashable`. It stays THE dispatch contract `AppDelegate.handleNoticeAction`
  switches on. New Core types `NoticeActionRole` and `NoticeActionDescriptor` (id + title + role,
  never a closure, so Core stays UI-free). `UserNotice.actions` computes the button list as DATA
  from `kind` + `detail` (the per-kind switch that used to live in `NoticeActionButtons`).
- **Four-state lifecycle** (`Notifications/NoticeLifecycle.swift`): Active / Snoozed ("Later") /
  Closed (✕) / Resolved. Active/Snoozed/Closed are stored in `NoticeCenter` as one
  `@Published private(set) var entries: [NoticeEntry]`; **Resolved = entry removal** (survives only
  in the log). Transitions: `snooze` (→snoozed, keeps it listed, clears badge), `dismiss` (✕→closed,
  drops from listed, stays in inbox), `suppress` (advisory-only mute, the one writer of
  `suppressedNotices`), `resolve` (remove from every slice). `post` re-arms a snoozed/closed entry
  back to active (logs `.reTriggered`); a repeat while active logs `.posted`.
- **Three slices in `NoticeDecision`** (pure): `badge` (Active only), `listed` (Active ∪ Snoozed),
  `inbox` (all live). The menu-bar badge now derives from the Active slice ALONE
  (`MenuBarController.updateState` gained a `badgeSeverity:` input distinct from the surfaced
  `notice:`), so a snoozed/closed notice no longer lights the icon.
- **`onLog: ((NoticeLogEvent) -> Void)?` seam** on `NoticeCenter`, fires a metadata-only
  `NoticeLogEvent { notice, transition }` on post + every transition/dispatched action.
  feature-16 wires `noticeCenter.onLog = logStore.append`; neither side imports the other.
  feature-15 ships it wired to a content-free `os.Logger` stub.

**Key decisions / invariants later plans must respect.**
- **`onLog` is the feature-16 seam.** One event per post/transition/action, in dispatch order, so
  the log reconstructs the exact sequence. The payload is a value type (`NoticeLogEvent`) carrying a
  metadata-only `UserNotice` + a `NoticeTransition` (`.posted/.reTriggered/.opened/.snoozed/.closed/
  .suppressed/.resolved/.action(NoticeAction)`). `.opened` is defined but unfired until ui-18 wires
  click→popover.
- **The slices are what ui-18 consumes:** badge = `badgeSeverity` (Active), menu row + history banner
  = `listed` / interim `primaryListedNotice`, popover inbox = `inbox` (entries, so ui-18 styles
  snoozed/closed differently). The interim single-card rendering still uses `primaryListedNotice`,
  so until ui-18 the ✕ acts on that one notice (closes it: drops from listed, clears badge).
  `badgeNotice(for:)` is public but unused, staged for ui-18.
- **Release blockers preserved + re-pinned:** only `suppress` writes `suppressedNotices` and only for
  `isSuppressible` (advisory) kinds; `snooze`/`dismiss`/`resolve` never write it; a permission kind
  can never be muted. `UserNotice` and `NoticeLogEvent` carry metadata only (no content field). Core
  Notifications import only Foundation/Combine.

**Review.** `copynest-review-changes` → SHIP, no blocking findings. Reviewer re-derived all four
invariants from control flow (traced that `suppress(.watchedFolderAccessLost)` returns before any
write), confirmed Swift 6 concurrency correctness (`onLog` main-actor-isolated; `$entries` observer
re-reads off `self` after the main hop), and that scope held (`NoticeActionButtons` switch untouched,
no `LogStore` import). Five coverage gaps it named (the `noteAction` / `disableFolderWatching` /
unknown-id-noop / repeat-post-while-active / listed-precedence onLog paths) were backfilled; one stale
`NoticeDismissButton` comment ("re-posts next launch" → "closes, re-triggers on next post") fixed.

**Docs.** New `docs/components/notifications-arch.md` (engine architecture, lifecycle state diagram,
per-kind action table, transition matrix) + components index; `design.md` §6, `feature-implementation.md`,
and `ui-design.md` §16 updated to mark the engine shipped and the surface rendering ui-18 (planned).

**Verification.** `swift build` + `swift test` green: **564 → 590** tests (+26; the security/lifecycle/
slice/onLog matrix from the detailed plan §5 plus the five coverage backfills). Security tests were
seen RED first (the suppress guard removed → permission kinds entered the set → fail → guard added).
No live UI pass needed here: there is no new interactive surface yet (the visible snooze/close/
re-trigger behavior arrives with ui-18 and gets its live pass there). No commit yet (awaiting go-ahead).

### ui-18 Notice rendering across surfaces — done* (2026-06-27)

Second plan of the notice rebuild. Renders the feature-15 engine across every surface from
DATA and completes the notification system (F15 + ui-18). Detail in
`ui-18-notice-rendering-detailed.md`. `done*` = code + tests + review done, user live UI pass
pending (no automation run, per the standing preference).

**What changed.**
- **The per-kind `NoticeActionButtons` switch is gone**, replaced by a `ForEach(notice.actions)`
  loop styled by `NoticeActionRole` via a pure `noticeActionStyle(for:)` map
  (`.primary`→prominent, `.standard`→bordered, `.destructive`→red, `.cancel`→de-emphasized for
  "Later"). The ✕ (`NoticeDismissButton`) stays separate chrome. Adding a NoticeKind now needs
  only its `actions` data, no view edit.
- **Each surface reads its own slice:** badge ← Active (already wired in F15 as `badgeSeverity`),
  panel banner + right-click fallback menu ← `listedNotices` (Active ∪ Snoozed), popover ← `inbox`
  (entries, so snoozed/closed are dimmed with a lifecycle pill). The `$entries` observer feeds
  each surface its slice.
- **Dispatch widened to per-notice** `(NoticeAction, UserNotice)` / `handleNoticeAction(_:on:)`.
  This removed `currentFolderNotice()` and **fixed a latent two-folders-lost bug**: with two folder
  notices, both banners' Grant/Stop acted on the last folder; now each button carries its own
  notice, so Grant/Stop/Later/✕ hit the exact folder.
- **Click → popover, no auto-dismiss:** a body tap opens the popover focused on that notice
  (`openPopover(focusing:)` + `ScrollViewReader`) and fires a new `NoticeCenter.noteOpened` →
  `.opened` transition that changes NO state (badge stays lit, stays listed). A click can never
  silence a notice.
- **Truncation:** compact surfaces (banner, menu) truncate the label tail with the full text in a
  `.help` tooltip; the popover shows full labels. The decision routes through
  `NoticeSurfaceDensity.truncatesLabels` (wired into the views after review found the enum was
  test-only, so the truncation decision is now unit-pinned).
- **HTML mock:** added a de-emphasized "Later" to the ADVISORY popover card in `gallery.html`
  (hand-edited) and in `build-design.py`'s `ntf_adv_pop`, then regenerated `ux-design.html`.

**Key decisions / invariants later plans must respect.**
- **ui-19 reuses this exact `notice.actions` loop** for a logged notice, additionally disabling the
  action the user already took. The role→style map and the truncation seam are shared.
- **No suppress affordance for a permission kind on ANY surface** falls out of the data
  (`UserNotice.actions` omits `.suppressAdvisory` for permission kinds); the Core `suppress` guard
  is the second layer. No per-kind UI `if`.
- `primaryListedNotice` stays in Core but is now read by no surface (each reads its slice).
- All labels/tooltips are metadata only (folder display name, byte cap); no content, no masking,
  no capture exclusion needed on these surfaces.

**Review.** `copynest-review-changes` → SHIP. Re-derived the four invariants from control flow
(a permission notice renders Grant/Stop/TurnOff/Later + ✕, no "Don't show again"; `noteOpened`
touches no entry; per-notice dispatch targets the exact folder). One nit fixed before this entry:
the vacuous `NoticeSurfaceDensity` test (the views truncated via a raw `compact: Bool` that never
consulted the enum) was closed by threading the enum into the views, so `testCompactDensityTruncates`
+ a new `testViewDensityRoutesToTruncationDecision` now pin the real decision. Process note from the
reviewer: feature-15 is uncommitted in the same tree, so a commit here bundles both unless staged
separately (intend two focused commits: F15 engine, then ui-18 rendering).

**Docs.** `docs/components/notifications-arch.md` gained a "Rendering across surfaces (ui-18)"
section (role→style table, slice→surface routing table + mermaid, click→popover, per-notice
dispatch); `ui-design.md` §2/§16 and `feature-implementation.md` §10 flipped ui-18 to shipped.

**Verification.** `swift build` + `swift test` green: **590 → 607** (+17; role/truncation/slice/
dispatch/noteOpened headless tests). Headless tests seen RED first: the role→style map (stubbed to
one style) and `noteOpened` (stubbed no-op). **User live pass pending** (checklist in the detailed
plan §"User live checklist"): advisory + permission notice render; Later clears the badge but stays
listed (Snoozed in the inbox); ✕ leaves the banner but stays Closed in the inbox; retrigger
re-lights the badge; a body click focuses the popover without dismissing; the permission notice
shows no "Don't show again"; and the regenerated `ux-design.html`/`gallery.html` §16 advisory card
shows the new "Later" button.

### feature-16 Notice + app log store — done (2026-06-27)

Third plan of the notice rebuild. A metadata-only activity log persisting the important app
actions plus every notice transition, backing the future Settings ▸ Logs view (ui-19). Core,
UI-free. Detail in `feature-16-notice-log-store-detailed.md`. Backend only, so no `*`: the
visual end-to-end check happens when ui-19 renders the log.

**What changed.**
- **New `Sources/CopyNestCore/Logging/`:** `LogLevel` (Comparable, String-raw; floor is `>=`),
  `LogSource` (`.notice`/`.app`), `LogEntry` (id/timestamp/level/category/source/kind?/action?/message,
  custom Codable: action via a stable `logToken`, kind via rawValue), `LogRetentionPolicy`
  (build-keyed, INJECTED), `AppLogging` protocol + `AppLog` forwarder + `NoopAppLog`,
  `LogMessage` (pure content-free message builders), and `LogStore`.
- **`app_log` GRDB table via a v3 ADDITIVE migration** in ClipStore's existing single migrator
  (same DB; plaintext at rest is correct because every column is metadata, and SQLCipher/feature-10
  covers it for free later). Columns id/timestamp/level/category/source/kind?/action?/message + a
  timestamp index. Append-only, newest-first reads.
- **Build-keyed retention + level floor enforced at WRITE:** DEBUG keeps ~2,000/90d down to `.debug`;
  RELEASE keeps ~500/30d floored at `.info` (a `.debug` line is dropped before INSERT). The policy is
  injected, so both floors are testable without depending on the test's build config. Purge (age then
  count, injected clock) rides the existing capture-commit + panel-open cadences.
- **Two ingress paths.** (1) `noticeCenter.onLog` replaces feature-15's os.Logger stub; the entry is
  STAMPED SYNCHRONOUSLY on the main actor in transition order before each append `Task`, so
  near-simultaneous transitions keep order. (2) An injected `AppLog` shim feeds app-action lines from
  the capture/paste/security/settings/startup paths.
- **App-action instrumentation:** capture stored/skip lines ("Copied 4 bytes from VS Code · text",
  "Skipped copy from 1Password · concealed marker"), screenshot detection, paste/copy, purge,
  lock/unlock/reveal/recording-mask/key-unwrap, migration, and lifecycle (launch with version, ` ·
  debug` suffix + a DEBUG `Debug flags: …` line listing the screen-capture opt-in and pasteboard
  -privacy preview states). EVERY settings change is logged from ONE choke point:
  `AppDelegate.update(settings:)` (the sole `settingsStore.save` caller) calls
  `AppSettings.changeMessages(since: old)`, a pure per-field diff; launch hydration sets `settings`
  directly so it stays silent.

**Key decisions / invariants later plans must respect.**
- **METADATA ONLY (release blocker).** A capture line carries source app + PrimaryType + byte size +
  filenames; a credential paste line carries NO size (a length is a content signal). The payload /
  preview / image bytes / decrypted text / OCR / PII strings are NEVER read for the log. The notice
  path is content-free by construction (UserNotice has no content field). Pinned by the no-content
  tests (capture + paste a secret yields only shape, never the token), seen RED first.
- **ui-19 read/clear/export API:** `LogStore.recent(limit:source:minLevel:) async -> [LogEntry]`
  (newest first; the level filter can't drop below the build floor since nothing below it was written),
  `clear() async` (empties, adds no row), `export() async -> Data` (metadata-only ISO-8601 JSON).
  `LogEntry` exposes id/timestamp/level/category/source/kind?/action?/message for the timeline,
  filters, and the per-notice lifecycle pill. Store built with `policy: .current` over
  `ClipStore.dbQueue`.
- **Settings-logging is self-defending now:** a Mirror field-count tripwire
  (`testAppSettingsFieldCountTripwireForChangeLogging`, locked at 29 stored properties) trips if a
  field is added, forcing an update to `changeMessages` + the coverage test. `suppressedNotices` is the
  one deliberate exclusion (the notice trail already logs those).
- **No history-clear line yet:** `ClipStore.deleteAll` has no call site (panic LOCKS, no clear today),
  so "Panic: history cleared" is forward-declared; the lock path logs a lock line. When feature-14
  (move-to-secure) or a real panic-clear lands, add their lines via the AppLog shim (see the doc pass).

**Review.** `copynest-review-changes` → SHIP, no blocking findings. Reviewer traced a credential end
to end through capture and paste (only shape reaches `app_log.message`), confirmed the floor is at
write from the injected policy, the v3 migration is additive and cannot rewrite v1/v2, the GRDB queue
serializes LogStore + ClipStore writes (no race), and the settings observer covers all 29 fields from
the one choke point. Two coverage gaps it named were closed: the reveal-credential security-event log
and the manual every-field guarantee (now the Mirror tripwire). Nits left as-is: per-capture purge is
slightly eager (cheap with the index); the `id DESC` tiebreak is random-UUID (timestamps carry order;
a monotonic column only if ui-19 needs strict ordering).

**Docs.** New `docs/components/logging-arch.md` (type inventory, schema + migration, retention/floor
table, the two ingress paths + mermaid, the onLog→LogEntry transition table, the app-action message
catalog, the metadata-only security section); `design.md` §7.7 + §0.5 and `feature-implementation.md`
flipped feature-16 to shipped (ui-19 still planned).

**Verification.** `swift build`, `swift build -c release`, and `swift test` all green:
**607 → 641** tests (+34; no-content, level-floor under both injected policies, retention ring-buffer
under injected clock, the 8 onLog transition mappings + action-token round-trip, settings every-field
+ the tripwire, reveal-log, clear, export). No commit yet (awaiting go-ahead).

### ui-13 Permissions settings — done* (2026-06-27)

A consolidated **Settings ▸ Permissions** section that lists every capability CopyNest
uses, shows each one's live status, and either toggles it (app-managed) or deep-links to
System Settings (system-managed). No new entitlement, no new TCC permission: the pane
surfaces and consolidates what already exists.

**Shape.** New `SettingsSection.permissions` at **index 6** (between `.keyboard` and
`.logs` — inserted, not appended, because two guard tests pin `.logs` last and the
first-six raw values). A headless `@MainActor PermissionsViewModel` mirrors `LogsViewModel`:
injected probe closures (accessibility via `AXIsProcessTrusted`, clipboard via the
15.4-gated `PasteboardAccess`, login-item OS state, folder health, settings snapshot,
request-prompt, openURL, `AppLogging` defaulting to `NoopAppLog()`) feed `@Published` live
statuses, and pure static builders produce the four grouped row sets so the row/status/
deep-link logic is unit-testable with no live OS. `PermissionsTab` is the dumb view.

**Four groups.** App-managed (launch at login, watched-folder health, auto-paste, image
capture, Touch-ID reveal, ignore list); System-managed (Accessibility, clipboard access
15.4+ — status + "Open System Settings…", no in-app grant); Always-on/informational (App
Sandbox, Keychain + Secure Enclave, screen-capture protection, screen-recording detection);
Not-in-use-yet (network/CloudKit/app-groups, inactive until F12). The Accessibility status
block moved out of `GeneralTab` into here; folder LIST editing stays in Capture (the pane's
folder row deep-links there).

**Honesty fix (review Medium).** The launch-at-login row's status follows the live OS
login-item read, not the stored flag, so OS/flag drift (user removes the login item in
System Settings mid-session) surfaces as toggle-on + an attention pip. Pure-mirror toggle
rows (auto-paste, image capture, Touch-ID) carry no status pip — a pip now always means a
live read the toggle doesn't already convey.

**Logging.** Two metadata-only `AppLog.info("permissions", …)` lines (System Settings
deep-link opened; a detected grant/revoke on status refresh, with the first read a silent
baseline). App-managed toggles are already logged by the `changeMessages` observer, so no
double-logging.

**ui-15 depends on:** the deep-link seam `AppDelegate.openSettings(to: .permissions)`, which
writes `SettingsSection.selectionDefaultsKey` (`"settings.selectedSection"`) then opens the
window; and the public `SettingsSection.permissions` (rawValue `"permissions"`). Both the
enum and the key constant are now public for cross-module use.

**Verification.** `swift build` and `swift test` green: **667 → 691** tests (+24; the 4
section-enum guards P1-P4 and 20 `PermissionsViewModel` tests — group membership, each
`PasteboardAccess`→status mapping, login-item-reads-OS-truth, the launch-at-login drift
case, refresh recompute, first-read-silent baseline, grant/revoke/clipboard detect-once,
deep-link target + open-logs, ignore count, the no-content/no-new-field guard). Reviewed:
approve, no security findings; the Medium honesty gap and two folder-button nits fixed.

### ui-15 Defer first-launch permission prompts — done* (2026-06-28)

CopyNest now launches with NO macOS permission dialog. The two launch-time prompts a
clipboard manager trips were removed: the Screen Recording probe and the clipboard
content read under the undecided per-app choice.

**Screen Recording.** `ScreenRecordingDetector` gained an injectable `preflight`
(`CGPreflightScreenCaptureAccess()`, never prompts) and `windowListProvider`. `start()`
now returns `Bool`, is idempotent, and guards on the preflight BEFORE touching the window
list, so a denied state never probes `CGWindowList` (no prompt). Bootstrap no longer starts
the detector; it starts on first panel open (`attemptStartRecordingDetector`) and stops on
hide. If the mask is wanted but ungranted, `screenRecordingNeeded` is posted instead of
probing. The window `sharingType = .none` exclusion is independent and stays on, so
deferring the detector never exposes panel content.

**Clipboard (15.4+ only).** New content-free skip reason `CaptureCoordinator.SkipReason.
accessUndecided`. Under `accessBehavior == .ask` the coordinator defers: it reads nothing,
posts `clipboardAccessNeeded` (edge-triggered via `clipboardAccessBlocked`), and returns.
It reads contents only under `.alwaysAllow`. The gate sits AFTER the type-only marker /
denied-source checks (a concealed copy under `.ask` still skips for its marker, no spurious
nag) and BEFORE the first content read. Below 15.4 (`.unknown`) behavior is byte-for-byte
unchanged. An `onClipboardAccessResolved` callback fires once on the flip out of `.ask`
(grant or deny), wired to `resolvePermission(id:)`.

**Notices + actions.** Two new `.permission` NoticeKinds (`clipboardAccessNeeded`,
`screenRecordingNeeded`), NEVER suppressible (the release-blocker suppress guard rejects
them; pinned by K1/D2/D3). One metadata-only `Detail.permissionNeeded(capability:)` with a
content-free `PermissionCapability` tag. Three new NoticeActions — `reviewPermissions`
(deep-links to the ui-13 Permissions pane via `openSettings(to: .permissions)`),
`grantClipboardAccess` (one user-initiated read so the OS prompt appears on click),
`openScreenRecordingSettings` (System Settings) — declared in Core, dispatched in
`AppDelegate.handleNoticeAction` so Core stays UI-free.

**Invariant + logging.** `applicationDidFinishLaunching` makes no TCC-triggering call, with
the invariant documented inline. Two metadata-only `AppLog.info("permissions", …)` lines:
the dormant-start decision(s) and the grant resolution(s). The notices log their post /
resolve for free via `onLog`.

**OnboardingView deleted.** The 4-step launch walkthrough demanded permissions up front,
the exact model ui-15 replaces. Confirmed zero references / zero tests, removed.

**ui-13 dependency:** built first (this run), so ui-15 uses the real Permissions-pane
deep-link, not a degraded System-Settings-only fallback.

**Verification.** `swift build` and `swift test` green: **691 → 710** tests (+19; C1
ask-defers-no-read replacing the old testAccessAskProceeds, C3 resolve-once, C4
edge-trigger, C5 below-15.4-unchanged, C6 deny-hard-stop, C7 concealed-under-ask-skips-as-
marker, C8 deny-flip-resolves, S1 preflight-denied-does-not-probe, S2/S3 detector start,
D2/D3/K1 permission-not-suppressible, K2/K3 post-then-resolve, plus the log-mapping arms).
Security review (inline, the subagent was cut off by a session limit): the no-launch-prompt,
consent-gated-read, suppress, and metadata-only invariants all hold; no findings.

### feature-14 Move to Secure reclassify — done (2026-06-28)

Reclassify a stored clip to the Secrets (credential) category IN PLACE, so a user can
escalate something the classifier didn't catch. Core logic; the inline shield / menu item
is ui-17.

**Store.** New `ClipStore.reclassifyAsCredential(id:credentialExpiresAt:now:) -> Bool`: ONE
atomic write that flips `primary_type` to credential and recomputes `expires_at` (unpinned
only; pinned keep their override). It does NOT re-encrypt the payload — the seal AAD is
`id + uti` (category-free), so `content_hash` (the keyed-HMAC dedupe fingerprint) and
`key_id` are byte-identical and the payload still decrypts. One-way: a no-op (false) for a
missing, already-credential, or expired-unpinned row. Not on the `ClipStoring` protocol
(matches `setExpiry`/`setPinned`). No migration (columns exist).

**Seam.** `HistoryPanelViewModel.moveToSecure(rowID:)` -> injected `onMoveToSecure: (UUID)
-> Void` (mirrors `onPin`/`onDelete`); guards on locked / already-credential / gone, clears
`revealedContent`, and (review fix) drops a stale open detail/peek so the pane stops showing
plaintext at once. `AppDelegate.moveToSecure` owns the credential-TTL-from-now compute, the
store write, the search-index drop, the one metadata-only `security` log line, and the
reload. ui-17 calls `viewModel.moveToSecure(rowID:)` and adds no store/crypto path.

**Security (the point of the feature).** After reclassify + reload the row masks in every
surface, is Touch-ID-gated on reveal/paste/copy (via `isSecretShaped`/`shouldMaskPreview`),
and pastes with ConcealedType — all following from the category. The row is dropped from the
in-memory search index, because it was FTS-indexed as plaintext at capture; without the drop
its text would stay searchable (a confirmation-oracle leak). One metadata-only line
`Reclassified a clip to Secret` (no content, no row id), only on a real change.

**Review fixes (security).** Three findings closed: (HIGH) an in-flight OCR completion was
re-indexing a just-secured image row — `attachOCRText` now re-checks the row's current mask
state in the same transaction and returns false, so the caller skips both the OCR-text store
and `indexer.add` (no TOCTOU, no re-leak). (MEDIUM) the detail/peek pane kept rendering the
secured row's plaintext until selection changed — `moveToSecure` now clears the open detail
immediately and `reload()` re-derives it masked. (LOW) the store method now carries
`notExpiredCondition`, so it can't resurrect an expired-unpurged row.

**Verification.** `swift build` and `swift test` green: **710 → 731** tests (+21; reclassify
in place + persists, no-re-encrypt-still-decrypts, content_hash/dedupe unchanged, pastes
concealed, TTL recompute unpinned vs pinned, one-way no-op, now-secret-not-searchable, the
OCR-mid-secure end-to-end leak guard, the detail/peek clear, the metadata-only log). The
guard tests were mutation-checked (8/9/12) and the security tests seen red first. Reviewed:
changes-required findings all fixed.

### ui-17 Inline Move to Secure + Secrets-filter follow — done* (2026-06-28)

The UI on top of feature-14's reclassify engine: two trigger surfaces plus one guarded
view-state line. Adds NO store / crypto / log path — both surfaces converge on the existing
`HistoryPanelViewModel.moveToSecure(rowID:)` intent, so feature-14's single `security` log
line stays one-per-escalation.

**Surfaces.** An inline `lock.shield` "Move to Secure" button in the row action cluster
(now Paste · Pin · Secure · Delete, `HistoryRowView`), wired through a new `onMoveToSecureRow`
closure; and a "Move to Secure" entry in the ⌘. / right-click menu (`RowMenuAction.moveToSecure`,
in the pin/ttl section after Set TTL). Both gate on `!isSecretShaped(row)` — the same
predicate the reveal eye / paste gate / Open-URL use — so a credential or redacted row never
offers the trigger. One-way only (matches the engine's guard); no confirm, no undo (un-mark
is a v1 follow-up).

**Secrets-filter follow.** Inside `moveToSecure(rowID:)`, AFTER the early-return guard:
`if activeFilter != .all && activeFilter != .credential { activeFilter = .credential }`. So
securing a row while filtering a category follows it to Secrets (the user sees where it
went); All and Secrets are left alone, and a no-op (locked / already-credential / unknown)
never moves the filter, because the line sits past the guard. It only changes which rows are
visible — it never decrypts or surfaces masked content. With an active search the reclassified
row is dropped from the in-memory index (feature-14), so it stays unfindable, which is the
secure outcome.

**Verification.** `swift build` and `swift test` green: **731 → 742** tests (+11; menu/shield
gating for non-secret vs secret rows, the route to the intent, the filter-follow from a
category, All/Secrets left alone, and the no-op-no-follow guard placement). Reviewed:
approve, no findings — no new store/crypto/log path, trigger gated one-way, filter-follow
can't leak masked content. Docs (feature-implementation, ui-design, move-to-secure-arch)
synced; a stale "Paste with transform is hidden" doc count was corrected in passing.

### ui-14 Capture-animation by category — done* (2026-06-28)

Per-`PrimaryType` toggles under the existing master "animate on capture" switch, so the user
can mute the menu-bar capturing pulse for categories they don't care about (or, privacy-wise,
mute it for credentials so a password copy produces no pulse).

**Model.** New `AppSettings.captureAnimationCategories: Set<PrimaryType>` (default all nine
cases), additive/back-compat decode copying the `syncedCategories` pattern — a pre-feature
blob loads all-on, so out-of-the-box behavior is byte-for-byte today's. The master stays
`captureAnimationEnabled`. A pure `AppSettings.shouldAnimateCapture(for:) = master &&
categories.contains(type)` (Core, UI-free, the testable decision).

**Seam (security).** `CaptureCoordinator.CaptureHandler` is now `@Sendable (PrimaryType) ->
Void`. The ESCALATED committed type (credential if any token is credential-shaped, else
personalInfo if PII, else the raw type) is computed ONCE before the dedup check and is the
single source of truth: it feeds both `onCapture` sites (fresh insert AND dedup-bump) and the
stored row's `primaryType`. So a re-copied password reports `.credential`, not `.text` — the
light plan's "pass raw `primary` at the dedup bump" would have leaked past a `.credential`
mute. The seam carries ONLY the category enum, never content/preview/bytes.

**Same-visual rule (security).** The pulse looks IDENTICAL for every category. The category is
consumed at the `AppDelegate.handleCaptureCommitted` gate and never reaches `MenuBarController`
(`pulseCapture()` stays parameterless; `MenuBarIconState.capturing` takes no category), so a
distinct "credential captured" pulse a shoulder-surfer could read is structurally impossible.

**UI + logging.** Per-category checklist in Settings ▸ General under the master, greyed when
the master is off. A shared `CaptureAnimationCategoryList.settingsLabel(for:)` de-triplicates
the category labels (also adopted by the TTL and Sync lists; the Sync list now reads
"Personal Info" instead of "Personalinfo"). The new field rides the existing `changeMessages`
observer (count form), field-count tripwire 29 → 30; no new capture-time log line.

**Verification.** `swift build` and `swift test` green: **742 → 758** tests (+16; the predicate
matrix over every PrimaryType, master-off-never-pulses, credential-muted-no-pulse, the
escalated-type on both commit paths, the fixed-visual pin, back-compat all-on, round-trip,
changeMessages coverage + tripwire, the sub-toggle-disabled-when-master-off UI predicate).
Reviewed: approve, no security or correctness findings; the same-visual rule and the
no-re-copied-credential-leak both confirmed.

### ui-16 Screenshot capture toggle in the popover — done* (2026-06-28)

Surfaces the already-shipped `AppSettings.screenshotAutoCaptureEnabled` (folder-watch
screenshot capture) as a switch in the menu-bar popover, so the user can pause/resume it
without opening Settings. The detail step was folded into the build (the light plan was
concrete and the Pause/Resume control was an exact template).

**Shape.** A labeled `.switch` row in `MenuBarPopoverContent` beneath the quick row,
mirroring Pause/Resume: a new `onAction` case `.toggleScreenshotCapture`, a model field
`screenshotCaptureEnabled` fed on every popover open via `updateState(...)`, and a binding
whose `set` ignores its bool and emits the toggle action (AppDelegate flips the persisted
value; the next open re-reads it, so the switch can't drift). `AppDelegate.toggleScreenshotCapture()`
routes through the existing `update(settings:)` choke point (persist + `ScreenshotWatcher`
start/stop + the one settings-observer log line). No new setting, permission, store, or log
line. A clarifying comment (review nit) records that the no-drift property depends on the
action closing the popover.

**Verification.** `swift build` and `swift test` green: **758 → 761** tests (+3; the model
reflects the setting, the binding reads the model per-open, and a flip emits exactly one
`.toggleScreenshotCapture`). Reviewed: approve, no security findings; the cross-surface
re-read is review-verified like Pause/`maskedDisplay`.

### fix-04 / fix-05 / fix-06 Issues-fix batch — done (2026-06-28)

The ten "Issues fix details" items. A concurrent review agent implemented nine of them
(+three extra bugs) directly in the working tree while these plans were being written;
this loop ADOPTED that batch (added the missing coverage, ran the security review,
committed it) rather than re-implementing it. The build started green and stayed green
(761 → 772 → 777 tests).

**fix-04 (8acef59) — security core.** Items 1, 2, 10 + three bugs.
- Item 1: folder-watch is now opt-in (`AppSettings.default` ships
  `screenshotAutoCaptureEnabled: false`, `watchedFolders: []`; decode keeps `?? false`/`?? []`
  so an upgrader who saved folders keeps them). A fresh launch never probes `~/Desktop`, so
  no TCC prompt at startup. This REPLACES the original fix-04 plan idea (defer the folder
  probe via a notice) with the simpler consent-first default.
- Item 2: `ScreenRecordingDetector.requestAccess()` wraps `CGRequestScreenCaptureAccess()`;
  the notice action requests in process first (real dialog + registers the app), falls back
  to the Settings deep-link only when already denied; `applicationDidBecomeActive` and
  mask-off resolve the notice; the detector starts only when a panel is visible.
- Item 10: `LogsViewModel.dispatch` defers the reload onto a Task and `PermissionsTab` uses
  `.task`/deferred refresh, so neither mutates the backing NSTableView mid-callback; the live
  notice is still dispatched synchronously.
- Bugs: capture-failed notice now raised only by `store.insert` (a maintenance throw no
  longer reports a stored copy as failed; the search-index mask gate + purge-before-capacity
  are unchanged); TTL keyed on the committed category; secured-image thumbnail evicted.
- Reviewed SHIP, no findings. Two Low residuals: the in-flight thumbnail re-cache (findings.md)
  and rapid-dispatch double-fetch (pre-existing pattern).

**fix-05 (fad1a5f) — UI surfaces.** Items 3, 5, 6, 7, 8, 9.
- Item 6 (resolved the spec's open question): the popover switch is a MASTER. The decision is
  the pure `AppSettings.togglingScreenshotMaster()` — off turns off both capture gates, on
  re-enables only the permissionless `captureClipboardImages`, never folder-watch. A 6-case
  truth-table test pins the invariant (no state arms folder-watch). This was the one HIGH
  review gap, closed before commit.
- Items 3/5: sidebar pinned to `.navigationSplitViewColumnWidth(190)`; Logs search field given
  a real min-width + layout priority (filtering was already wired). Item 8: full-width
  icon-over-label quick buttons per `ux-design.html` #s1. Item 7: native trailing switch.
  Item 9: Never-Capture empty-state + "Add app…" (stores only the bundle id).
- Reviewed approve. Doc nit fixed: "logged once" → "one line per changed field".

**fix-06 (d2e4694) — notice resolution on disable.** Item 4a, test-first (red→green).
`NoticeCenter.removeResolveAndLog(where:action:)` emits `.action` then `.resolved` per
removed entry; the two disable methods use it, so the Logs pill reads Resolved instead of
Active. `suppress()` still uses the unchanged `removeAndLog`, so a permission kind can never
be muted by this path (pinned by test). Reviewed SHIP.

**fix-07 (next) — surfaced by the fix-06 review.** The Logs "newest row" tiebreak is a random
UUID and `app_log` has no insertion-order column, so two synchronous same-thread events
(`.action`/`.resolved`) can rarely order wrong and leave the pill Active. Migration-free fix:
tiebreak on the SQLite `rowid`. See `fix-07-logstore-deterministic-order.md` and findings.md.

**What later work should know.** Folder-watch is opt-in now (don't assume Desktop is watched
on a fresh install). The screen-recording grant is a real in-process request, so the app
registers in Privacy ▸ Screen Recording after the first "Grant access…". The master capture
switch lives in `AppSettings.togglingScreenshotMaster()` (reuse it; don't re-derive the
on/off logic). Disable notice actions now resolve; any new terminal action that clears a
condition should emit `.resolved` too.

## Work landed outside the plan loop (direct commits, no plan file)

These features shipped on `dev` AFTER ui-12 / feature-11 via direct `feat:` commits,
not through the detail→implement→test→review→commit cycle, so they have no plan file
and weren't logged above. Recorded here so the ledger matches the code. Verified at
HEAD: `swift build` clean, `swift test` green at **564 tests** (was 521 at ui-12).
They predate this doc-sync; the suite was re-run during it but no `copynest-review-changes`
security pass was done on them as part of the loop — flagged below where it matters.

### extra-01 Image preview + thumbnails — done† (commits 9ed0749, c27c0e9)

Image clips render real thumbnails in the list/strip and a full image in the detail
pane, replacing the type-icon-only rendering. `rich` density's "no image thumbnails"
deferral from ui-04 is now closed.

- **`HistoryQuery.imagePayload(for:now:)`** decrypts a row's best image payload (PNG
  preferred over TIFF). It is gated the SAME way as the text reads: `notExpiredCondition`
  (so it's an EIGHTH expiry carrier alongside recent/pasteRequest/fullPreview/
  indexableEntries/attachOCRText/revealContentBypassingMask/count) AND `shouldMaskPreview`
  BEFORE any decrypt, so a secret/expired/masked row returns nil and never reaches
  `crypto.open`. New `ItemDetail.Body.image(Data)` carries the bytes in memory only.
- **VM:** `imageThumbnailCache: NSCache<NSUUID, NSImage>` (bounded, memory-pressure
  evicted) + `thumbnail(for:)`. Decoding is `nonisolated async` (c27c0e9) so large images
  don't block the MainActor and a cache hit skips re-decode on scroll. The thumbnail path
  is gated by the recording mask.
- **UI:** `HistoryRowView`, `DetailPaneView`, and `QuickStripView` render the thumbnail/
  image; non-image rows are unchanged.
- Tests: `HistoryQueryImagePreviewTests` (8, incl. the masking + expiry gates).
- **Security note:** this is a NEW decrypt-for-display surface. It reuses the shipped gate
  ordering (expiry → mask → decrypt), but it has NOT had a `copynest-review-changes` pass
  in the loop. Worth one before release given it touches the decrypt path.

### extra-02 File-name persistence + UTI→extension map — done† (commit 99137e3)

Clips carry a display file name end to end (useful for image/file clips), and UTIs map
to file extensions.

- **Store:** a v2 migration adds a `file_name TEXT` column to `items`; `ClipItem.fileName`,
  `HistoryRow.fileName`, and `ItemDetail.fileName` thread it through insert and both reads.
  Migration follows the existing additive pattern (no rewrite of sealed rows).
- **`PasteboardUTI.fileExtension(forUTI:)`** maps e.g. `public.png`→`png`, `public.tiff`→
  `tiff`. `HistoryRowView.imageDisplayName(for:)` and the strip use it as a fallback when
  no stored name exists.
- Tests: `ClipStoreFileNameTests` (round-trip in recent/detail), `PasteboardUTITests`
  (UTI→extension), plus enhanced SettingsStore/CaptureCoordinator/HistoryPanelLock cases.
- Metadata only (a name + a UTI string), no clipboard content; same cleartext-metadata
  posture as the other `items` columns until feature-10/SQLCipher.

### extra-03 Relative-age display (live boundary refresh) — done† (commit 38a2b41)

Rows show a compact relative age ("now", "5m", "3h", "2d", ">99d") that refreshes itself
at the exact instant the label would change, with no per-second VM polling.

- **Core:** `RelativeTimeFormat.age(of:now:)` and `nextAgeBoundary(of:now:)` (pure,
  unit-tested).
- **UI:** new `RelativeAgeText` view driven by `TimelineView(AgeTimelineSchedule)`; the
  schedule yields only the next boundary instant and terminates at the terminal bucket
  (">99d"). Used by `HistoryRowView` and `QuickStripView`.
- Tests: `RelativeTimeFormatTests` (9), `AgeTimelineScheduleTests` (3). No security surface
  (reads only `captured_at` metadata).

### extra-04 Folder-access grant verification + notice lifecycle — done† (commits 38a2b41, 168327a)

The watched-folder (screenshot auto-capture) access flow now verifies a grant before
clearing its notice, and the ui-12 `watchedFolderAccessLost` notice has a real lifecycle.

- **`FolderAccess.isAccessible(bookmark:)`** tests true readability via
  `contentsOfDirectory` (stricter than `isReadableFile`).
- **`AppDelegate.grantWatchedFolderAccess()`** re-picks a bookmark, verifies it reads,
  and resolves the access-lost notice ONLY on a verified grant (doesn't wait on the
  watcher's async reconcile). New "grant"/"folder-access" log categories (diagnostics
  only, no content).
- **`ScreenshotWatcher`:** `onResolveNotice` callback + `notifiedFolders` set;
  `resolveAccessLost(_:)`/`postAccessLost(_:reason:)`; auto-resolves when a folder recovers
  access or is dropped from settings, and clears all when screenshot capture is disabled.
- Tests: enhanced `ScreenshotWatcherTests` (folder notice lifecycle), `FolderAccessTests` (3).
- NOTE: commit 168327a's message also claims "screenshot auto-capture toggle" and "move to
  secure"; the toggle it refers to is the existing Settings-tab `screenshotAutoCaptureEnabled`
  control, and the "move to secure" code never landed (see feature-14 below). The commit's
  real new code is this folder-notice lifecycle plus the plan files for feature-14/ui-14/
  ui-15/ui-16/ui-17.

## Planned, not yet started (in the table as todo)

No code yet; here so the ledger is self-describing. Each links to its plan file.

- **feature-14 Move to Secure** (`feature-14-move-to-secure-reclassify.md`) — reclassify a
  stored clip to `.credential` in place (mask it, recompute the credential TTL from now,
  keep its row position). Needs `ClipStore.setPrimaryType` + a `moveToSecure(rowID:)` intent;
  the ciphertext/HMAC must stay byte-identical (only `primary_type`/`expires_at` change).
  Confirmed NOT implemented at HEAD (no `setPrimaryType`, no `moveToSecure`, RowMenuModel has
  no Move-to-Secure entry). It's the engine behind the hidden ui-07 menu item and the ui-17
  shield.
- **ui-13 Permissions settings** (`ui-13-permissions-settings.md`) — a consolidated
  permissions section in Settings (status + System Settings deep-links). The Accessibility
  block in the General tab exists, but there's no `SettingsSection.permissions` / dedicated
  pane.
- **ui-14 Capture-animation by category** (`ui-14-capture-animation-by-category.md`) —
  per-`PrimaryType` icon-pulse toggles under the master animation switch. Only the master
  `captureAnimationEnabled` (ui-12) exists; `CaptureHandler` is still `() -> Void` (no
  category), no per-category set.
- **ui-15 Defer first-launch permission prompts** (`ui-15-defer-launch-permission-prompts.md`)
  — start dormant and notify instead of prompting (defer the SR detector, gate clipboard
  reads on consent). The detector still starts at launch; no preflight, no
  `clipboardAccessNeeded`/`screenRecordingNeeded` notices. `OnboardingView` exists but is
  unwired.
- **ui-16 Screenshot auto-capture toggle in the popover** (`ui-16-screenshot-capture-toggle.md`)
  — surface the existing `screenshotAutoCaptureEnabled` setting as a switch in the menu-bar
  popover. The popover still renders only Pause · Lock · Settings.
- **ui-17 Inline Move to Secure** (`ui-17-inline-move-to-secure.md`) — a shield button in the
  inline cluster + Secrets-filter-follow, sharing feature-14's `moveToSecure` intent and
  un-hiding the ui-07 menu item. Blocked on feature-14. No shield in `HistoryRowView` today.

### Notice (notification) rebuild — feature-15 / feature-16 / ui-18 / ui-19

A four-plan rebuild of the ui-12 notice system into a generic, extensible engine (spec:
`docs/prompts/prompts.md` "Notification rebuild"). ui-12 stays done; these refactor and
extend its shipped code. Build order: F15 → F16 / U18 → U19 (U18 and F16 both need only
F15; U19 needs F16). One at a time, on `dev`.

**Spec refinement (2026-06-27) — icon-warning lifecycle.** The dismiss model was split into
two gestures and decoupled from opening: clicking opens the popover without dismissing;
"Later" (`snooze`) clears the menu-bar icon badge but keeps the notice in the menu/history;
✕ (`dismiss`) removes it from the menu/history; both stay re-triggerable (the icon re-flags
on the next trigger), and every action is logged. F15/F16/U18/U19 and the design docs were
updated to match. Plans stay `todo` (not yet built).

- **feature-15 Generic notice engine** (`feature-15-notice-engine.md`) — moves the per-kind
  action list out of `NoticeActionButtons`' switch into `UserNotice.actions` data
  (`NoticeActionDescriptor`), keeping the `NoticeAction` enum as the dispatch contract. Adds
  the four-state lifecycle active / snoozed / closed / resolved: `snooze` ("Later" — clears
  the menu-bar icon badge but keeps the notice in the menu/history) and `dismiss` (✕ — removes
  it from the menu/history, keeps it in the popover inbox), both re-triggerable, distinct from
  `suppress` (advisory-only mute) and `resolve` (condition cleared). The icon badge now derives
  from the Active slice only (`NoticeDecision.badge` / `badgeSeverity`). Core stays UI-free;
  suppress guard + metadata-only invariant unchanged.
- **feature-16 Notice + app log store** (`feature-16-notice-log-store.md`) — a metadata-only
  `LogStore` (new `app_log` GRDB table in the existing DB) recording every notice and EVERY
  action taken on it (post/re-trigger, open, snooze, dismiss, suppress, resolve, each dispatched
  action) plus selected app log/errors, with count+age retention and clear/export. Plaintext at
  rest (no entry is sensitive; SQLCipher/feature-10 covers it later). `NoticeCenter` emits via an
  injected `onLog` sink so Core stays decoupled.
- **ui-18 Notice rendering across surfaces** (`ui-18-notice-rendering.md`) — renders
  `notice.actions` generically (plus the new "Later" button) in popover (full labels), menu rows
  and history rows (truncated + tooltip); click opens the popover focused on the notice WITHOUT
  removing it (no auto-dismiss); "Later" (`snooze`) clears the icon badge but keeps it listed, ✕
  (`dismiss`) removes it from the menu/history, both re-triggerable, vs "Don't show again"
  (suppress). Badge = Active slice; menu/history = Active ∪ Snoozed; popover = inbox.
- **ui-19 Settings ▸ Logs section** (`ui-19-settings-logs.md`) — a new `SettingsSection.logs`
  (appended last to preserve the persisted selection) listing notices + actions + app
  log/errors newest-first, with level/source filters, search, clear, and export. Metadata
  only.

**Resolved open questions** (from the rebuild spec; recommendations baked into the plans,
overridable before the Mode C build):
1. *Click vs Later vs close semantics* (refined 2026-06-27 per the icon-warning lifecycle
   request) — three distinct gestures, not one `acknowledge`:
   - **Click** opens the popover focused on the notice but does NOT dismiss it: it stays
     Active, the icon badge stays lit, and it stays in the menu/history. (Revises the spec's
     original req 1 "remove on open".)
   - **"Later"** (`snooze`) clears the menu-bar icon badge but KEEPS the notice in the
     menu/history (and popover). The icon re-flags when the trigger re-posts.
   - **✕** (`dismiss`) removes the notice from the menu/history; it stays in the popover inbox
     this session and re-appears (badge re-lit) when the trigger re-posts.
   Both Later and ✕ are per-occurrence and re-triggerable, never a suppress. Surface slices:
   badge = Active only; menu/history = Active ∪ Snoozed; popover inbox = Active ∪ Snoozed ∪
   Closed-this-session; Logs = everything. Every gesture is logged (F16).
2. *Logs retention / encryption* — metadata only; plaintext at rest in an `app_log` table
   in the existing DB (SQLCipher covers it later); cap by count + age (build-keyed:
   ~2,000/90d DEBUG, ~500/30d RELEASE), purged on the existing cadence; clear + export
   (metadata file) actions.
3. *App-log source / levels* — introduce a thin in-app `AppLog` sink the existing call sites
   also write to (do not read back `OSLogStore`); three levels Info / Warning / Error mapped
   from the codebase's current `.info` / `.error` plus a new `.warning`.

## Live UI verification (2026-06-09)

Ran the real app via `copynest-ui-automation` (unbundled debug build with the
screen-capture opt-in env var, against the real 16-item history). Drove it with
osascript/System Events + screencapture + AX-tree reads. Confirmed live:

- **feature-01** preview: rows render real decrypted snippets ("hotkey keycode test",
  "verification clip bravo 42", an "(empty)" row for a no-text clip). Working.
- **ui-02** quick numbers: every row shows its 1-9 index badge; footer is the single
  collapsed line. Working.
- **ui-01** view-options popover: opens from the header slider button with all six
  controls and correct live values (preview pane on, density Comfortable, indicator
  Icon chip, inline actions on, quick-strip off, paste-on-select off). Working.
- Panel opens via the menu-bar status item; category pills, source attribution
  ("Code"/"Google Chrome"), relative time, TTL, and byte size all render.

Not pixel-demoed (acceptable, covered otherwise):
- Density LIVE re-render: the popover picker isn't drivable with built-in AX (would
  need cliclick/peekaboo, not installed). The control is wired and the re-render is
  unit-tested (`setSettings`).
- Credential masking (▓▓▓): the test history has no credential clip; unit-tested in
  feature-01 with a real `ghp_` token.
- Actual paste into another app: intrusive to drive; unit-tested.

Gotchas for the next UI pass: ~~the panel's `hidesOnDeactivate=true` means a pixel
screencapture must keep CopyNest frontmost in the same pass~~ (UPDATED by fix-01:
`hidesOnDeactivate` is now `false` and the panel closes on click-away/resign-key, so a
screencapture pass must still keep the panel key — clicking elsewhere now dismisses it —
but the ghosting that needed the workaround is gone; AX-tree read remains the reliable
fallback). The ⌥⌘V global hotkey did NOT fire under the unbundled `swift run` (it works as
a menu key-equivalent; needs the signed .app to confirm the system-wide hotkey). Opening
via the status item works.

## Discovered cross-cutting gaps (need their own plans)

Not in `README.md`'s 24 plans, found while implementing. Flagged for the user.

- **Settings are not persisted across launches.** RESOLVED by infra-01 (the user
  chose to fix it before ui-01). `SettingsStore` now round-trips `AppSettings` JSON
  through UserDefaults, loaded at the top of `bootstrap()` and saved on every
  `update(settings:)`. As a side effect, watched folders now survive relaunch too
  (their security-scoped bookmarks were equally in-memory-only before).
- **The panel cannot paste anything (paste path not wired).** The paste *engine*
  ships (`PasteCoordinator` writes the pasteboard + `AutoPaster` synthesizes ⌘V), but
  nothing connects panel selection to it: no Return-to-paste, no paste method on the
  view model, and `pasteCoordinator` is used only for `rememberActiveApp()`. The
  footer and Settings advertise ↩ / ⌥↩ / ⌘1-9 but none work. ui-02 (quick numbers)
  and ui-03 (paste-on-select) both depend on this. Inserted as **infra-02** before
  ui-02. Security-critical: pasting a row decrypts its FULL content (not just the
  preview) and writes it to the system pasteboard / synthesizes a keystroke, so a
  credential paste MUST set `org.nspasteboard.ConcealedType` (CLAUDE.md §6) so other
  managers and CopyNest's own poller don't re-capture the plaintext, and should set
  `org.nspasteboard.source`. Touch-ID-gated credential paste is deferred to feature-05
  (which owns Touch ID).
- **Credential rows render "(empty)" instead of masked.** RESOLVED. `HistoryRowView.content`
  now gates the `▓▓▓` mask on `isMasked || row.redacted || primaryType == .credential`,
  so a credential shows the mask, not "(empty)". Was never a leak (the preview was
  already empty); display-correctness only. Found in the live UI pass, confirmed by the
  independent review, fixed alongside two other review nits (disabled the not-yet-wired
  view-settings toggles with a "coming soon" caption; tightened a stale bootstrap comment
  that predated infra-01's persistence).
- **Menu-bar header count is stale.** The status menu shows "CopyNest · 0 items" even
  with 16 in the DB. `MenuBarController.updateState(itemCount:)` is only called from
  `togglePause` (with 0); nothing feeds it the real history count on launch or after a
  capture. Found during the live UI pass. Natural fix lands with ui-08 (menu-bar icon
  states + rich popover), which reworks the menu; note it there.
- **Pre-existing Swift 6 warnings** in `AppDelegate.restoreAccessoryPolicyWhenSettingsCloses`
  (`token` captured mutably in a `@Sendable` closure). Not from these plans; clean
  up when feature-05 (lock/panic) next touches AppDelegate.
- **feature-07b: async pasteboard pattern/metadata detection (DEFERRED, not scheduled).**
  Split out of feature-07 once the real macOS 26.2 SDK showed `detectPatterns` /
  `detectMetadata` / `detectValues` are all async (`async throws`) and pattern/metadata-based,
  not the synchronous type list the first plan assumed. `detectPatterns`/`detectMetadata` read
  no contents and don't alert; `detectValues` reads + alerts (off the no-read path). Value is
  marginal for CopyNest's sensitivity model (the 11 patterns include URL/number/phone/email/
  address/etc. but NO secret/password shape), and wiring an async probe into the synchronous
  poll tick is real complexity with no headless-testable gain. The exact `async throws`
  signatures + the no-alert-vs-reads-and-alerts split are recorded in
  `feature-07-macos26-detect-apis-detailed.md` for whoever picks this up. Revisit only if a
  concrete need appears (e.g. classifying without a content read on a `.ask` host).
- **feature-08b: PII masking policy + SSN/IBAN classification (DEFERRED, needs a product call).**
  feature-08 shipped tag-only. Two open masking-policy questions that earlier notes had punted
  to it remain unresolved: (1) should highly-sensitive identifiers (SSN, IBAN) be masked in
  preview and/or tagged as PII? Today they file under `.text` (`isCredentialShape == false`,
  `isPII == false`) so they preview in plaintext. (2) Should `.email`/`.personName`/`.postalAddress`/
  `.phoneNumber` rows mask in preview, or stay visible (current behavior)? (3) The feature-09 OCR
  single-token entropy-fallback gap (a high-entropy secret among other OCR lines) — also punted
  here. These are security-relevant UX trade-offs (masking is more conservative but hurts the
  "glance and paste" flow), so they want an explicit decision, not a default. Recommend a small
  plan if/when the user wants to tighten preview masking for personal identifiers.
