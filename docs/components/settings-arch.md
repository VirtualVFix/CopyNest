# Settings: AppSettings persistence and per-field decode resilience (fix-17)
#copynest/settings #arch

> [[capture-arch]]: the `categoryTTLs[.credential]` read this layer feeds at capture time
> [[storage-arch]]: `ClipStore`/`HistoryQuery`, the encrypted clip-history store this settings layer is deliberately separate from (plain JSON in UserDefaults, no clipboard content)
> [[notifications-arch]]: the notice engine the `settingsReset` advisory rides, and the `NoticeDecision` read-side suppression guard this doc's write-side sanitize closes
> [[ui-settings-arch]]: the Settings UI shell and Permissions pane that read/write the fields this doc decodes
> [[logging-arch]]: the one metadata-only `security` log line a fallback emits
> [[move-to-secure-arch]]: why Move to Secure deliberately does NOT read `categoryTTLs[.credential]` (fix-09) -- the counterpart decision to the capture-time read this doc covers

**Big docs**:

> [[design]]: §5.4 Capture Pipeline, §6.3 Sensitive-Content Detection, §0.5 Settings persistence
> [[ui-design]]: §16 User notifications (the `settingsReset` advisory)
> [[feature-implementation]]: the settings-persistence and per-category-TTL build-sheet rows

`AppSettings` is the one JSON blob (`SettingsStore`, UserDefaults key
`ai.copynest.settings.v1`) every user-facing preference and every retention rule lives
in: auth gates, capture toggles, the deny list, category TTLs, notice suppression. Before
fix-17 a decode failure anywhere in that blob -- one unknown enum case, one wrong JSON
type -- threw away the whole thing and fell back to `.default` in total silence,
including every security-relevant field it carried. fix-17 rebuilt `AppSettings.init(from:)`
to decode each field independently, added a metadata-only report of what fell back, and
wired that report to a single advisory notice. This doc covers the decode contract, the
`categoryTTLs` backfill guarantee, the fallback report, and the notice it drives; the
capture-time credential TTL read the same fix unified is documented in [[capture-arch]].

## Links
**Internal**:

- Sources/CopyNestCore/Models/Settings.swift (`AppSettings.init(from:)`, `decodeOrDefault`, `decodeCategoryTTLs`, `decodeSuppressedNotices`)
- Sources/CopyNestCore/Models/SettingsFallbackReport.swift (`SettingsFallbackReport`, `SettingsFallbackBox`, `SettingsCodingUserInfo`)
- Sources/CopyNestCore/Storage/SettingsStore.swift (`loadReporting()`, `load()`, `SettingsLoadResult`)
- Sources/CopyNestCore/Notifications/SettingsResetNotice.swift (`SettingsResetNotice.mapping`)
- Sources/CopyNestCore/Notifications/UserNotice.swift (`NoticeKind.settingsReset`, `.settingsReset` detail/factory)
- Sources/CopyNestApp/AppDelegate.swift (`bootstrap()`, the `loadReporting()` call and the mapping caller)
- Sources/CopyNestCore/Capture/CaptureCoordinator.swift (the `.shortTTL` branch reading `categoryTTLs[.credential]`)
- Tests/CopyNestCoreTests/SettingsResilienceTests.swift
- Tests/CopyNestCoreTests/SettingsResetNoticeTests.swift
- Tests/CopyNestCoreTests/SettingsStoreTests.swift
- Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift (credential-TTL section)
- docs/plan/fix-17-ttl-settings-resilience.md
- docs/findings.md (2026-07-24 entries: the plan-premise correction on Move to Secure, and the odd-length `categoryTTLs` dangling-key reporting fix)

## The three defects fix-17 closed

A 2026-07-04 audit found one retention gap and two integrity gaps in the pre-fix-17 code:

1. **A missing `categoryTTLs` key read as keep-forever.** `categoryTTLs[committedType]?.ttl()`
   can't distinguish "this category has no entry" from "this category is set to
   `.forever`" -- both are `nil`. A blob written before a category existed (`.personalInfo`,
   added by feature-08) silently gave that category the weakest possible retention, the
   opposite of `.default`'s 7 days.
2. **A single corrupt field discarded the whole blob.** `JSONDecoder`'s synthesized-style
   decode is all-or-nothing: one unknown enum raw value anywhere in the JSON threw, and
   `SettingsStore.load()` caught that throw and returned `.default` with no trace. A
   one-byte corruption could silently turn off `requireTouchIDOnOpen`, re-enable image
   capture and auto-paste, and wipe a custom deny list.
