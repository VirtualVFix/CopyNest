# CopyNest implementation plans

One plan per unbuilt or partial item, in build order. Three tracks: **Feature**
(core/logic, mostly `CopyNestCore`), **UI** (surfaces, mostly `CopyNestUI`), and
**Fix** (inserted regression/follow-up plans). The tracks run in parallel;
cross-track dependencies are noted per plan. Execution status lives in
[`PROGRESS.md`](PROGRESS.md) (the authority); the columns here are a snapshot.

Each plan is deliberately light: the goal, the steps, what it needs (permission
and key APIs), where to read the detail, and the done criteria. The detail itself
lives in [`../feature-implementation.md`](../feature-implementation.md),
[`../ui/ux-design.html`](../ui/ux-design.html), and [`../design.md`](../design.md).

## Feature track

| Order | Plan | Status today | Depends on |
|---|---|---|---|
| 1 | [Decrypted row preview](feature-01-decrypted-row-preview.md) | Done | none |
| 2 | [Global hotkey + LaunchAgent](feature-02-global-hotkey-launchagent.md) | Done | none |
| 3 | [FTS5 search](feature-03-fts5-search.md) | Done | F1 |
| 4 | [Masked-while-recording wiring](feature-04-masked-while-recording.md) | Done (user live pass pending) | none |
| 5 | [Lock, Touch ID & panic](feature-05-lock-touchid-panic.md) | Done (user live pass pending) | none |
| 6 | [Paste transform engine](feature-06-paste-transform-engine.md) | Done (engine + built-ins + JS sandbox; authoring UI deferred) | none |
| 7 | [macOS detect APIs](feature-07-macos26-detect-apis.md) | Done (accessBehavior core; async detect → feature-07b; on-Tahoe prototype pending) | none |
| 8 | [NaturalLanguage PII tagging](feature-08-natural-language-pii.md) | Done (tag-only; masking policy → feature-08b; user live pass pending) | none |
| 9 | [OCR image text (Vision)](feature-09-ocr-image-text.md) | Done | F3 |
| 10 | [SQLCipher whole-DB encryption](feature-10-sqlcipher-db-encryption.md) | Blocked (feasibility proven; needs a GRDB-fork strategy decision — see -detailed) | none |
| 11 | [Secure Enclave key wrap](feature-11-secure-enclave-key-wrap.md) | Done (ECIES wrap + sw fallback; permanent-SE-key verified manually in the signed .app) | none |
| 12 | [CloudKit E2EE sync](feature-12-cloudkit-sync.md) | Blocked (provisioning: real DEVELOPMENT_TEAM + CloudKit container) | provisioning |
| 13 | [iOS companion](feature-13-ios-companion.md) | Blocked (F12 + provisioning) | F12 |
| 14 | [Move to Secure reclassify](feature-14-move-to-secure-reclassify.md) | Done (2026-06-28; in-place reclassify to credential, no re-encrypt, one-way, search-index drop; engine only, inline UI is ui-17) | none |
| 15 | [Generic notice engine (actions as data)](feature-15-notice-engine.md) | Done (2026-06-27; engine + 4-state lifecycle + onLog seam; rendering is ui-18) | none |
| 16 | [Notice + app log store](feature-16-notice-log-store.md) | Done (2026-06-27; app_log table, build-keyed retention, onLog + AppLog instrumentation; metadata only) | F15 |
| 17 | [Secret mask options (length, real size, partial styles)](feature-17-secret-mask-options.md) | Done* (2026-07-05; revised to stored-metadata fragments, no display decrypt, popover/strip parity; review F1-F4 fixed; real-size option withdrawn by fix-25, 2026-07-22; user live pass pending) | fix-09, fix-10, F1, F5 |

## UI track

