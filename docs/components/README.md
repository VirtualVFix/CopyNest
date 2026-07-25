# CopyNest component docs
#copynest/index #overview

Per-component architecture docs for CopyNest, one doc per `Sources/` component. Each covers
the component's purpose, its key types, the data flow, the security invariants it upholds,
its public seams, and the plans and tests that own it. The two big docs stay the overview:
[[design]] for architecture / security / storage / platform, and [[ui-design]] for the UI
spec. These component docs are the detail.

## Components

> [[notifications-arch]]: the notice engine (actions as data, the Active/Snoozed/Closed/Resolved lifecycle, the slices + Active-only badge, the onLog seam) and the ui-18 cross-surface rendering (the data-driven button loop, slice→surface routing, click→popover); fix-19 added the `oversizedTextSkipped` advisory
> [[logging-arch]]: the metadata-only activity log store (feature-16) and the Settings ▸ Logs Timeline view (ui-19): the `app_log` table + v3 migration, build-keyed retention + level-floor-at-write, the AppLog shim + onLog ingress, the no-content invariant, and the `LogsViewModel`/`LogsTab` read surface (noticeID grouping, the four-state pill, the ui-18 action loop + `actionState` overlay)
> [[ui-settings-arch]]: the Settings sidebar shell (`SettingsSection` enum + the `selectionDefaultsKey` deep-link seam), the Permissions pane (ui-13): the headless `PermissionsViewModel` (probes → published → pure section builders), the four permission groups and who controls each grant, the status-pip map, and the two metadata-only log lines; plus the ui-14 capture-animation category checklist (the `shouldAnimateCapture` predicate, the `onCapture` escalated-type seam, and the same-visual security rule)
> [[permission-deferral-arch]]: the ui-15 no-launch-prompt flow: the `.accessUndecided` clipboard defer gate in `CaptureCoordinator`, the `ScreenRecordingDetector` preflight seam that moves the detector off the launch path to first panel open, the two never-suppressible `.permission` notice kinds, and the notice → deep-link → resolve loop
> [[move-to-secure-arch]]: the feature-14 in-place reclassify (Move to Secure): the VM intent → `onMoveToSecure` closure → AppDelegate → `ClipStore.reclassifyAsCredential` seam, the no-re-encrypt rationale (AAD/HMAC/keyID byte-identical), the search-index drop, keeping the record's original expiry (fix-09), the one-way guard, and the one metadata-only `security` log line (ui-17 is the UI consumer)
> [[paste-delivery-arch]]: the paste delivery pipeline: `PasteRequest` → `PasteCoordinator` (markers, poller self-write skip, target remembering) → `AutoPaster` ⌘V, and the fix-09 S2 ordering rule (grant checked upfront, the panel hidden via `onBeforeKeystroke` BEFORE the keystroke, `.notPermitted` keeps the panel open for the hint)
> [[storage-arch]]: `ClipStore`/`HistoryQuery`: the schema and its migrations through v6, the fix-16 bump-based dedupe (`insertOrBump`, no more `OR REPLACE`), the v2 framed fingerprint and its one-time amnesty, the `last_seen_at` recency sort key, the search-index ghost audit, and the fix-22 `LIKE` needle escaping (`escapeLikeNeedle`, `ESCAPE '\'`) that closes the metadata-search wildcard probe
> [[capture-arch]]: `CaptureCoordinator`: the `handle()` detect-before-read gate pipeline, the fix-16 v2 fingerprint framing and `insertOrBump` commit, the `ClipStoring` protocol seam, the F2b suspension-window tightening, the fix-19 accumulate-and-continue oversized-sibling policy, and fix-22's os_log UTI allowlist (count + known-only) plus `ScreenshotWatcher`'s attribute-size-before-read gate and level-triggered disable recheck
> [[classifier-arch]]: `Classifier`: the format/entropy/PII rule stages in call order, the fix-18 alphabet-aware `.hexSecret` shape rule and its guards/accepted false positives, the narrow IBAN-precedence exception, and the `RedactionRule`/`PrimaryType` mapping downstream code depends on
> [[settings-arch]]: `AppSettings`/`SettingsStore`: the fix-17 per-field tolerant decode replacing whole-blob-or-default, the `categoryTTLs` backfill-vs-report distinction, the metadata-only `SettingsFallbackReport`, the `settingsReset` advisory, and the credential-TTL unification at capture
> [[security-arch]]: the fix-20 `KeychainItemClient`/`KeychainItemEngine` seam behind both master-key stores: the factory's committed-state-first precedence table, race-safe add-only key creation (no more `rotate()`), the data-protection-keychain migration with its legacy-tombstone guard, and the `corruptItem` error that replaced a lying `errSecSuccess`
> [[screen-capture-exclusion-arch]]: the fix-22 `ScreenCaptureExclusion` choke point every capture-protected window (panel, popover) derives its `sharingType` from, and the popover's `viewWillAppear`-timed application ahead of `popoverDidShow`

