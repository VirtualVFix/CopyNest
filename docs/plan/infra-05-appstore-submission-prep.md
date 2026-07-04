# Infra 05 · App Store submission prep

**Track:** Infra  **Order:** 55  **Status:** Planned (partially blocked on user inputs)  **Depends on:** infra-04 (MAS-clean binary); user: team ID, icon artwork, license decision

## Why

2026-07-04 audit, App Store findings 1-3, 5-8. Today an archive cannot even be
produced or uploaded, independent of code quality:

1. `DEVELOPMENT_TEAM` is empty (`project.yml:56-60`) while the entitlements carry
   restricted iCloud capabilities → signing/provisioning fails outright.
2. The AppIcon set declares all 10 slots with zero image files
   (`Assets.xcassets/AppIcon.appiconset/`) → validation rejection.
3. GPL v3 vs App Store terms needs a recorded decision (FSF position, VLC
   precedent). Verified: only third-party code is GRDB and KeyboardShortcuts, both
   MIT; all headers are first-party copyright, so a dual-license / App Store
   exception is the owner's unilateral call. `Info.plist:31-32` "All rights
   reserved" also contradicts the GPL notice.
4. Four forward-declared entitlements are unused (`network.client`, CloudKit,
   iCloud container, App Groups) and cost provisioning pain plus reviewer
   questions while weakening the privacy story.
5. No `ITSAppUsesNonExemptEncryption` key; AES-at-rest via Apple frameworks is
   generally exempt, but the questionnaire fires every upload, and France needs
   its own declaration if distributed there.
6. `NSAppleEventsUsageDescription` is a placeholder admitting non-use
   (`Info.plist:35-36`); purpose strings for hypothetical futures are a metadata
   rejection pattern.
7. `CFBundleVersion` is a hardcoded "1"; no archive/export lane exists (no
   ExportOptions.plist, no `xcodebuild archive` target).

## Steps

1. Strip the four unused entitlements from `CopyNest.entitlements` (keep sandbox,
   user-selected files, bookmarks, keychain-access-groups). Re-adding for
   feature-12 is a one-commit change; note it in the entitlements comment block
   and `docs/design.md` §7.5.
2. Wire `DEVELOPMENT_TEAM` from `.env`/`project.yml` once the user supplies the
   team ID (blocked-on-user; keep `CODE_SIGNING_ALLOWED=NO` compile checks
   working without it).
3. Add the app icon set (blocked-on-user artwork, or a placeholder the user
   approves).
4. Info.plist: add `ITSAppUsesNonExemptEncryption` (false, Apple-OS-provided
   crypto exemption; record the France note in the doc), delete
   `NSAppleEventsUsageDescription`, align the copyright string with the license
   decision, decide fate of the nonstandard `NSPasteboardUsageDescription` key.
5. Record the GPL decision (dual-license or MAS exception) in LICENSE/About/docs
   (blocked-on-user choice; the plan carries the recommendation and evidence).
6. Build-number policy: derive `CFBundleVersion` from git or a bump target so
   every upload increments.
7. Add the archive lane: `xcodebuild archive` + export with an
   `ExportOptions.plist` for App Store Connect, as a Makefile target; document in
   CLAUDE.md §7. Prepare reviewer notes for the CGEvent auto-paste (sanctioned
   pattern, but keystroke synthesis draws questions; contingency already in
   `docs/design.md` §7.5).

## Needs

- User inputs: Apple Developer team ID, icon artwork, license decision.
- Security note: entitlement changes are security-sensitive (CLAUDE.md §6/§8) and
  get their own focused commit; stripping unused capabilities only narrows the
  surface. The Secure Enclave path needs a re-verify in the re-provisioned signed
  app (feature-11 rule).

## Find the detail

- `project.yml`, `Sources/CopyNestApp/Resources/CopyNest.entitlements`,
  `Sources/CopyNestApp/Resources/Info.plist`, `Makefile`, `scripts/`
- `docs/design.md` §7.5 (entitlement table, reviewer-notes contingency),
  `docs/feature-implementation.md` (App Store risk column)
- Audit report (2026-07-04) App Store section for the full evidence list

## Done when

- `xcodebuild archive` + export produce an uploadable, validation-passing package
  with only used entitlements, real icons, export-compliance declared, no
  placeholder purpose strings, and an incrementing build number; the license
  decision is recorded; SE key wrap re-verified in the signed app.