| Order | Plan | Status today | Depends on |
|---|---|---|---|
| 1 | [View settings foundation](ui-01-view-settings.md) | Done* (user live pass pending) | none |
| 2 | [Quick numbers + minimal chrome](ui-02-quick-numbers.md) | Done* (filter-fold deferred; user live pass pending) | none |
| 3 | [Inline actions + paste-on-select](ui-03-inline-actions-paste-on-select.md) | Done | U1 |
| 4 | [Row density + type indicator](ui-04-row-density-type-indicator.md) | Done | U1 |
| 5 | [Preview pane + Space peek](ui-05-preview-pane-peek.md) | Done (user live pass pending) | U1, F1 |
| 6 | [Quick-strip mode](ui-06-quick-strip-mode.md) | Done* (live screenshot pass deferred) | U1 |
| 7 | [Row action context menu](ui-07-row-action-menu.md) | Done (partial: 9 wired, 5 hidden; user live pass pending) | none |
| 8 | [Menu-bar icon states + rich popover](ui-08-menubar-icon-popover.md) | Done (sync-busy + sparkle stubbed; user live pass pending) | none |
| 9 | [Settings sidebar nav](ui-09-settings-sidebar-nav.md) | Done (user live pass pending) | U1 |
| 10 | [Update notes](ui-10-update-notes.md) | Done (window form; popover/banner deferred; user live pass pending) | U8 |
| 11 | [Custom About + Acknowledgements](ui-11-about-window.md) | Done (placeholder Website/Source URLs are TODO(ship); user live pass pending) | U8, U10 |
| 12 | [User notifications](ui-12-user-notifications.md) | Done* (2026-06-21; three notice kinds, captureClipboardImages opt-out, multi-representation capture fix; user live pass pending) | U8 |
| 13 | [Permissions settings](ui-13-permissions-settings.md) | Done* (2026-06-27; consolidated pane, 4 groups, live status + System Settings deep-links, headless PermissionsViewModel; live pass pending) | U1, U9, U12 |
| 14 | [Capture-animation by category](ui-14-capture-animation-by-category.md) | Done* (2026-06-28; per-`PrimaryType` toggles under the master switch, same-visual rule, escalated-type seam; default all-on; live pass pending) | U1, U8 |
| 15 | [Defer first-launch permission prompts](ui-15-defer-launch-permission-prompts.md) | Done* (2026-06-28; no TCC dialog at launch — SR detector preflights + starts on panel open, clipboard reads gated on consent; OnboardingView removed; live pass pending) | U12, U13 |
| 16 | [Screenshot capture toggle in popover](ui-16-screenshot-capture-toggle.md) | Done* (2026-06-28; popover switch over the shipped screenshotAutoCaptureEnabled, refreshed per open; live pass pending) | U8 |
| 17 | [Inline Move to Secure + filter follow](ui-17-inline-move-to-secure.md) | Done* (2026-06-28; inline shield + menu entry gated to non-secret rows, Secrets-filter follow; thin layer over F14, no store/crypto path; live pass pending) | U3, U7, F14 |
| 18 | [Notice rendering across surfaces](ui-18-notice-rendering.md) | Done* (2026-06-27; data-driven buttons, per-notice dispatch, slice→surface routing, click→popover; live pass pending) | F15, U8 |
| 19 | [Settings ▸ Logs section](ui-19-settings-logs.md) | Planned (notice rebuild; metadata-only audit view) | F16, U9 |

## Fix track (inserted)