3. **Capture ignored the user's credential TTL.** The `.shortTTL` capture branch hardcoded
   `ttl = 60`, while Move-to-Secure (before fix-09) used to read
   `categoryTTLs[.credential]` -- two numbers for one category. See "Credential TTL
   unification" below.

## Per-field tolerant decode

`AppSettings.init(from:)` no longer decodes as one synthesized unit. Every one of its 32
stored properties goes through `decodeOrDefault<T>` (or a bespoke variant for
`categoryTTLs`/`suppressedNotices`) individually:

```swift
private static func decodeOrDefault<T: Decodable>(
    _ type: T.Type,
    key: CodingKeys,
    default defaultValue: T,
    from container: KeyedDecodingContainer<CodingKeys>,
    into box: SettingsFallbackBox?
) -> T {
    guard container.contains(key) else { return defaultValue }
    if let decoded = try? container.decode(T.self, forKey: key) {
        return decoded
    }
    box?.record(key.stringValue)
    return defaultValue
}
```

A genuinely **missing** key silently takes the default (a normal upgrade path, e.g. an
old blob predating a field -- never reported). A **present but corrupt** key also takes
the default, but records its own name into `box` -- the one field falls back, every
sibling keeps its decoded value. `init(from:)` itself therefore never throws on a
malformed field; it can still throw if the top-level shape isn't a keyed container at
all, which `SettingsStore.loadReporting()` treats as the separate whole-blob tier below.

```mermaid
flowchart TD
    Load["SettingsStore.loadReporting()"] --> HasData{"stored Data present?"}
    HasData -->|"no: first launch"| Empty["settings = .default, report = empty"]
    HasData -->|"yes"| Decode["JSONDecoder, SettingsFallbackBox installed in userInfo"]
    Decode --> Shape{"decoder.container(keyedBy:) succeeds?"}
    Shape -->|"no: not JSON, or a JSON array/string/number"| WholeBlob["tier (a): settings = .default, report = wholeBlob"]
    Shape -->|"yes"| Fields["init(from:): every field decodeOrDefault's independently"]
    Fields --> AnyBad{"one or more fields present but corrupt?"}
    AnyBad -->|"no"| Clean["settings = decoded, report = empty"]
    AnyBad -->|"yes"| Partial["tier (b): each corrupt field falls back and is named, clean siblings survive"]

    Empty --> Result["SettingsLoadResult(settings, report)"]
    Clean --> Result
    WholeBlob --> Result
    Partial --> Result

    Result --> Gate{"report.hasSecurityRelevantFallback?"}
    Gate -->|"empty or cosmetic-only (e.g. rowDensity)"| Silent["AppDelegate.bootstrap(): nothing posted, nothing logged"]
    Gate -->|"yes"| Notify["SettingsResetNotice.mapping(): post ONE settingsReset advisory + ONE metadata-only security log line"]
```

### The two corruption tiers

| Tier | Trigger | Settings result | Report |
|---|---|---|---|
| (a) whole blob | `decoder.container(keyedBy:)` throws: not JSON, or valid JSON that isn't a keyed object (an array, a bare string, a bare number, truncated JSON, empty `Data`) | `.default` | `{SettingsFallbackReport.wholeBlob}` (the literal `"*"` sentinel, not a legal field name) |
| (b) single field | the top-level container decodes, but one or more individual fields fail `try? container.decode` | every clean field keeps its decoded value; only the bad field(s) take their default | the bad field's `CodingKeys.stringValue` (or a compound identifier -- see `categoryTTLs`/`suppressedNotices` below) |

A missing blob entirely (first launch, `defaults.data(forKey:)` returns nil) is a third,
un-reported case: `.default` with an empty report, same as a clean decode -- there is
nothing to fall back from.

## `categoryTTLs`: finer-grained than a plain field

`categoryTTLs` needs its own decode function because "missing" and "corrupt" must be
told apart at the level of individual map ENTRIES, not just the whole field, and because
a missing entry has a real security consequence (§6, absence must never mean
keep-forever). `decodeCategoryTTLs` seeds its result from `AppSettings.default.categoryTTLs`
and walks the wire encoding -- `JSONEncoder` serializes `[PrimaryType: TTLOption]` as a
flat array of alternating key/value pairs -- one element at a time via
`unkeyed.superDecoder()`, so one bad VALUE never desyncs the walk and never discards a
sibling pair.

