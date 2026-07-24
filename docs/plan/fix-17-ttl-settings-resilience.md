# Fix 17 · TTL and settings decode resilience

**Track:** Fix  **Order:** 47  **Status:** Done (2026-07-24; per-field tolerant decode + fallback report + settingsReset notice, TTL backfill, credential TTL unified at capture; re-review SHIP)  **Depends on:** none

## Why

2026-07-04 audit, storage findings 3, 4, 7 (capture 13 same). Three retention /
settings-integrity defects:

1. **Missing TTL category means keep-forever.** `CaptureCoordinator.swift:302`
   reads `settings.categoryTTLs[committedType]?.ttl()` where a missing key and
   `.forever` are indistinguishable, and decode does no per-key backfill
   (`Settings.swift:99`). A blob written before a category existed (e.g.
   `.personalInfo`) silently gives that category the weakest retention while
   `.default` says 7 days.
2. **Corrupt blob silently resets security settings to weaker defaults.** Any
   decode failure returns `.default` with no trace (`SettingsStore.swift:31-37`),
   and one unknown enum raw value inside a present key throws away the whole blob.
   One corrupt byte turns off `requireTouchIDOnOpen`, re-enables image capture and
   auto-paste, and wipes a custom deny list, invisibly.
3. **Captured credentials ignore the user's credential TTL.**
   `CaptureCoordinator.swift:294-295` hardcodes `ttl = 60` for `.shortTTL` while
   Move-to-Secure honors `categoryTTLs[.credential]` (`AppDelegate.swift:961`);
   same category, two retentions.

## Steps

1. On decode, backfill every missing `PrimaryType` key in `categoryTTLs` from
   `AppSettings.default` so absence is never an implicit `.forever`.
2. Make settings decode per-field tolerant: decode each field independently and
   fall back per-field, so one bad enum case cannot discard the rest. When any
   fallback fires on a security-relevant field (auth gates, capture toggles, deny
   list, TTLs), emit a metadata-only log line and an advisory notice ("some
   settings were reset to defaults") instead of silence. Sanitize
   `suppressedNotices` on decode too (drop non-suppressible kinds; the read side
   already defends, `NoticeDecision.swift:16-18`, this closes the write side).
3. Capture-time credential TTL reads `categoryTTLs[.credential]` (fall back 60s
   only when genuinely absent, which step 1 removes).
4. Update `SettingsStoreTests.swift:54-60` (which pins the silent-reset behavior
   as intended) to the new contract.

## Needs

- No new permissions. Security-relevant (CLAUDE.md §6 auto-expiry, conservative
  retention).
- Test-first: pre-`.personalInfo` blob decodes with the default 7-day TTL; a blob
  with one unknown enum value keeps every other field; the reset notice fires on
  security-field fallback and never on a clean load; credential capture honors a
  custom TTL.

## Find the detail

- `Sources/CopyNestCore/Models/Settings.swift:99, 124, 208-213, 230-231`
- `Sources/CopyNestCore/Storage/SettingsStore.swift:31-37`
- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:294-302`
- `Sources/CopyNestCore/Notifications/NoticeDecision.swift:16-18`
- feature-15 (notice engine) for the advisory kind

## Done when

- No category can silently become keep-forever; no single corrupt field can flip
  a security setting without a visible notice; credential TTL is one number
  everywhere; all pinned by tests.
- `swift build` + `swift test` green.