| Order | Plan | Status today | Depends on |
|---|---|---|---|
| 7.6 | [Panel show / hotkey / paste / capture](fix-01-panel-show-paste-capture.md) | Implemented (user live pass pending) | U6, I2 |
| 7.7 | [TTL enforcement / recording mask / doc sync](fix-02-expiry-mask-doc-sync.md) | Implemented (user live pass of the mask pending) | none |
| 7.8 | [Expired-row UX in open panel + purge logging](fix-03-expired-row-ux.md) | Done | fix-02 |
| 36 | [Launch perms / screen-capture grant / reentrancy](fix-04-launch-perms-grant-reentrancy.md) | Done (8acef59; reviewed SHIP) | ui-15, ui-13, ui-16, F15/F16, extra-04 |
| 37 | [Menu-bar + Settings UI corrections](fix-05-menubar-settings-ui-corrections.md) | Done (fad1a5f; reviewed approve) | fix-04, U8/U16, U9, U19, U7 |
| 38 | [Notice resolution on a disable action](fix-06-notice-resolution-on-disable.md) | Done (d2e4694; test-first, reviewed SHIP) | fix-04, F15, F16, U19 |
| 39 | [Deterministic LogStore ordering (rowid tiebreak)](fix-07-logstore-deterministic-order.md) | Done (2026-07-23; fetch-only rowid tiebreak on every ordering surface; review SHIP) | fix-06, F16, U19 |
| 39.5 | [Secrets reveal/protect UX](fix-09-secrets-reveal-ux.md) | Done (1c05479 + af1c460; live pass 2026-07-05) | F5, F14, U17 |
| 40 | [Popover lock & auth gating (recent clips)](fix-10-popover-lock-auth-gating.md) | Done* (user live pass pending) | U8, F5 |
| 40.6 | [Lock button toggles to Unlock when locked](fix-24-lock-button-toggle.md) | Done* (user live pass pending) | fix-10, F5 |
| 41 | [Plaintext memory hygiene on hide/close](fix-11-plaintext-memory-hygiene.md) | Done* (2026-07-05; hide wipes transient content, popover visibility-gated, recording refuses reveals; review + re-review clean; user live pass pending) | fix-10 |
| 42 | [Pasteboard accessBehavior .default mapping](fix-12-pasteboard-access-default-mapping.md) | Done* (2026-07-05; .default maps to .systemDefault proceed, deny-before-read intact; review SHIP; live 15.4+ matrix user-pending) | F7, U15 |
| 43 | [Capture single-read snapshot (TOCTOU) + marker set](fix-13-capture-single-read-toctou.md) | Done* (2026-07-05; read-once + changeCount recheck, self-write race closed, CLAUDE.md §6 .transient corrected; review SHIP) | none |
| 43.1 | [Remove the real-size disclosure (size stays metadata only)](fix-25-remove-real-size-disclosure.md) | Done* (2026-07-22; masked render always constant 16, settings field removed with back-compat decode; live pass pending) | none |
| 43.2 | [Fragment purge reconciliation at launch](fix-26-fragment-purge-launch-reconcile.md) | Done (2026-07-22; launch sweep self-heals hide-all fragments, decrypt-free; review SHIP) | fix-25 (order) |
| 43.3 | [Ledger and plan-doc corrections (docs only)](fix-27-ledger-plan-doc-corrections.md) | Done (2026-07-23; ledger, README, TODO, and feature-17 Decision 5 reconciled) | fix-25 (docs) |
| 44 | [Deny-list source attribution](fix-14-deny-list-source-attribution.md) | Done (2026-07-23; declared-source deny OR + attribution preference, read only on proceed paths; review folded) | fix-13 |
| 45 | [Pause semantics (resume backlog + folder watch)](fix-15-pause-semantics.md) | Done (2026-07-23; poller+watcher setPaused, resume re-baseline, failed-listing rebaseline flag, item-7 race fixed; review SHIP) | fix-13 |
| 46 | [Dedupe correctness (bump, framing, expired rows)](fix-16-dedupe-bump-correctness.md) | Done (2026-07-24; insertOrBump bump-based dedupe, v2 framed fingerprint + one-time amnesty, last_seen_at recency + v6 index; review SHIP) | fix-13 |
| 47 | [TTL and settings decode resilience](fix-17-ttl-settings-resilience.md) | Done (2026-07-24; per-field tolerant decode + metadata-only fallback report + settingsReset notice, TTL backfill, credential TTL unified at capture; re-review SHIP) | none |
| 48 | [Alphabet-aware entropy detection (hex secrets)](fix-18-classifier-alphabet-entropy.md) | Done (2026-07-24; single-case hex >= 32 → .hexSecret credential-shaped, hex-over-IBAN precedence, accepted FPs pinned; review SHIP) | none |
| 49 | [Oversized non-image sibling policy](fix-19-capture-payload-policy.md) | Done (2026-07-24; per-sibling drop for oversized non-image reps, oversizedTextSkipped advisory, Settings text-cap picker; review SHIP) | fix-13 |
| 50 | [Master key store hardening](fix-20-master-key-store-hardening.md) | Done (2026-07-25; committed-state-first factory, race-safe add-only creation, DP keychain + tombstone, corruptItem; review MAJOR folded empirically, re-review SHIP) | F11 |
| 51 | [Decrypt-failure surfacing](fix-21-decrypt-failure-surfacing.md) | Done (2026-07-25; metadata-only decrypt-failure signals, unreadable row state, truthful key provenance, unmutable SE-fallback notice; review CRITICAL folded, re-review SHIP) | fix-20, F15 |
| 52 | [Low-priority hardening grab-bag](fix-22-low-priority-hardening.md) | Done (2026-07-25; LIKE escaping, os_log UTI allowlist, watcher size-gate-before-read + disable recheck, ScreenCaptureExclusion choke point; review SHIP; proposed candidates unbuilt, owner decides) | none |
| 53 | [Docs status sync (post-audit)](fix-23-docs-status-sync.md) | Planned | after fix-09..fix-22 |

## Infra track (inserted)

infra-01..03 predate this table (settings persistence, panel paste wiring, build
tooling; see PROGRESS.md rows 2.5/3.5/4.5 — only infra-01 has a plan file).

| Order | Plan | Status today | Depends on |
|---|---|---|---|
| 54 | [JSC watchdog on public API (drop CJSCPrivate)](infra-04-jsc-watchdog-public-api.md) | Planned | F6 |
| 55 | [App Store submission prep](infra-05-appstore-submission-prep.md) | Planned (blocked-on-user: team ID, icon, license decision) | infra-04 |

**Audit batch (2026-07-04).** fix-09 (pre-existing) plus fix-10..fix-23 and
infra-04/infra-05 come from a six-agent audit of the code, plans, and docs at
`dev` 76cc448. Execution order and grouping live in PROGRESS.md ("Audit batch");
the headline items are the popover lock/auth regressions from the recent-clips
commit (fix-10), the capture TOCTOU and `.default` access mapping (fix-13,
fix-12), dedupe row destruction (fix-16), master-key edge cases (fix-20), and the
Mac App Store blockers (infra-04/05). Three product decisions are recorded inside
the plans and can be vetoed before implementation: MAS target,
proceed-on-`.default`, bump-existing-row dedupe. fix-08 was never created; the
numbering gap is kept.

**Issues-fix batch (2026-06-28).** `fix-04`/`fix-05`/`fix-06` cover the ten "Issues
fix details" items in `docs/prompts/prompts.md` (all ten now fixed). A concurrent review
agent implemented nine of them (1,2,3,5,6,7,8,9,10) plus three extra bugs directly in the
working tree; `fix-04`/`fix-05` adopted, reviewed, and committed that batch in focused
commits; `fix-06` added the one behaviour the agent did not touch (item 4a: disable notice
actions emit `.resolved` so the Logs pill updates). `fix-07` is a rare ordering residual the
fix-06 review surfaced, not one of the original ten. See PROGRESS.md.
