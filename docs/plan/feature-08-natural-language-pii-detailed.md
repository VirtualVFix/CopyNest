# Feature 08 · NaturalLanguage PII tagging: detailed implementation plan

**Track:** Feature  **Order:** 8  **Status:** Done* (2026-06-14; tag-only shipped; user live pass pending)  **Depends on:** none (extends the shipped,
pure classifier seam: `Classifier` / `ClassifierProtocol` / `ClassificationOutcome`, the
`FormatMatcher.allMatches` → `entropyMatch` → `.none` staged pipeline, and the
`CaptureCoordinator.handle` label→`PrimaryType`→category-TTL consumption path)
**Companion to:** `docs/plan/feature-08-natural-language-pii.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD. One sentence frames the design: **CopyNest adds
a NEW classifier stage that runs AFTER the entropy layer and BEFORE `.none`, tagging person names
(via `NLTagger` `.nameType`) and phone numbers + postal addresses (via Foundation's `NSDataDetector`)
into the ALREADY-EXISTING `ClassifierLabel` cases (`.personName` / `.phoneNumber` / `.postalAddress`)
with rule `.tag` only — never `.drop`/`.shortTTL` — behind a small injectable `PIITagging` protocol
(default = the real `NL + NSDataDetector` impl, a fake for tests) that mirrors the
`ScreenRecordingDetector` live-edge/pure-decision seam so the stage ordering and rule logic stay
headless-unit-testable, while a new `PrimaryType.personalInfo` category (derived from the PII labels
the same way `.credential` is derived today) makes the labels FILTERABLE in the panel and DRIVES a
per-category TTL in Settings with NOTHING auto-dropped.** This is the missing classifier layer 5
(`design.md` §6.3): **tag, not redact.** It is the lowest-write-surface capture-path feature in the
set — no new entitlement, no permission, no network, no telemetry, fully on-device — but it is the
FIRST time the (currently PURE) classifier touches OS models, so the whole plan turns on a clean
determinism seam.

## Overview

What exists at HEAD that this plan builds on:

- **The classifier is a PURE staged pipeline** (`Classifier.classify(text:types:) ->
  ClassificationOutcome`, `Classifier.swift:20`). The stages, in order, are: (1) marker → `.drop`
  (`:21`); (2) empty-text → `.none` (`:27`); (3) `FormatMatcher.allMatches` → `.shortTTL` if any
  label `isCredentialShape`, else `.tag` (`:31`–`:39`); (4) `entropyMatch` → `.shortTTL` (`:41`);
  (5) `.none` (rule `.tag`, `:45`). **The PII stage goes between stage 4 and stage 5** — after
  entropy, before the `.none` fall-through, exactly per `design.md` §6.3 layer 5 and `design.md`
  §6.3's note "Skipped when the format layer already labeled the item." Because stages 3 and 4
  `return` early on a hit, the PII stage only runs on text that the format and entropy layers did
  NOT claim — which is precisely the no-double-emit guarantee (see decision 1).
- **The PII `ClassifierLabel` cases ALREADY EXIST.** `ClassifierLabel` (`ClassifierLabel.swift:8`)
  already declares `.personName` / `.postalAddress` / `.phoneNumber` / `.email`, all four with
  `isCredentialShape == false` (`:35`). `RedactionRule` already has `.drop / .storeMasked /
  .shortTTL / .tag` (`:41`). `ClassificationOutcome.none` already uses `rule: .tag` (`:59`).
  **So feature-08 is the EMITTING stage + the filter/TTL integration — NOT new labels and NOT a new
  rule.** The plan adds zero `ClassifierLabel` cases.
- **`email` is ALREADY emitted by `FormatMatcher`** (`FormatMatcher.swift:18`, the
  `[A-Za-z0-9._%+-]+@…` regex), rule `.tag`, and a test pins it
  (`ClassifierTests.testEmailIsTaggedNotShortTTL`, `:54`). **Phone numbers and postal addresses are
  NOT in `FormatMatcher`** (confirmed: no phone/address regex exists). So the NL/NSDataDetector
  stage must emit ONLY `.personName` / `.phoneNumber` / `.postalAddress` and must NEVER re-emit
  `.email` — and because stage 3 (`FormatMatcher`) returns early whenever it matches anything
  (including an email), the PII stage is unreachable for an email-bearing clip. This is the
  email-overlap reconciliation: FormatMatcher keeps `.email`; the new stage owns the three the
  detectors add. (Decision 1 states this and the test
  `testEmailStaysFormatMatcherNotPIIStage` locks it.)
- **`ScreenRecordingDetector` is the in-repo precedent for an OS-touching capability split into a
  live edge + a pure, unit-tested decision** (`Security/ScreenRecordingDetector.swift`). It splits
  the live OS call (`detect()` → `CGWindowListCopyWindowInfo`, `:40`) from the PURE decision
  (`detect(windows:)`, `:49`) the tests drive with canned data. **This plan mirrors that exactly:**
  the live edge is `SystemPIITagger` (wrapping `NLTagger` + `NSDataDetector`); the pure, injectable
  decision is the `Classifier` stage that consumes a `PIITagging` result. No test touches a real
  `NLTagger`/`NSDataDetector` except one small "real-tagger" suite on unambiguous inputs.
- **`CaptureCoordinator.handle` is the single consumption path, and the integration points are
  exact** (`CaptureCoordinator.swift`):
  - **Label → `PrimaryType` (the filter signal):** `:197` —
    `primaryType: outcome.labels.contains(where: { $0.isCredentialShape }) ? .credential : primary`.
    A PII label is `isCredentialShape == false`, so today a PII-only clip stays `.text`/`.other`
    and is invisible to any category filter. **This is the exact line the plan extends** to derive
    `.personalInfo` from the PII labels (decision 3).
  - **Rule → TTL (the retention signal):** `:185`–`:193` — `switch outcome.rule { case .shortTTL:
    ttl = 60; case .drop: ttl = 0; case .storeMasked, .tag: ttl = settings.categoryTTLs[primary]?.ttl() }`.
    A `.tag` outcome reads the per-category TTL for the row's `primary`. **So the moment the row's
    `primaryType` becomes `.personalInfo`, its TTL is `settings.categoryTTLs[.personalInfo]` — the
    plan only has to add that category key + its Settings row.** Nothing is auto-dropped: `.tag`
    never produces `ttl = 0`.
  - **`classify(` is called twice:** the capture path (`:132`) and the post-insert OCR re-classify
    (`:332`, `classify(text: recognized, types: [])`). The PII stage runs in BOTH (it is inside
    `classify`), which is correct: a name/phone OCR'd out of a screenshot tags the row the same way.
- **The filter is `PrimaryType`-keyed, not label-keyed** (`HistoryPanelViewModel.swift`):
  `CategoryFilter` (`:844`) has `all/text/link/image/code/credential`, each mapping to a
  `PrimaryType?` (`:859`), and `apply(matched:filter:)` filters `working.filter { $0.primaryType ==
  type }` (`:742`). `count(for:)` (`:602`) counts the same way. **So "filterable" means: add a
  `CategoryFilter.personalInfo` case + the `PrimaryType.personalInfo` it maps to.** There is no
  label-based filter path to hook; the `PrimaryType` category IS the filter mechanism (the same
  reason `.credential` surfaces as the "Secrets" pill).
- **The per-category TTL UI is `PrimaryType`-keyed too** (`SettingsView.swift:251`–`257`,
  `categoryTTLs` on `AppSettings`, `Settings.swift:17` + the `.default` map at `:153`). Adding the
  PII category means one `CategoryTTLRow` + one default-map entry.
- **The classifier is constructed with no args in production** (`AppDelegate.swift:132`,
  `let classifier = Classifier()`) and in every test (`ClassifierTests.swift:10`, `let classifier =
  Classifier()`). **So the new `PIITagging` injection MUST be a defaulted init param** so all
  existing call sites compile unedited.

The binding rules this plan inherits:

- **CLAUDE.md §6 / §5.4 capture pipeline:** the classifier runs on the ONE pre-store text read the
  coordinator already makes (`snapshot.string(forType: utf8PlainText)`, `:131`). The PII stage adds
  NO new read — it consumes the SAME `text` already passed to `classify`. Nothing about a capture
  logs content; PII detection text is NEVER logged.
- **CLAUDE.md §5 version matrix / `if #available`:** deployment floor is macOS 15.0 (`Package.swift`
  `.macOS(.v15)` + `project.yml` `15.0`, kept in sync). `NLTagger`, `NLLanguageRecognizer`, and
  `NSDataDetector` are ALL long-available (well below the 15.0 floor — see the version matrix), so
  this feature needs NO `#available` gate. (Confirmed below.)