---
*Generated: 2026-06-27*
*Based: docs/components/notifications-arch.md, the copynest-docs skill component taxonomy*
*Prompt: Create the components index alongside the feature-15 notice-engine component doc.*

*Updated: 2026-06-27*
*Based: docs/components/logging-arch.md (feature-16 activity log store)*
*Prompt: Add the logging-arch component doc to the index.*

*Updated: 2026-06-27*
*Based: docs/components/logging-arch.md (ui-19 Settings ▸ Logs view shipped)*
*Prompt: Note the ui-19 Logs view now covered in logging-arch.*

*Updated: 2026-06-27*
*Based: docs/components/ui-settings-arch.md (ui-13 Settings ▸ Permissions pane shipped)*
*Prompt: Add the ui-settings-arch component doc (Settings shell + Permissions pane) to the index.*

*Updated: 2026-06-28*
*Based: docs/components/permission-deferral-arch.md (ui-15 defer first-launch permission prompts shipped)*
*Prompt: Add the permission-deferral-arch component doc to the index.*

*Updated: 2026-06-28*
*Based: docs/components/move-to-secure-arch.md (feature-14 Move to Secure reclassify shipped)*
*Prompt: Add the move-to-secure-arch component doc to the index.*

*Updated: 2026-06-28*
*Based: docs/components/ui-settings-arch.md (ui-14 capture-animation by category shipped)*
*Prompt: Note the ui-14 capture-animation category checklist now covered in ui-settings-arch.*

*Updated: 2026-07-04*
*Based: docs/components/move-to-secure-arch.md (fix-09 dropped the credential-TTL recompute)*
*Prompt: Correct the move-to-secure-arch TOC line: fix-09 replaced the credential-TTL recompute with keeping the record's original expiry.*

*Updated: 2026-07-05*
*Based: docs/components/paste-delivery-arch.md (fix-09 S2 hide-before-keystroke ordering)*
*Prompt: Add the paste-delivery-arch component doc to the index.*

*Updated: 2026-07-24*
*Based: docs/components/storage-arch.md, docs/components/capture-arch.md (fix-16 dedupe bump correctness)*
*Prompt: Add the storage-arch and capture-arch component docs to the index, created for fix-16 (dedupe correctness: bump-based insertOrBump, v2 framed fingerprint, last_seen_at recency, migration v6).*

*Updated: 2026-07-24*
*Based: docs/components/settings-arch.md (fix-17 TTL and settings decode resilience)*
*Prompt: Add the settings-arch component doc to the index, created for fix-17 (per-field tolerant AppSettings decode, categoryTTLs backfill, the settingsReset advisory, credential-TTL unification at capture).*

*Updated: 2026-07-24*
*Based: docs/components/classifier-arch.md (fix-18 alphabet-aware hex secret detection)*
*Prompt: Add the classifier-arch component doc to the index, created for fix-18 (the format/entropy/PII rule stages, the new .hexSecret shape rule, the IBAN-precedence exception, the RedactionRule/PrimaryType mapping).*

*Updated: 2026-07-24*
*Based: docs/components/capture-arch.md, docs/components/notifications-arch.md (fix-19 uniform oversized-sibling policy)*
*Prompt: Note fix-19 in the capture-arch and notifications-arch TOC lines: the accumulate-and-continue policy for oversized non-image representations, and the new oversizedTextSkipped advisory it posts.*

*Updated: 2026-07-24*
*Based: docs/components/security-arch.md (fix-20 master key store hardening)*
*Prompt: Add the security-arch component doc to the index, created for fix-20 (the KeychainItemClient/KeychainItemEngine seam, factory committed-state precedence, race-safe creation, data-protection-keychain migration, corruptItem).*

*Updated: 2026-07-25*
*Based: docs/components/storage-arch.md, docs/components/capture-arch.md, docs/components/screen-capture-exclusion-arch.md (fix-22 low-priority hardening)*
*Prompt: Note fix-22 in the storage-arch and capture-arch TOC lines (LIKE needle escaping; the os_log UTI allowlist and the ScreenshotWatcher size-gate/disable-recheck hardening) and add the new screen-capture-exclusion-arch component doc to the index, created for fix-22's popover one-frame capture-exclusion gap fix.*