| Scenario | Outcome | Reported? |
|---|---|---|
| A category key the blob never mentions (old build, or one dropped by a corrupt entry) | backfilled from `AppSettings.default` | **no** -- a normal upgrade path |
| A present key with a corrupt VALUE (unknown `TTLOption` case, wrong shape) | that one key backfills to its default; every well-formed sibling keeps its decoded value | **yes** -- `categoryTTLs` |
| An unknown category KEY (a `PrimaryType` this build doesn't know, a forward-compat case) | the pair is skipped | **no** -- forward-compat, not corruption |
| A duplicate key in the array | last-wins (`result[category] = value` overwrites) | **no** -- two valid entries for one key isn't corruption |
| `categoryTTLs` present but not an array at all (e.g. a JSON object) | `nestedUnkeyedContainer` fails; the WHOLE map falls back to `AppSettings.default.categoryTTLs` | **yes** -- `categoryTTLs` |
| An odd-length array (a dangling key with no paired value) | the walk hits the malformed-pair guard and `break`s: pairs before the dangling key decode, the dangling key's category keeps its seeded default | **yes** -- `categoryTTLs` |

The odd-length case reports exactly like a corrupt VALUE at the same array position: the
dangling category gets a real, explicit seeded default (never a `nil`/keep-forever entry
-- explicit, not necessarily finite: `.color`'s seeded default is `.forever` by design),
and the malformed-pair `break` sets the same `corrupted` flag the corrupt-VALUE branch
already sets, so `hasSecurityRelevantFallback` fires the same way. Pinned by
`testOddLengthCategoryTTLArrayStopsAtDanglingKeyKeepsSafeDefault` and
`testMidArrayCorruptCategoryTTLKeyIsReportedAndLaterPairsCovered`; see `docs/findings.md`
(2026-07-24) for the discovery-and-fix narrative.

## `suppressedNotices`: sanitized on top of the per-field fallback

`decodeSuppressedNotices` runs the ordinary `decodeOrDefault` first, then filters the
result: any raw value that maps to a KNOWN, never-suppressible `NoticeKind` is dropped,
even if the set decoded with no type error. This is the write-side close of
`NoticeDecision.shouldPresent`'s read-side defense ([[notifications-arch]]) -- belt and
suspenders, since the read side already refuses to hide a permission kind even if its raw
value somehow ends up in the set. An UNRECOGNIZED raw value (a kind a future build
defines) is left alone: this build can't judge whether it's suppressible, so it neither
drops it nor crashes. A real drop is reported under the compound identifier
`"suppressedNotices.sanitized"`, which `SettingsFallbackReport.hasSecurityRelevantFallback`
still matches (prefix match against `"suppressedNotices"`, not exact-name).

## `SettingsFallbackReport`: metadata only, structurally

```swift
public struct SettingsFallbackReport: Equatable, Sendable {
    public var fields: Set<String>
    public static let wholeBlob = "*"
    public var hasSecurityRelevantFallback: Bool { /* prefix match against fields */ }
}
```

`fields` is a `Set<String>` of field IDENTIFIERS -- never a decoded value, never a
default value, never clipboard-adjacent content. This mirrors fix-26's Bool-only
`LaunchFragmentSweepOutcome`: a fallback event structurally cannot carry a settings value
into a log line or a notice, because the type it's carried in has no slot for one.
`hasSecurityRelevantFallback` matches by PREFIX, not exact name, against a fixed set of
security-relevant field names (`requireTouchIDOnOpen`, `requireTouchIDForCredentials`,
`maskWhileRecording`, `idleLockSeconds`, `categoryTTLs`, `deniedBundleIDs`,
`captureClipboardImages`, `screenshotAutoCaptureEnabled`, `suppressedNotices`,
`secretMaskStyle`, `syncEnabled`, `syncedCategories`, `autoPasteEnabled`), so a compound
identifier like `"categoryTTLs"` (a corrupt map entry) or `"suppressedNotices.sanitized"`
(a dropped kind) still counts toward its parent field. `wholeBlob` (`"*"`) always counts:
a whole-blob reset touches every security field at once, and `"*"` can never collide with
a real Swift property name.

`SettingsFallbackBox` is the reference-type accumulator threaded through
`decoder.userInfo` so a single synchronous decode call can record fallbacks without
changing every decode call site's return type. It is installed only by
`SettingsStore.loadReporting()`; a plain `JSONDecoder().decode(AppSettings.self, from:)`
call elsewhere leaves `decoder.userInfo` empty, so `box` is `nil` throughout
`init(from:)` and recording is a no-op -- decode behavior is identical, only unobserved.

## `SettingsResetNotice`: the pure mapping, and the one caller

```swift
public enum SettingsResetNotice {
    public static func mapping(for report: SettingsFallbackReport) -> (notice: UserNotice, logMessage: String)?
}
```

`nil` when the report warrants nothing (empty, or every fallen-back field is cosmetic).
Otherwise exactly one `UserNotice` and one log message, no matter how many fields fell
back. The log message names the fields (sorted, for a deterministic line); a whole-blob
reset gets a fixed readable message ("Settings reset to defaults: entire settings blob
was unreadable") instead of the literal `"*"` sentinel. `AppDelegate.bootstrap()` is the
one caller, right after `settingsStore.loadReporting()` and once `noticeCenter`/`appLog`
exist:

```swift
if let (notice, logMessage) = SettingsResetNotice.mapping(for: settingsLoad.report) {
    noticeCenter.post(notice)
    appLog.info("security", logMessage)
}
```

`NoticeKind.settingsReset` is `.advisory` (unlike the two ui-15 permission kinds), so it
IS suppressible: the user can mute "some settings were reset" the ordinary way, and the
never-suppressible guard in `NoticeCenter.suppress` is untouched (it still rejects every
`.permission` kind). Title "Some settings were reset", message "CopyNest couldn't read
part of your saved settings and reset those to safe defaults. Check Settings to confirm
your preferences.", one action besides the universal Later: "Don't show again". The
`LogsViewModel` reconstruction and the `UserNoticeView` icon
(`arrow.counterclockwise.circle.fill`) cover it the same way as every other kind, with no
new per-surface code (see [[notifications-arch]]).

## Credential TTL unification at capture (step 3)

Before fix-17, `CaptureCoordinator`'s `.shortTTL` branch hardcoded `ttl = 60` regardless
of the user's setting. fix-17 changes the branch to read the live `categoryTTLs[.credential]`
value at capture time:

```swift
case .shortTTL:
    if let credentialTTL = settings.categoryTTLs[.credential] {
        ttl = credentialTTL.ttl()
    } else {
        ttl = 60
    }
```

The `else` arm (a directly-constructed `AppSettings` that omits the key) is unreachable
in production once the `categoryTTLs` backfill above runs on every decode; it survives
for a test or future caller that builds `AppSettings` without going through
`SettingsStore`. Detail on the pipeline placement and the fix-16 dedupe-bump interaction
(a re-copied credential's bump must refresh `expires_at` from the SAME number capture
used): [[capture-arch]].

**This is a different decision from Move to Secure.** `ClipStore.reclassifyAsCredential`
(feature-14) deliberately does NOT read `categoryTTLs[.credential]` at all -- fix-09
removed that recompute so manually securing an already-stored clip keeps its original
expiry rather than being cut down to the credential TTL the moment it's protected. The
fix-17 audit line that motivated step 3 described Move to Secure as already honoring
`categoryTTLs[.credential]`; that was stale by the time of the 2026-07-04 audit (fix-09
had already changed it). The real, live defect was capture's hardcoded 60 s, which this
fix closes. Whether Move to Secure should ALSO adopt the credential TTL is an open owner
decision, not something this fix changes. See `docs/findings.md` (2026-07-24) and
[[move-to-secure-arch]].

## Security invariants

- **A fallback report can carry a field name, never a value.** `SettingsFallbackReport.fields`
  is `Set<String>` of identifiers; there is no code path that can put a decoded or
  default VALUE into it, so a corrupt secret-shaped field (a deny-list entry, say) can
  never leak through a log line or a notice string. Pinned by
  `testPoisonedBlobLeaksNoSettingsValueIntoAnyUserFacingString`, which plants sentinel
  values in corrupt fields and asserts none of them appear in the notice title, message,
  or log line.
- **A missing `categoryTTLs` entry can never mean keep-forever.** Every category is
  seeded from `AppSettings.default.categoryTTLs` before the wire array is walked, so an
  entry a blob never mentions -- old build, or an entry dropped by the odd-length guard --
  keeps an explicit seeded default entry (not always finite: `.color` seeds `.forever`
  by design; the guarantee is no ABSENT entry, since absence reads as keep-forever).
- **A single corrupt field can never silently flip a security setting.** Before fix-17,
  one bad byte anywhere in the blob reset every field, including
  `requireTouchIDOnOpen`/`captureClipboardImages`/the deny list, with no trace. Now only
  the corrupt field falls back, and if it (or any field) is security-relevant, exactly
  one visible notice fires -- never zero, never silent.
- **`suppressedNotices` sanitize is the write-side half of a two-sided defense.**
  `NoticeDecision.shouldPresent` (read side) already refuses to hide a permission kind
  even if one somehow got into the set; `decodeSuppressedNotices` (write side, this fix)
  ensures a never-suppressible kind can't persist into the set in the first place.
- **The reset notice fires at most once per bootstrap, never once per field.**
  `SettingsResetNotice.mapping` returns a single `(notice, logMessage)?`, not a list;
  `AppDelegate.bootstrap()` posts it once. Pinned by
  `testSecurityRelevantFallbackMapsToOneSettingsResetNotice` and
  `testMixedSecurityAndCosmeticReportFiresOnceAndNamesBoth`.
- **A cosmetic-only fallback (e.g. `rowDensity`) is genuinely silent.** No notice, no log
  line -- the security-relevant gate exists so a harmless field falling back to its
  default doesn't train the user to dismiss a real security notice.

## Tests

| Test file | Pins |
|---|---|
| `SettingsResilienceTests.swift` | the full decode-resilience contract: `categoryTTLs` backfill from a pre-`.personalInfo` blob, one bad enum keeps every sibling, `suppressedNotices` drops a non-suppressible kind, the `(settings, report)` seam's clean/whole-blob/single-field/security-vs-cosmetic tiers, every `categoryTTLs` position (first/middle/last corrupt entry, unknown key, duplicate key, non-array shape, the odd-length dangling-key arm and the mid-array corrupt-key arm, both reported), the default-map-covers-`PrimaryType.allCases` recurrence pin, `suppressedNotices` sanitize reporting and the unknown-kind-is-kept case, the report-carries-no-value poison test, whole-blob shapes (empty `Data`, non-object JSON, truncated JSON), round-trip regression guards for the explicit `CodingKeys`, and the `NoticeCenter` surface for the new suppressible kind |
| `SettingsResetNoticeTests.swift` | the pure `mapping` function in isolation: empty/cosmetic-only report maps to nil, a security-relevant field maps to exactly one notice, the message names fields not values, the whole-blob case gets a fixed message not the literal sentinel, a mixed report fires once and names both fields sorted, sub-field identifiers (`categoryTTLs`, `suppressedNotices.sanitized`) are security-relevant |
| `SettingsStoreTests.swift` | `testLoadWithCorruptDataDegradesToDefaultAndReportsReset` (the flipped contract: `load()` still degrades silently for back-compat call sites, but `loadReporting()` now surfaces the whole-blob report) |
| `CaptureCoordinatorTests.swift` (credential-TTL section) | capture honors a custom `categoryTTLs[.credential]` (300 s and 2 days), falls back to 60 s only when the entry is genuinely absent, a `.forever` credential TTL never expires, and a fix-16 dedupe bump of a live credential refreshes `expires_at` from the SAME TTL the original capture used |

---
*Generated: 2026-07-24*
*Based: Sources/CopyNestCore/Models/Settings.swift, Sources/CopyNestCore/Models/SettingsFallbackReport.swift, Sources/CopyNestCore/Storage/SettingsStore.swift, Sources/CopyNestCore/Notifications/SettingsResetNotice.swift, Sources/CopyNestCore/Notifications/UserNotice.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift, docs/plan/fix-17-ttl-settings-resilience.md, Tests/CopyNestCoreTests/{SettingsResilienceTests,SettingsResetNoticeTests,SettingsStoreTests,CaptureCoordinatorTests}.swift*
*Prompt: Create the settings-arch component doc (fix-17 plan loop, docs step): the per-field tolerant decode replacing whole-blob-or-default, the two corruption tiers, the categoryTTLs backfill-vs-report distinction (including the odd-length observability gap), the suppressedNotices write-side sanitize, the metadata-only SettingsFallbackReport, the SettingsResetNotice mapping and its one AppDelegate call site, the credential-TTL unification at capture and how it differs from Move to Secure's deliberate non-read (fix-09), the security invariants, and the tests.*