- **The pure-seam / injectable-fake discipline** (`ScreenRecordingDetector`, the OCR seam, the whole
  classifier/capture suite): the OS-touching code is a thin impl behind a protocol; everything a
  unit test reaches is the pure stage logic, driven by an injected fake. This plan invents NO new
  pattern — it is the `ScreenRecordingDetector` split applied to the classifier.
- **CLAUDE.md §6 concealed-by-default / tag-not-redact:** PII is NOT a secret. The done-criteria are
  explicit: "nothing is auto-dropped; the user sets category TTLs." PII labels emit `.tag` only. A
  PII row is a NORMAL, fully-previewable row — it must NOT be masked by `shouldMaskPreview` (which it
  isn't: that gate keys on `.credential` / `redacted` / `isCredentialShape`, none of which a PII
  label trips — confirmed at `HistoryQuery.swift:345`).

### The decisions, locked

1. **Framework split: `NLTagger` for person names, `NSDataDetector` for phone + postal address —
   the light plan's "NaturalLanguage framework" is incomplete; Foundation's `NSDataDetector` is also
   required.** This is the single most important correction over the light plan.
   - **`NLTagger` with `.nameType` scheme** yields `.personalName` / `.placeName` /
     `.organizationName` tags. It does **NOT** detect phone numbers or postal addresses. Map
     `NLTag.personalName` → `ClassifierLabel.personName`. **`.placeName` / `.organizationName` are
     OUT of scope for v1** (decision 6 / open question): a place or org name is not PII in CopyNest's
     "contains a person's identity/contact" sense, and `NLTagger`'s place/org recall is the noisiest
     of the three (it tags "London", "Apple", "Monday-ish" tokens), so tagging them would produce
     low-value, high-false-positive `.personalInfo` rows. v1 emits `.personName` from `NLTagger`
     only.
   - **`NSDataDetector`** (Foundation, `NSTextCheckingResult`) yields `.phoneNumber` and `.address`
     result types. Map `NSTextCheckingResult.phoneNumber` → `ClassifierLabel.phoneNumber` and
     `.address` → `ClassifierLabel.postalAddress`. `NSDataDetector` is language-agnostic for
     phone/address (decision 6).
   - **Email is OUT of the new stage** — `FormatMatcher` already emits `.email` (`FormatMatcher.swift:18`)
     and runs first, returning early. The new stage emits ONLY `.personName` / `.phoneNumber` /
     `.postalAddress`. (`NSDataDetector` also has a `.link` checking type that can surface emails as
     `mailto:`; the impl requests ONLY `.phoneNumber | .address` types so email never re-enters.)
   - **No new entitlement, both on-device.** `NaturalLanguage` and `NSDataDetector` are local-only
     APIs; neither hits the network nor prompts. (`feature-implementation.md` §5: "Framework only,
     no permission.")

   The exact label map (the only mapping the implementer copies):

   | Detector | Detector output | → `ClassifierLabel` |
   |---|---|---|
   | `NLTagger` `.nameType` | `NLTag.personalName` | `.personName` |
   | `NLTagger` `.nameType` | `.placeName` / `.organizationName` | *(dropped — v1 out of scope)* |
   | `NSDataDetector` | `NSTextCheckingResult.CheckingType.phoneNumber` | `.phoneNumber` |
   | `NSDataDetector` | `.address` (`.addressComponents` present) | `.postalAddress` |
   | `NSDataDetector` | email (would arrive via `.link`/`mailto:`) | *(never requested; `FormatMatcher` owns `.email`)* |

2. **Determinism / testability seam: a `PIITagging` protocol injected into `Classifier`, mirroring
   `ScreenRecordingDetector`.** The classifier is currently PURE; `NLTagger`/`NSDataDetector` make
   detection non-pure and OS-version-sensitive. To keep the STAGE-ORDERING and rule logic
   headless-unit-testable, the OS models hide behind a one-method protocol:
   ```swift
   public protocol PIITagging: Sendable {
       /// The PII labels present in `text` (a subset of {.personName, .phoneNumber, .postalAddress}).
       /// Pure from the caller's view: same text → same labels for a given impl. The real impl runs
       /// NLTagger + NSDataDetector; the test fake returns canned labels.
       func labels(in text: String) -> Set<ClassifierLabel>
   }
   ```
   - **Default = the real impl** (`SystemPIITagger`, wrapping `NLTagger` + `NSDataDetector`). The
     `Classifier.init` gains a defaulted `pii: PIITagging = SystemPIITagger()` param so every
     existing `Classifier()` call compiles unedited (`AppDelegate.swift:132`,
     `ClassifierTests.swift:10`).
   - **Fake for unit tests** (`StubPIITagger`, returning a canned `Set<ClassifierLabel>`) so the
     STAGE tests assert ordering, the `.tag` rule, no-double-emit, and label→category WITHOUT any OS
     dependency, exactly like `ScreenRecordingDetector.detect(windows:)` is tested with canned
     window data and the live `detect()` is not.
   - **A SEPARATE, smaller "real-tagger" suite** (`SystemPIITaggerTests`) exercises the REAL
     `SystemPIITagger` on UNAMBIGUOUS inputs and tolerates model drift by asserting only clear-cut
     cases: `"John Smith"` → contains `.personName`; `"555-867-5309"` → contains `.phoneNumber`;
     `"1 Infinite Loop, Cupertino, CA 95014"` → contains `.postalAddress`; and a negative
     (`"the meeting is at 3pm"` → no PII). It asserts `contains`, never set-equality, so an OS update
     that adds/removes a borderline tag does not break CI. This is the ONLY suite that runs the real
     models. (Which tests use the fake vs the real tagger is spelled out in the Test plan.)

3. **Rule + integration: PII labels emit `.tag` only; a new `PrimaryType.personalInfo` category makes
   them filterable and TTL-driven; nothing is auto-dropped.**
   - **Rule:** the PII stage returns `ClassificationOutcome(labels: piiLabels, rule: .tag, reason:
     "pii:…")`. NEVER `.drop`, NEVER `.shortTTL`. (`design.md` §6.3: "NL → `Tag`.") This is the
     done-criterion "nothing is auto-dropped."
   - **Filterable + TTL:** the filter and TTL machinery are BOTH `PrimaryType`-keyed (not
     label-keyed). So the plan adds **`PrimaryType.personalInfo`** (mirroring how `.credential` is
     the secret category) and derives it from the PII labels at the existing
     `CaptureCoordinator.swift:197` line:
     ```swift
     primaryType: outcome.labels.contains(where: { $0.isCredentialShape }) ? .credential
                : outcome.labels.contains(where: { $0.isPII }) ? .personalInfo
                : primary,
     ```
     where `isPII` is a new computed property on `ClassifierLabel` (`.personName / .postalAddress /
     .phoneNumber / .email` → true). Credential precedence is preserved: a clip that somehow carries
     both a credential and a PII label files under `.credential` (the stronger, masking signal). The
     `.email`-from-FormatMatcher path now ALSO files as `.personalInfo` (an emailed clip becomes a
     Personal-Info row) — a deliberate, correct widening that the test `testEmailRowIsPersonalInfo`
     pins.
     - **Filter:** add `CategoryFilter.personalInfo` (label "Personal", maps to
       `.personalInfo`) so the panel shows a "Personal" pill; the existing
       `apply`/`count(for:)` machinery filters it for free.
     - **TTL:** add `.personalInfo` to the `AppSettings.categoryTTLs` default map and one
       `CategoryTTLRow(label: "Personal Info", binding: ttlBinding(for: .personalInfo))` in
       `SettingsView`. The capture-path TTL switch already reads `settings.categoryTTLs[primary]`
       (`CaptureCoordinator.swift:192`), so once `primary == .personalInfo` the TTL is driven with
       no further change. **Default TTL: `.days(7)`** (a name/phone is mild PII, not a secret; 7 days
       matches the `.text` default and is the user's to lower). Nothing auto-drops.

4. **Performance bound: text clips only, length-capped, once per capture on the SAME decrypted text,
   on the existing synchronous classify path.**
   - **Text only:** the stage early-returns for `text == nil`/empty (it lives after the existing
     `guard let text` at `Classifier.swift:27`, so a no-text clip never reaches it).
   - **Length cap: 8 KB (8192 bytes) of the leading text.** `NLTagger` and `NSDataDetector` are
     O(n) over the string and run on the capture path; an 8 KB cap bounds the worst case to a few
     milliseconds while still covering essentially every "a name / an address / a phone number" clip
     (those are short by nature; a multi-megabyte paste is code/prose, not a contact card). Rationale:
     the existing `maxInlineTextBytes` is 4 MB (`Settings.swift:147`) — running the taggers on a 4 MB
     blob every capture would be wasteful for zero PII signal, so the PII stage caps its INPUT to the
     first 8 KB (`String(text.prefix(8192))` by character is a safe over-approximation of the byte
     budget; exact bytes don't matter, the cap is a perf guard, not a correctness boundary). Above
     the cap the stage still runs on the prefix (a contact line at the top is still caught); it
     simply doesn't scan the tail.
   - **Once per capture, same text:** the stage consumes the SAME `text` already read at
     `CaptureCoordinator.swift:131` and passed to `classify` — no extra pasteboard read, no extra
     decrypt.
   - **Stays synchronous.** `NLTagger.enumerateTags` and `NSDataDetector.matches(in:)` are
     synchronous APIs; `classify` stays a synchronous `func` and `CaptureCoordinator.handle` calls it
     exactly as today (`:132`). **No async refactor** — unlike feature-07b's detect APIs, these
     models are synchronous, so the seam shape is unchanged. (The post-insert OCR re-classify at
     `:332` is already inside a `Task`; the PII stage running there adds only the same bounded CPU,
     off the hot path.)

5. **Security: on-device, low-sensitivity metadata, never logged.**
   - Runs on DECRYPTED clip text at capture time — the SAME text the existing classifier already
     sees (`CaptureCoordinator.swift:131`). Adds NO new read.
   - Fully on-device: `NaturalLanguage` + `NSDataDetector` are local APIs — **no network, no
     permission prompt, no telemetry, no new entitlement.**
   - **PII LABELS are low-sensitivity metadata** — a category flag ("this clip contains a person
     name / phone / address"), NOT the PII text itself. The labels land in the `classifierLabels`
     set on `ClipItem` (`ClipItem.swift:21`) and the `.personalInfo` `primaryType`, i.e. the
     `labels` / `items.primary_type` metadata columns. **These columns are NOT encrypted until
     feature-10 (SQLCipher whole-DB).** This is acceptable and pre-existing — every clip's
     `primaryType` and credential labels already live there in cleartext — but the plan STATES it:
     a Personal-Info flag on an off-device DB copy reveals "row N looked like it had a contact
     detail," not the detail. feature-10 closes this for all metadata at once.
   - **The detection text is NEVER logged.** No `Self.log` call in the new stage; the existing
     `noteSkip` logs reason + UTI types only (`CaptureCoordinator.swift:248`). A PII row is a
     normal, non-skip, fully-previewable row — `shouldMaskPreview` does NOT mask it (it keys on
     `.credential`/`redacted`/`isCredentialShape`, `HistoryQuery.swift:345`, none of which a PII
     label trips), which is correct: the user WANTS to see and paste their own phone number.

6. **Language scope: EN first; RU/ES/DE/FR a documented v1.1 follow-on.** `NLTagger` named-entity
   recognition is language-specific. v1 constrains the tagger to English (set
   `tagger.setLanguage(.english, range:)`, or gate on `NLLanguageRecognizer.dominantLanguage ==
   .english` before running `.nameType`) so person-name recall is predictable. **`NSDataDetector` is
   language-agnostic for phone/address**, so phone + postal-address tagging works regardless of clip
   language from v1. Widening person-name detection to RU/ES/DE/FR (and validating addresses in those
   locales) is a documented **v1.1 follow-on** (feature-08b), called out in Non-goals and Risks.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Classifier/PIITagging.swift` **(new)** | The `PIITagging` protocol (`func labels(in text: String) -> Set<ClassifierLabel>`) + the real `SystemPIITagger` wrapping `NLTagger` (`.nameType` → `.personName`, EN-gated) and a cached `NSDataDetector` (`.phoneNumber` → `.phoneNumber`, `.address` → `.postalAddress`). Imports `NaturalLanguage` + `Foundation`. The ONLY place that touches the OS models — the impure edge, mirroring `ScreenRecordingDetector.detect()`. No new label, no UI. |
| `Sources/CopyNestCore/Classifier/Classifier.swift` | Add a defaulted `pii: PIITagging = SystemPIITagger()` init param (source-compatible). Insert the PII stage between `entropyMatch` and the final `.none`: cap the text to 8 KB, call `pii.labels(in:)`, and if non-empty return `ClassificationOutcome(labels:, rule: .tag, reason: "pii:…")`. `classify`'s signature is unchanged (still synchronous, still the `ClassifierProtocol` method). |
| `Sources/CopyNestCore/Models/ClassifierLabel.swift` | Add a computed `var isPII: Bool` (`.personName / .postalAddress / .phoneNumber / .email` → true; else false), the PII counterpart of `isCredentialShape`. No new cases. |
| `Sources/CopyNestCore/Models/ClipItem.swift` | Add `case personalInfo` to `PrimaryType` (between `.credential` and `.other`). One line; `CaseIterable` picks it up. |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | At `:197`, extend the `primaryType` derivation to map a PII-labelled (non-credential) clip to `.personalInfo` (credential precedence preserved). No other change — the TTL switch at `:185`–`:193` already reads `categoryTTLs[primary]` for `.tag`, so `.personalInfo` rows get their category TTL automatically. |
| `Sources/CopyNestCore/Models/Settings.swift` | Add `.personalInfo: .days(7)` to the `categoryTTLs` `.default` map (`:153`). (Decoding tolerates a missing key already — `decodeIfPresent ?? fallback`.) |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Add `case personalInfo` to `CategoryFilter` (`:844`), its `label` ("Personal", `:848`), and its `primaryType` mapping (`→ .personalInfo`, `:859`). The `apply`/`count(for:)` filter machinery then handles it unchanged. |
| `Sources/CopyNestUI/Panel/RowAppearance.swift` | Add `.personalInfo` to `PrimaryType.indicatorColor` (e.g. `.teal`) and `.iconName` (e.g. `"person.text.rectangle"`) so the new category renders a chip/bar like the others (the `switch`es are exhaustive — they MUST gain the case to compile). |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Add one `CategoryTTLRow(label: "Personal Info", binding: ttlBinding(for: .personalInfo))` to the "Per-category retention (TTL)" section (`:251`). |
| `Sources/CopyNestCore/Classifier/FormatMatcher.swift` | No code change — documented here as the email owner. (Optional one-line comment noting `.email` is FormatMatcher's, not the PII stage's, to forestall a future double-emit.) |
| `docs/design.md` §6.3 (layer 5) | Correct the framework note: person names via `NLTagger`, phone + postal address via `NSDataDetector` (not "NLTagger detects … phone numbers"); EN v1, RU/ES/DE/FR v1.1; `.placeName`/`.organizationName` out of v1 scope. |
| `docs/feature-implementation.md` §2 (PII row) / §5 | PII row Planned → Shipped; §5 "Add an `NLTagger` stage" → "`NLTagger` (names) + `NSDataDetector` (phone/address) stage behind a `PIITagging` seam; tags `.personalInfo`; EN v1." |
| `CLAUDE.md` §6 (classifier reference) | Note the NL+NSDataDetector PII layer shipped: tag-only, `.personalInfo` category, EN v1, on-device, no permission. |
| `Tests/CopyNestCoreTests/ClassifierPIITests.swift` **(new)** | The fake-tagger headless suite: stage ordering, `.tag` rule, no-double-emit with FormatMatcher, label→`.personalInfo`, no auto-drop, length-cap. Uses `StubPIITagger`. |
| `Tests/CopyNestCoreTests/SystemPIITaggerTests.swift` **(new)** | The real-tagger suite: unambiguous EN inputs (name/phone/address) + a negative; `contains`-only assertions, model-drift-tolerant. Uses the real `SystemPIITagger`. |

Untouched on purpose: `FormatMatcher`'s patterns (email stays here; the PII stage adds no regex),
`ShannonEntropy`, the crypto/store/index/OCR layers (a PII row is a normal stored row), the
`PasteboardSnapshotting` seam and `CaptureCoordinator`'s read order (no new read), `Info.plist` /
`CopyNest.entitlements` (no permission, no entitlement), `Package.swift` / `project.yml` (no
resource, no dependency, no deployment-target change — `NaturalLanguage` is a system framework, no
`#available` needed).

## Implementation steps

### Step 1: `PIITagging.swift` (the seam + the real NL + NSDataDetector impl)

`Sources/CopyNestCore/Classifier/PIITagging.swift`, GPL header. The protocol keeps the classifier
testable; the `SystemPIITagger` is the ONLY OS-touching code, mirroring `ScreenRecordingDetector`'s
live `detect()` edge.

```swift
import Foundation
import NaturalLanguage

/// The PII detection seam. Injected into `Classifier` so the stage's ordering and rule logic stay
/// pure/unit-testable (a fake returns canned labels) while the real impl runs Apple's on-device
/// NLTagger (person names) + NSDataDetector (phone / postal address). Mirrors the
/// ScreenRecordingDetector split: the live OS call is one impl, the decision is tested through a fake.
public protocol PIITagging: Sendable {
    /// The PII labels present in `text` — a subset of {.personName, .phoneNumber, .postalAddress}.
    /// Never returns .email (FormatMatcher owns that, upstream of this stage). On-device, no network.
    func labels(in text: String) -> Set<ClassifierLabel>
}

/// Production PII tagger. EN-only person-name recognition for v1 (NLTagger NER is language-specific);
/// phone/address via NSDataDetector are language-agnostic. Fully on-device; no permission, no network.
public struct SystemPIITagger: PIITagging {
    /// NSDataDetector is reusable and (per Apple) thread-safe for `matches`; build it once. Requests
    /// ONLY phone + address types, so email/link never re-enter (FormatMatcher already emits .email).
    private static let dataDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue
             | NSTextCheckingResult.CheckingType.address.rawValue
    )

    public init() {}

    public func labels(in text: String) -> Set<ClassifierLabel> {
        var result: Set<ClassifierLabel> = []
        result.formUnion(Self.personNames(in: text))
        result.formUnion(Self.phoneAndAddress(in: text))
        return result
    }

    /// NLTagger .nameType → .personName. EN-gated: only run when the dominant language is English
    /// (v1 scope; RU/ES/DE/FR is feature-08b). .placeName/.organizationName are intentionally
    /// dropped (noisy, not PII in our sense — see decision 1 / the open question).
    private static func personNames(in text: String) -> Set<ClassifierLabel> {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard recognizer.dominantLanguage == .english else { return [] }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        var found: Set<ClassifierLabel> = []
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex,
                             unit: .word, scheme: .nameType, options: options) { tag, _ in
            if tag == .personalName { found.insert(.personName) }
            // .placeName / .organizationName: dropped in v1.
            return found.contains(.personName) ? false : true  // stop early once a name is found
        }
        return found
    }

    /// NSDataDetector → .phoneNumber / .postalAddress. Language-agnostic.
    private static func phoneAndAddress(in text: String) -> Set<ClassifierLabel> {
        guard let detector = dataDetector else { return [] }
        var found: Set<ClassifierLabel> = []
        let range = NSRange(text.startIndex..., in: text)
        detector.enumerateMatches(in: text, range: range) { match, _, stop in
            switch match?.resultType {
            case .some(.phoneNumber): found.insert(.phoneNumber)
            case .some(.address):     found.insert(.postalAddress)
            default: break
            }
            if found.contains(.phoneNumber) && found.contains(.postalAddress) { stop.pointee = true }
        }
        return found
    }
}
```

Notes: `NSDataDetector` is built once (static, optional — a malformed type mask degrades to "no
phone/address," never a crash). The EN gate via `NLLanguageRecognizer` keeps person-name recall
predictable for v1. Person-name enumeration stops early on the first hit (we only need the boolean
"contains a name," not every name). This is the entire OS-touching surface; it is impure, so it is
review-and-real-tagger-tested (Step 6's `SystemPIITaggerTests`), NOT driven by the headless stage
tests.

### Step 2: the `PrimaryType.personalInfo` category + the `isPII` label flag

`Sources/CopyNestCore/Models/ClipItem.swift` — add the category (one case; `CaseIterable` and the
`Codable` raw-string mapping pick it up automatically):

```swift
public enum PrimaryType: String, Codable, Hashable, Sendable, CaseIterable {
    case text
    case link
    case image
    case file
    case color
    case code
    case credential
    case personalInfo   // NEW: a name / phone / postal address (feature-08); tag-only, user-set TTL
    case other
}
```

`Sources/CopyNestCore/Models/ClassifierLabel.swift` — add the PII counterpart of `isCredentialShape`
(no new cases):

```swift
/// True for the NaturalLanguage/NSDataDetector PII labels (and the FormatMatcher email): a clip
/// that should file under PrimaryType.personalInfo so it is filterable + carries the Personal-Info
/// category TTL. PII is tagged, never dropped (design §6.3 layer 5).
public var isPII: Bool {
    switch self {
    case .personName, .postalAddress, .phoneNumber, .email:
        return true
    case .apiKey, .jwt, .awsKey, .gcpServiceAccount, .sshPrivateBlock, .creditCard, .iban, .ssn,
         .githubPAT, .slackToken, .dotenvLine, .bearerToken, .highEntropySecret:
        return false
    }
}
```

### Step 3: the new `Classifier` stage + injection

`Sources/CopyNestCore/Classifier/Classifier.swift` — add the defaulted `pii` dependency (keeps
`Classifier()` source-compatible) and insert the stage AFTER entropy, BEFORE `.none`:

```swift
public struct Classifier: ClassifierProtocol {
    private let entropyThreshold: Double
    private let minHighEntropyLength: Int
    private let pii: PIITagging
    /// Cap the text handed to the OS taggers. 8 KB covers any contact-card-sized clip while bounding
    /// NLTagger/NSDataDetector to a few ms on the capture path; a multi-MB paste is prose/code, not
    /// a name+phone+address, so scanning its tail buys no PII signal (decision 4).
    private static let piiScanCap = 8192

    public init(
        entropyThreshold: Double = 4.0,
        minHighEntropyLength: Int = 20,
        pii: PIITagging = SystemPIITagger()        // defaulted → existing Classifier() calls unchanged
    ) {
        self.entropyThreshold = entropyThreshold
        self.minHighEntropyLength = minHighEntropyLength
        self.pii = pii
    }

    public func classify(text: String?, types: [String]) -> ClassificationOutcome {
        for type in types {
            if let marker = PasteboardMarker(rawValue: type), marker.isSkipMarker {
                return ClassificationOutcome(labels: [], rule: .drop, reason: "marker:\(marker.rawValue)")
            }
        }

        guard let text, !text.isEmpty else { return .none }

        let formatLabels = FormatMatcher.allMatches(in: text)
        if !formatLabels.isEmpty {
            let isCredential = formatLabels.contains { $0.isCredentialShape }
            return ClassificationOutcome(
                labels: formatLabels,
                rule: isCredential ? .shortTTL : .tag,
                reason: "format:\(formatLabels.map(\.rawValue).joined(separator: ","))"
            )
        }

        if let entropyLabel = entropyMatch(in: text) {
            return ClassificationOutcome(labels: [entropyLabel], rule: .shortTTL, reason: "entropy>=\(entropyThreshold)")
        }

        // PII stage (layer 5): runs ONLY on text the format + entropy layers did not claim (they
        // return early), so it never double-emits .email (FormatMatcher owns it). Tag-only — never
        // .drop / .shortTTL. Capped input for perf.
        let scanText = text.count > Self.piiScanCap ? String(text.prefix(Self.piiScanCap)) : text
        let piiLabels = pii.labels(in: scanText)
        if !piiLabels.isEmpty {
            return ClassificationOutcome(
                labels: piiLabels,
                rule: .tag,
                reason: "pii:\(piiLabels.map(\.rawValue).sorted().joined(separator: ","))"
            )
        }

        return .none
    }

    // entropyMatch(in:) unchanged.
}
```

### Step 4: capture-path category derivation (the filter signal)

`Sources/CopyNestCore/Capture/CaptureCoordinator.swift`, the `ClipItem` build at `:195`–`:207`.
ONE line changes — the `primaryType` derivation — preserving credential precedence:

```swift
let item = ClipItem(
    contentRefs: refs,
    primaryType: outcome.labels.contains(where: { $0.isCredentialShape }) ? .credential
               : outcome.labels.contains(where: { $0.isPII }) ? .personalInfo
               : primary,
    // ... rest unchanged
)
```

Nothing else in `handle` changes. The TTL switch (`:185`–`:193`) already routes a `.tag` outcome to
`settings.categoryTTLs[primary]?.ttl()`; once `primary` resolves to `.personalInfo` the row inherits
the Personal-Info category TTL. A `.tag` outcome can never yield `ttl = 0`, so a PII row is never
auto-dropped (done-criterion).

### Step 5: Settings default + UI (TTL, filter, chip)

- **`Settings.swift`** — add `.personalInfo: .days(7)` to the `categoryTTLs` `.default` map
  (`:153`–`:162`). Decoding already tolerates a missing key (`decodeIfPresent ?? fallback`), so an
  on-disk settings file written before this lands simply falls back to the new default.
- **`SettingsView.swift`** — one row in the "Per-category retention (TTL)" section (`:251`):
  ```swift
  CategoryTTLRow(label: "Personal Info", binding: ttlBinding(for: .personalInfo))
  ```
- **`HistoryPanelViewModel.swift`** — extend `CategoryFilter` (`:844`):
  ```swift
  public enum CategoryFilter: String, CaseIterable, Identifiable {
      case all, text, link, image, code, credential, personalInfo
      // label:        case .personalInfo: return "Personal"
      // primaryType:  case .personalInfo: return .personalInfo
  }
  ```
  `apply(matched:filter:)` and `count(for:)` then filter/count the new pill with no further change.
- **`RowAppearance.swift`** — the two `switch`es over `PrimaryType` are exhaustive and MUST gain the
  case to compile:
  ```swift
  // indicatorColor:  case .personalInfo: return .teal
  // iconName:        case .personalInfo: return "person.text.rectangle"
  ```

### Step 6: tests (Step listed in full under Test plan)

Add `ClassifierPIITests.swift` (fake tagger) and `SystemPIITaggerTests.swift` (real tagger). See the
Test plan for the exact case list.

### Step 7: doc sync

- `docs/design.md` §6.3 layer 5: correct to "person names via `NLTagger` `.nameType`; phone numbers
  and postal addresses via `NSDataDetector` (Foundation)"; note EN v1 (RU/ES/DE/FR → v1.1) and that
  `.placeName`/`.organizationName` are out of v1 scope. §6.3's RedactionRule note already says
  "NL → `Tag`" — leave it.
- `docs/feature-implementation.md` §2 (the "NaturalLanguage PII tagging layer" row) Planned →
  Shipped, location `Classifier/PIITagging.swift` + `Classifier/Classifier.swift`; §5 "Add an
  `NLTagger` stage" → the NL+NSDataDetector seam description; the `.personalInfo` category +
  per-category TTL.
- `CLAUDE.md` §6 (classifier reference / §6.3 cross-reference): the PII layer shipped — tag-only,
  `.personalInfo` category, EN v1, on-device, no permission/entitlement.

## Security / invariants note

PII tagging is NOT a redaction feature — it is metadata. State the invariants plainly:

- **THE INVARIANT: PII is tagged, never dropped or short-TTL'd; the user owns the retention.** The
  PII stage emits `rule: .tag` ONLY. The capture-path TTL switch (`CaptureCoordinator.swift:185`)
  routes `.tag` to `settings.categoryTTLs[.personalInfo]` (default `.days(7)`), never `ttl = 0`. A
  Personal-Info row is a fully normal, previewable, pasteable row — `shouldMaskPreview`
  (`HistoryQuery.swift:345`) does NOT mask it (it keys on `.credential` / `redacted` /
  `isCredentialShape`, none of which a PII label trips). This is exactly the done-criterion "nothing
  is auto-dropped."
- **No new read, no new exposure on the capture path.** The stage consumes the SAME decrypted `text`
  the coordinator already read once (`:131`) and passed to `classify`. It adds no pasteboard read,
  no decrypt, no file, no network. `NaturalLanguage` + `NSDataDetector` are on-device — no
  permission, no entitlement, no telemetry.
- **The labels are low-sensitivity metadata, and they live in the not-yet-encrypted metadata
  columns until feature-10.** `classifierLabels` + the `.personalInfo` `primary_type` land in the
  `labels` / `items.primary_type` columns, which are cleartext until SQLCipher whole-DB encryption
  (feature-10). This is acceptable and pre-existing (every clip's `primary_type` and credential
  labels already sit there): an off-device DB copy reveals "row N looked like it contained a contact
  detail," NOT the detail. The PII TEXT itself rides the SAME encrypted payload path as any other
  clip (sealed via `crypto.seal`). feature-10 closes the metadata gap for all categories at once.
- **The detection text is NEVER logged.** The new stage makes no `Logger` call. `noteSkip` logs
  reason + UTI types only (`:248`). A PII clip is a non-skip path, so it produces no skip log at all.
- **No widening of the masking/secret surface.** PII labels are `isCredentialShape == false`, so they
  never promote a row to `.credential`, never trigger Touch-ID-on-reveal, never mask the preview, and
  never block the search index. Credential precedence is preserved in the derivation (a credential
  label still wins over a PII label).

## The macOS version matrix

| API | Availability | vs the 15.0 floor | Gate needed? |
|---|---|---|---|
| `NLTagger` (`.nameType`) | macOS 10.14+ | far below floor | No |
| `NLLanguageRecognizer` | macOS 10.14+ | far below floor | No |
| `NSDataDetector` (`.phoneNumber` / `.address`) | macOS 10.7+ | far below floor | No |

All three are long-available system APIs, well below the macOS 15.0 deployment floor (`Package.swift`
`.macOS(.v15)` + `project.yml` `15.0`). **No `if #available` gate is required** — unlike feature-07's
`accessBehavior` (15.4) and the deferred async detect APIs. The feature runs identically on 15.0–15.3,
15.4+, and 26 Tahoe (it is unrelated to the pasteboard-privacy boundary — it runs on text CopyNest
already holds in memory, not on a pasteboard read). Universal (arm64 + x86_64) is unaffected; both
frameworks are present on Intel.

## Non-goals

- **No auto-redaction of PII.** A name/phone/address is tagged and stored normally; it is never
  dropped, masked, or short-TTL'd by default (design §6.3 layer 5; the done-criterion).
- **No `.placeName` / `.organizationName` tagging in v1.** `NLTagger` emits these under `.nameType`,
  but a place or org is not a personal contact detail and the recall is noisy; v1 emits `.personName`
  only. (Open question to the user — see the out-of-band note.)
- **No non-EN person-name detection in v1.** Person-name NER is EN-gated via `NLLanguageRecognizer`;
  RU/ES/DE/FR is feature-08b. (Phone/address via `NSDataDetector` ARE language-agnostic from v1.)
- **No new `ClassifierLabel` case and no new `RedactionRule`.** Both already exist; this feature is
  the emitting stage + the `.personalInfo` category/TTL/filter wiring.
- **No double-emit of `.email`.** `FormatMatcher` owns `.email` and runs first; the PII stage emits
  only `.personName` / `.phoneNumber` / `.postalAddress`.
- **No async refactor.** `NLTagger`/`NSDataDetector` are synchronous; `classify` and the capture path
  stay synchronous (unlike the deferred async detect APIs of feature-07b).
- **No new permission, entitlement, Info.plist key, dependency, or bundled resource.**

## Test plan

XCTest, the two suites cleanly separated by determinism: the FAKE-tagger suite is the headless,
OS-independent proof of stage ordering / rule / category; the REAL-tagger suite is the small,
drift-tolerant proof that the actual models behave on unambiguous input. This mirrors
`ScreenRecordingDetector`: the pure `detect(windows:)` is heavily tested, the live `detect()` is
exercised once on clear-cut data.

### `ClassifierPIITests.swift` (new, Core — fake `StubPIITagger`, ~7 cases)

A `StubPIITagger: PIITagging` returns a canned `Set<ClassifierLabel>`; injected via
`Classifier(pii:)`. No OS dependency, no model, deterministic.

| # | Test | Locks in |
|---|---|---|
| 1 | `testPIIStageEmitsTagRule` | stub returns `{.personName}` on prose → outcome `rule == .tag`, `labels` contains `.personName` (tag-only, never `.shortTTL`/`.drop`) |
| 2 | `testPIIStageRunsAfterEntropyBeforeNone` | a high-entropy token + a stub that WOULD return `.personName` → outcome is the entropy `.shortTTL` (the entropy stage returns first; PII never runs) — proves ordering |
| 3 | `testFormatMatchBeatsPIIStage` (no-double-emit) | an email string + a stub returning `{.email}` → outcome is FormatMatcher's `.email`/`.tag`, `reason` starts `format:` (NOT `pii:`); the PII stub is never consulted because stage 3 returns early |
| 4 | `testPIIStageProducesPersonalInfoPrimaryType` | drive `CaptureCoordinator.handle` with a classifier whose stub returns `{.phoneNumber}` and a plain-text snapshot → inserted `ClipItem.primaryType == .personalInfo` |
| 5 | `testCredentialBeatsPIIForPrimaryType` | a stub/format combo yielding BOTH a credential label and a PII label → `primaryType == .credential` (precedence) |
| 6 | `testPIIRowIsNotAutoDropped` | stub returns `{.postalAddress}` → row is inserted (not skipped), `expiresAt` is the `.personalInfo` category TTL, NOT nil-from-drop / not `ttl==0` |
| 7 | `testPIIScanCapAppliesToLongText` | a >8 KB text with the trigger only past the cap + a stub asserting it received a ≤8 KB string → confirms the input is capped (the stub records the length it was handed) |

(Plus a one-liner extending `ClassifierTests` is unnecessary — the existing
`testEmailIsTaggedNotShortTTL` already proves email stays `.tag`; case 3 above proves it stays
FormatMatcher's, not the PII stage's.)

### `SystemPIITaggerTests.swift` (new, Core — the REAL `SystemPIITagger`, ~4 cases)

The ONLY suite that runs the OS models. Asserts `contains` (never set-equality) so an OS model update
that shifts a borderline tag doesn't break CI.

| # | Test | Locks in |
|---|---|---|
| 1 | `testRealTaggerDetectsPersonName` | `"John Smith"` → `labels(in:)` contains `.personName` |
| 2 | `testRealTaggerDetectsPhoneNumber` | `"555-867-5309"` → contains `.phoneNumber` |
| 3 | `testRealTaggerDetectsPostalAddress` | `"1 Infinite Loop, Cupertino, CA 95014"` → contains `.postalAddress` |
| 4 | `testRealTaggerIgnoresPlainProse` | `"the meeting is at 3pm to review the fix"` → returns no PII label (a soft negative; if model drift makes it flaky, downgrade to asserting only "no `.postalAddress`") |

### Existing suites — expected ripple

- `ClassifierTests` (10 cases) compile unchanged: `Classifier()` still works (the `pii` param is
  defaulted to `SystemPIITagger()`). NOTE: `testPlainProseIsNotFlagged` (`:60`) uses
  `"Hello, can we meet at 3pm to review the rate-limit fix?"` — verify the REAL `SystemPIITagger`
  finds no person name there (it shouldn't: no capitalized human name). If the default tagger flags
  it, inject a `StubPIITagger(returns: [])` into that one test's classifier OR adjust the prose. This
  is the one back-compat watch-item; the real-tagger suite's negative (case 4) front-runs it.
- `CaptureCoordinatorTests` (the `FakeStore`/`ContentReadRecordingPasteboard` suite): unchanged —
  they inject their own classifier or use the default, and the new `.personalInfo` branch is inert
  unless a PII label is present. Any test that asserts an exhaustive `PrimaryType` set (if one exists)
  gains `.personalInfo`.
- `HistoryPanelViewModel` tests (if they assert `CategoryFilter.allCases`) gain the `.personalInfo`
  pill.

### Suite count

Current suite is **460**. New: ~7 (`ClassifierPIITests`) + ~4 (`SystemPIITaggerTests`) = **~11 new
test methods → ≈471**. The exact figure may shift a case or two; green is the bar. No existing test
is expected to fail (the one watch-item is `testPlainProseIsNotFlagged` against the real tagger,
mitigated above).

## Done-criteria checklist

Restated from `feature-08-natural-language-pii.md` "Done when", split CI-verifiable vs manual.

### CI-verifiable (headless, `swift test`)

- [ ] **A copied address or phone number carries a PII label.** *Verify:* `SystemPIITaggerTests` 2–3
      (real tagger emits `.phoneNumber` / `.postalAddress`) + `ClassifierPIITests` 1/6 (the stage
      surfaces the label with `.tag`).
- [ ] **A copied person name carries a PII label (EN).** *Verify:* `SystemPIITaggerTests` 1.
- [ ] **PII labels are FILTERABLE.** *Verify:* `ClassifierPIITests` 4 (a PII clip → `primaryType ==
      .personalInfo`) + the `CategoryFilter.personalInfo` → `.personalInfo` mapping (a
      `HistoryPanelViewModel` filter test, if added, or the mapping asserted directly).
- [ ] **PII labels DRIVE category TTLs, nothing auto-dropped.** *Verify:* `ClassifierPIITests` 6
      (`expiresAt` = the `.personalInfo` TTL, never `ttl==0`) + the stage's `.tag` rule
      (`ClassifierPIITests` 1).
- [ ] **No double-emit with FormatMatcher (email stays FormatMatcher's).** *Verify:*
      `ClassifierPIITests` 3 + the existing `ClassifierTests.testEmailIsTaggedNotShortTTL`.
- [ ] **Stage runs after entropy, before `.none`.** *Verify:* `ClassifierPIITests` 2.
- [ ] **`swift build` + `swift test` green (≈471), zero warnings; all existing suites pass.**

### Manual (live, user-run — NOT a CI gate)

- [ ] **Copy a contact card / address / phone and see the "Personal" pill populate.** Build/launch,
      copy `"Jane Doe, 1 Infinite Loop, Cupertino, CA 95014, 555-867-5309"`, open the panel, confirm
      the row appears under the Personal filter with the person/teal chip. (UI-automation skill.)
- [ ] **Set the Personal-Info TTL in Settings and confirm a PII row honors it.** Lower the
      Personal-Info TTL, copy a phone number, confirm the row's TTL countdown reflects it.
- [ ] **Confirm a PII row is fully previewable/pasteable (not masked).** The Personal row shows its
      real text in the preview pane and pastes normally — PII is tagged, not redacted.

## Risks / open questions

1. **Model drift across OS versions.** `NLTagger` NER and `NSDataDetector` recall can shift between
   macOS releases. *Mitigation:* the real-tagger suite asserts only `contains` on unambiguous inputs
   (never set-equality), and the headless stage suite (the bulk of coverage) uses a fake, so an OS
   update can't break CI's logic tests. **Low risk.**
- 2. **`.placeName` / `.organizationName` false-positive noise — and whether to tag them at all.**
   v1 drops them (decision 1). If a future product call wants "Personal" to include orgs/places,
   that's an additive change (map them to `.personName` or a new label). **Open question flagged to
   the user.** Risk if added prematurely: noisy `.personalInfo` rows ("London", "Apple").
3. **Person-name false positives/negatives in EN prose.** NER may miss an all-lowercase name or flag
   a capitalized common noun. *Mitigation:* EN-gating + word-unit `.joinNames` enumeration;
   `testPlainProseIsNotFlagged` (real tagger) is the canary. If it proves flaky, that one test injects
   an empty stub and the real behavior is covered by the explicit positive cases only.
4. **Perf on large clips.** `NLTagger`/`NSDataDetector` are O(n). *Mitigation:* the 8 KB scan cap
   (decision 4) bounds the work to a few ms; the stage only runs on text the format+entropy layers
   didn't already claim (so most credential/code clips skip it via early return). **Low risk.**
5. **`testPlainProseIsNotFlagged` back-compat (the one watch-item).** The existing prose test uses
   the default classifier; once the default `pii` is the real tagger, that test now also runs NER.
   *Mitigation:* verify the real tagger finds no name in that exact string (expected); if not, inject
   `StubPIITagger(returns: [])` into that test or adjust the prose. Called out so the implementer
   doesn't mistake it for a regression.
6. **Metadata-column cleartext until feature-10.** The `.personalInfo` flag and labels are cleartext
   in the DB until SQLCipher (feature-10). Pre-existing for all categories; stated in the security
   note. **Acceptable.**

---
*Generated: 2026-06-14*
*Based: docs/plan/feature-08-natural-language-pii.md (the 4 steps + "Done when": PII label on a
copied address/phone, labels filterable + driving category TTLs, nothing auto-dropped); docs/design.md
§6.3 (layer 5 NaturalLanguage: names/addresses/phones tagged not redacted, "NL → Tag", "Skipped when
the format layer already labeled the item", locale EN/RU/ES/DE/FR for v1) + §7.1 (NaturalLanguage
framework); docs/feature-implementation.md §2 (PII row Planned, absent feature-08) + §5 ("Add an
NLTagger stage after the entropy layer … tags names/addresses/phones for filtering and category-TTL,
not auto-redaction; framework only, no permission; location Classifier/Classifier.swift"); source at
HEAD: Sources/CopyNestCore/Classifier/Classifier.swift (the staged pipeline marker→drop /
FormatMatcher.allMatches→.shortTTL|.tag / entropyMatch→.shortTTL / .none; classify(text:types:)
synchronous, ClassifierProtocol) + Classifier/FormatMatcher.swift (the 12 regex patterns incl. .email
at :18, no phone/address regex) + Models/ClassifierLabel.swift (the PII cases .personName/.postalAddress/
.phoneNumber/.email ALREADY EXIST, all isCredentialShape==false; RedactionRule .drop/.storeMasked/
.shortTTL/.tag; ClassificationOutcome.none rule .tag) + Models/ClipItem.swift (PrimaryType cases) +
Models/Settings.swift (categoryTTLs [PrimaryType:TTLOption] + .default map + TTLOption) +
Capture/CaptureCoordinator.swift (handle: the ONE pre-store text read at :131, classify at :132,
label→PrimaryType at :197 — credential derivation — and rule→TTL at :185–193 reading
categoryTTLs[primary]; the OCR re-classify at :332) + Security/ScreenRecordingDetector.swift (the
live-edge detect() / pure detect(windows:) split this plan mirrors) + Storage/HistoryQuery.swift
(shouldMaskPreview keys on .credential/redacted/isCredentialShape at :345 — PII never masked) +
Panel/HistoryPanelViewModel.swift (CategoryFilter at :844 → PrimaryType?, apply/count(for:) filter by
row.primaryType) + Panel/RowAppearance.swift (PrimaryType.indicatorColor/.iconName exhaustive
switches) + Settings/SettingsView.swift (Per-category TTL rows, ttlBinding) + Components/CategoryPill.swift;
AppDelegate.swift:132 (let classifier = Classifier() — zero-arg, the injection must default);
Tests/CopyNestCoreTests/ClassifierTests.swift (Classifier() zero-arg, testEmailIsTaggedNotShortTTL,
testPlainProseIsNotFlagged) + CaptureCoordinatorTests.swift (FakeStore / ContentReadRecordingPasteboard
fakes); CLAUDE.md §5 (15.0 floor pinned in two places, #available discipline, NLTagger/NSDataDetector
far below floor → no gate) + §6 (concealed-by-default, no plaintext logging); Package.swift (.macOS(.v15))
+ project.yml (deploymentTarget 15.0); current suite 460; format model: docs/plan/feature-07-macos26-detect-apis-detailed.md
+ docs/plan/ui-11-about-window-detailed.md*
*Prompt: turn the light feature-08 plan into an implementation-ready plan matching the feature-07/ui-11
detailed format. Resolve the framework split (NLTagger person names + NSDataDetector phone/address, NOT
NLTagger for phone/address as the light plan implies); define the PIITagging determinism seam mirroring
ScreenRecordingDetector (real SystemPIITagger default + StubPIITagger fake) so stage ordering stays
headless-testable, with a separate small real-tagger suite on unambiguous inputs; emit .tag only (nothing
auto-dropped); make PII filterable + TTL-driven via a new PrimaryType.personalInfo derived from the PII
labels (the filter + per-category TTL are PrimaryType-keyed, not label-keyed); reconcile email overlap
(FormatMatcher owns .email, runs first); bound perf (text-only, 8 KB cap, synchronous, same decrypted
text); security (on-device, no permission/entitlement, labels are low-sensitivity metadata in the
not-yet-encrypted columns until feature-10, detection text never logged); EN v1, RU/ES/DE/FR v1.1; a
test list split fake-vs-real with an estimated count off the 460 baseline; the macOS matrix (all three
APIs far below the 15.0 floor → no #available); risks + done-criteria split CI-vs-manual; the metadata
footer.*
