# UI 14 · Capture-animation by category: detailed implementation plan

**Track:** UI  **Order:** 14  **Status:** Done* (2026-06-28; user live pass pending)  **Depends on:** U1 (the `AppSettings` foundation + the `update(settings:)` choke point), U8 (the menu-bar icon states + `pulseCapture` + `ButtonPulseScheduler`, shipped), feature-16 (the `changeMessages` settings observer + the field-count tripwire, shipped), and the capture-commit hook (`CaptureCoordinator.onCapture` → `AppDelegate.handleCaptureCommitted`, shipped).
**Companion to:** `docs/plan/ui-14-capture-animation-by-category.md` (scope + done-criteria).

This expands the ui-14 light plan into a build-ready, test-first plan against HEAD (`feb9651`, suite
**742**). One sentence frames the design: **the single all-or-nothing `captureAnimationEnabled` master
toggle keeps its job, and a new `captureAnimationCategories: Set<PrimaryType>` (default all on) refines
it, so the menu-bar pulse fires only when the master is on AND the captured clip's category is in the
set; the capture-commit hook is extended to carry that category (the `PrimaryType` enum, metadata only,
never content), the pulse decision is a pure `AppSettings.shouldAnimateCapture(for:)` predicate, and the
pulse visual is unchanged and identical for every category (the category never reaches the menu bar).**
The header count and the open panel still refresh on every capture, exactly as today; only the
animation is gated.

## Scope boundary (read before touching a file)

ui-14 is **one new persisted field + one pure pulse predicate + the capture-hook seam change + the
General-tab checklist + the changeMessages/tripwire update**. It adds no new permission, entitlement,
OS API, schema column, or menu-bar visual.

- **ui-14 (this plan) owns:** `AppSettings.captureAnimationCategories` (the `Set<PrimaryType>` + its
  additive init/decode/`.default`), the pure `AppSettings.shouldAnimateCapture(for:)` gate, the
  `changeMessages` line + the field-count tripwire bump, the `CaptureCoordinator.CaptureHandler`
  signature change to carry the committed `PrimaryType`, the `AppDelegate` wiring
  (`handleCaptureCommitted(category:)` reads the gate), the General-tab per-category checklist, and the
  shared `PrimaryType` → settings-label helper that the TTL list, the Sync list, and this checklist all
  use.
- **NOT owned here:** any change to the pulse VISUAL (`MenuBarIconState.capturing`, `pulseCapture()`,
  the green-dot glyph, the scale pop) stays exactly as shipped. The category is consumed by the gate and
  never crosses into `MenuBarController`, so a per-category pulse is structurally impossible (decision
  4). No new section in the Settings sidebar (the checklist lives in the existing General tab).

When in doubt whether a change belongs here, ask: "does a Core/VM unit test prove it without a live
window?" The gate, the seam, the persistence, and the changeMessages line all do; the checklist's
`.disabled(...)` wiring and the live pulse are the only review-/hand-verified parts.

## Current state (read before building; reuse, don't rebuild)

What already exists at HEAD that this plan consumes or amends:

- **The master toggle ships.** `AppSettings.captureAnimationEnabled: Bool` (default `true`) is declared,
  positional-init-defaulted, decoded with `decodeIfPresent ?? fallback`, in `.default`, and covered by
  `changeMessages` ("Capture animation on/off") + the coverage and tripwire tests
  (`Settings.swift:44/101/133/163/213/291`, `AppSettingsChangeMessagesTests.swift:55`). ui-14 keeps it
  as the master and reuses every one of these seams for the new field.
- **The capture-commit hook ships and carries nothing.** `CaptureCoordinator.CaptureHandler` is
  `@Sendable () -> Void` (`CaptureCoordinator.swift:87`), fired at the dedup-bump site
  (`:274 onCapture?()`) and the post-insert site (`:339 onCapture?()`). `AppDelegate` wires it
  (`AppDelegate.swift:235`) to `handleCaptureCommitted()`, which today gates the pulse on the master
  only: `if settings.captureAnimationEnabled { menuBar?.pulseCapture() }` (`:961`), and then refreshes
  the panel + count UNCONDITIONALLY. The category is NOT available at the gate today; ui-14 adds it.
- **The committed `PrimaryType` is computable at BOTH onCapture call sites.** In `handle(...)` the refs
  loop sets `primary` (the raw type derivation) by line `:239`, and the classifier `outcome` is known by
  `:189`. The final stored category is the ESCALATED type built at item construction
  (`:291-293`): `credential` if any label `isCredentialShape`, else `personalInfo` if any `isPII`, else
  `primary`. Both `outcome` and `primary` are in scope at the dedup-bump site (`:270-277`) AND at the
  insert site, so ui-14 can compute the escalated type ONCE and pass it to both (see §3, the security
  correction to the light plan).
- **`Set<PrimaryType>` already round-trips as a settings field.** `syncedCategories: Set<PrimaryType>`
  (`Settings.swift:20/84/119/191/263`) encodes as a JSON array of `PrimaryType` raw-value strings and
  decodes with `decodeIfPresent ?? fallback`. `captureAnimationCategories` copies this proven pattern
  verbatim. `categoryTTLs: [PrimaryType: TTLOption]` is the other `PrimaryType`-keyed precedent.
- **`PrimaryType` has nine cases** (`ClipItem.swift:67-77`), `CaseIterable`, raw-value-`Codable`:
  `text, link, image, file, color, code, credential, personalInfo, other`. Any of the nine can be the
  committed category, so the checklist and the default set both cover all nine.
- **Three places hardcode the same category labels.** The Security-tab TTL list types out "Text",
  "Links", "Images", "Code", "Credentials", "Personal Info", "Colors" by hand
  (`SettingsView.swift:311-317`); the Sync-tab list uses `type.rawValue.capitalized`
  (`:360-368`, which renders the ugly "Personalinfo"); and `CategoryFilter.label` has its own
  panel-facing names ("Secrets", "Personal"). ui-14 adds a shared settings-label helper and routes the
  TTL list, the Sync list, and the new checklist through it (light-plan step 4). The panel
  `CategoryFilter` stays separate (its "Secrets"/"Personal" wording is intentional for the filter chip).
- **The settings-change log is automatic for any field write.** `AppDelegate.update(settings:)` emits
  `AppSettings.changeMessages(since:)` once per changed field through `appLog`; the General-tab toggle
  writes route through `$settings.<field>` → `update(settings:)`. ui-14's new field rides this with no
  per-toggle wiring (feature-16 section).

**Did any of ui-14 already land?** No. The master `captureAnimationEnabled` toggle and the
parameterless `onCapture` are the shipped state; the per-category set, the predicate, the seam change,
and the checklist are unbuilt.

## The design decisions, locked

1. **Storage is `captureAnimationCategories: Set<PrimaryType>`, default = all nine cases.** A set keyed
   by `PrimaryType` (not nine separate `Bool`s) mirrors the shipped `syncedCategories` and reads as "the
   categories that animate". Default `Set(PrimaryType.allCases)`, so a fresh install with the master on
   pulses for every category, identical to today. Decode is `decodeIfPresent ?? fallback` where the
   fallback is `.default.captureAnimationCategories` (all nine): a pre-feature blob loads all-on, so an
   upgrading user sees no behavior change (this is the back-compat contract, like `categoryTTLs`). The
   field is appended to the positional init with a default (`= Set(PrimaryType.allCases)`) so the
   positional init stays source-compatible (the `captureClipboardImages`/`launchAtLogin` precedent).

2. **The pulse decision is one pure predicate in Core: `AppSettings.shouldAnimateCapture(for:)`.** It is
   `captureAnimationEnabled && captureAnimationCategories.contains(category)`. Living on `AppSettings`
   keeps it pure, UI-free, and unit-testable in `CopyNestCoreTests` without a menu bar. The master `&&`
   first means master-off → false for EVERY category regardless of the set, so muting the master is the
   single authoritative off switch (and is what makes the checklist inert, decision 5). The
   `AppDelegate` gate becomes `if settings.shouldAnimateCapture(for: category) { menuBar?.pulseCapture() }`.

3. **The capture hook carries the ESCALATED category, computed once, passed to both call sites.** The
   light plan said "pass `primary` at the dedup-bump call site and `item.primaryType` at the insert call
   site." Passing raw `primary` at the dedup-bump is a **security bug**: `primary` is the pre-escalation
   type, so a re-copied password would report as `.text`, and a user who muted `.credential` (but not
   `.text`) would get a pulse announcing the password on every re-copy. ui-14 instead computes the
   escalated `committedType` once (the same expression already used for `item.primaryType`) after the
   refs loop and before the dedup check, then passes `committedType` to BOTH `onCapture?(committedType)`
   calls and reuses it as the item's `primaryType`. So a credential reports as `.credential` whether it
   is a fresh insert or a dedup-bump, and the mute holds in both paths.

4. **The pulse looks IDENTICAL for every category; the category never reaches the menu bar (security
   rule).** ui-14 changes only WHETHER `pulseCapture()` is called, never HOW it looks. `pulseCapture()`
   stays parameterless and `MenuBarIconState.capturing` keeps its single `("doc.on.clipboard.fill",
   green dot)` visual. The category is consumed by the gate in `AppDelegate` and is never passed into
   `MenuBarController`, so encoding a category in the pulse colour/shape is structurally impossible.
   Rationale: a distinct "credential captured" pulse would itself signal to a shoulder-surfer that a
   secret was just copied, which is exactly what the concealed-by-default mindset forbids. See the
   Security section for the full leak analysis (including the user-configured observation channel and
   why it is acceptable).

5. **The per-category checklist is inert (greyed) when the master is off, but keeps showing the user's
   choices.** Each sub-toggle's checked state reads `captureAnimationCategories.contains(type)` (so a
   greyed list still shows what is selected), and the whole sub-section is `.disabled(!captureAnimation
   Enabled)`. The "disabled when master off" rule is the pure `controlsEnabled(_:)` helper (§4) so it is
   testable without a view; the behavioral consequence (master off → no pulse for anything) is pinned by
   the `shouldAnimateCapture` predicate test.

6. **The checklist and the TTL/Sync lists share one `PrimaryType` → settings-label helper.** A single
   pure `CaptureAnimationCategoryList.settingsLabel(for:)` (in `CopyNestUI`) returns the settings-facing
   name for each of the nine cases. The new checklist, the Security-tab TTL list, and the Sync-tab list
   all call it, so the labels stop being typed out three times (light-plan step 4). The panel-facing
   `CategoryFilter.label` is intentionally separate.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Models/Settings.swift` | Add `public var captureAnimationCategories: Set<PrimaryType>`. Append it (defaulted `= Set(PrimaryType.allCases)`) to the positional init; assign in the init body; decode with `decodeIfPresent(Set<PrimaryType>.self, forKey:) ?? fallback.captureAnimationCategories`; add it to `.default` as `Set(PrimaryType.allCases)`. Add the pure `func shouldAnimateCapture(for category: PrimaryType) -> Bool { captureAnimationEnabled && captureAnimationCategories.contains(category) }`. Add a `changeMessages` line (count form, mirroring `syncedCategories`). |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | Change `CaptureHandler` from `@Sendable () -> Void` to `@Sendable (PrimaryType) -> Void`; update the doc comment to say it carries the committed category (metadata only, no content). In `handle(...)`, compute `let committedType: PrimaryType = …` (the escalated expression) once after `hasPlainText` and before the dedup check; reuse it as the item's `primaryType`; pass it to both `onCapture?(committedType)` calls. |
| `Sources/CopyNestApp/AppDelegate.swift` | Change the `onCapture:` closure to `{ [weak self] category in Task { @MainActor in await self?.handleCaptureCommitted(category: category) } }`; change `handleCaptureCommitted()` to `handleCaptureCommitted(category: PrimaryType)` and its body's pulse line to `if settings.shouldAnimateCapture(for: category) { menuBar?.pulseCapture() }` (the log-purge + panel/count refresh stay unconditional). |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Add the shared `CaptureAnimationCategoryList` helper (`settingsLabel(for:)` + `controlsEnabled(_:)` + the ordered case list). In `GeneralTab`, under the "Animate menu-bar icon on copy" toggle, add a "Pulse for these categories" sub-section: a `Toggle` per `PrimaryType` (label from the helper, bound get/set over `captureAnimationCategories`, like the Sync list), the whole sub-section `.disabled(!settings.captureAnimationEnabled)`. Route the TTL list labels and the Sync list labels through `settingsLabel(for:)`. |
| `Tests/CopyNestCoreTests/AppSettingsChangeMessagesTests.swift` | Add `assertOneLine({ $0.captureAnimationCategories.remove(.text) }, "captureAnimationCategories")` to `testChangeMessagesCoversEveryField`; bump the field-count tripwire `29 → 30`; add the readable-shape assertion for "Animated categories +0 -1". |
| `Tests/CopyNestCoreTests/SettingsStoreTests.swift` | Add `testCaptureAnimationCategoriesRoundTripAndBackCompatAllOn` (subset round-trips; a pre-feature blob loads all nine). |
| `Tests/CopyNestCoreTests/AppSettingsCaptureAnimationTests.swift` **(new)** | The pure `shouldAnimateCapture(for:)` predicate matrix (§8): master-off, master-on+muted, master-on+enabled, the credential-muted case, and the default-all-on case. |
| `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift` | Update the three existing `onCapture` tests to the new `(PrimaryType) -> Void` signature; add the carries-the-right-category cases (text, image, credential fresh insert; credential dedup-bump). |
| `Tests/CopyNestCoreTests/TestSupport.swift` | Extend `CaptureRecorder` to record the carried `PrimaryType` (a thread-safe `[PrimaryType]`), keeping `commits` (the count) for the existing assertions. |
| `Tests/CopyNestUITests/MenuBarIconStateTests.swift` | Add `testCapturingVisualIsFixedAndCarriesNoCategory` (the same-visual security pin, §8). |
| `Tests/CopyNestUITests/CaptureAnimationCategoryListTests.swift` **(new)** | The shared helper: a label for every `PrimaryType` (non-empty + spot-checks), and `controlsEnabled` false when master off / true when on. |
| `docs/feature-implementation.md` | The ui-14 row Planned → Shipped; note no new permission/entitlement/schema, one new persisted field. |
| `docs/ui-design.md` | The menu-bar icon section + §8 Settings ▸ General: note the per-category animation checklist under the master toggle; restate the same-visual security rule. |
| `docs/plan/PROGRESS.md` | Add the ui-14 entry + the new test count. |

**Untouched on purpose:** `MenuBarController.pulseCapture()` / `bounceButton()` / `MenuBarIconState.capturing` (the pulse visual is unchanged, decision 4), the panel/count refresh path (only the animation is gated), the capture skip/classify path, `ClipStore` and the schema (no new column), `CategoryFilter` (its panel-facing labels stay), `CopyNest.entitlements`.

## 1. The settings model (the new field + the predicate)

### The field

In `AppSettings`, beside the existing master toggle:

```swift
/// Which captured categories make the menu-bar icon pulse, when `captureAnimationEnabled` is on
/// (ui-14). Default = every PrimaryType, so the master toggle alone behaves exactly as before. A
/// muted category (removed from the set) stops the pulse for that kind only; the header count and
/// the open panel still update for it. Metadata only: the gate sees the clip's category, never its
/// content. Set, not nine Bools, mirroring `syncedCategories`.
public var captureAnimationCategories: Set<PrimaryType>
```

Additive persistence, copying the `syncedCategories` precedent exactly:

- **`.default`:** `captureAnimationCategories: Set(PrimaryType.allCases)`.
- **positional init:** append `captureAnimationCategories: Set<PrimaryType> = Set(PrimaryType.allCases)`
  (defaulted, so the positional init stays source-compatible), and assign it in the body.
- **`init(from:)`:** `self.captureAnimationCategories = try c.decodeIfPresent(Set<PrimaryType>.self,
  forKey: .captureAnimationCategories) ?? fallback.captureAnimationCategories`. The synthesized
  `CodingKeys` gains the case automatically. A pre-feature blob (no key) loads all nine, so the
  master-on default keeps pulsing for everything, byte-for-byte the old behavior.

### The pure pulse predicate

```swift
/// The ui-14 pulse gate: pulse only when the master animation is on AND this category is animated.
/// Pure, so the menu-bar pulse decision is unit-tested without a status item. The master `&&` is
/// first, so a muted master silences every category regardless of the set (the single off switch).
func shouldAnimateCapture(for category: PrimaryType) -> Bool {
    captureAnimationEnabled && captureAnimationCategories.contains(category)
}
```

This is the only logic the gate needs; `AppDelegate` calls it and nothing else decides whether to pulse.

## 2. The settings UI (the per-category checklist + the shared label helper)

### The shared label helper (light-plan step 4)

A pure helper in `CopyNestUI` (no Core dependency on UI; the label strings are presentation, so they
live where `CategoryFilter.label` already does):

```swift
/// The settings-facing category labels + the checklist's enabled-state, shared by the General-tab
/// animation checklist, the Security-tab TTL list, and the Sync-tab list so the same names aren't
/// typed three times. Pure; unit-tested. The panel's CategoryFilter keeps its own wording ("Secrets").
enum CaptureAnimationCategoryList {
    /// The nine categories in checklist display order (PrimaryType.allCases order).
    static let categories: [PrimaryType] = PrimaryType.allCases

    static func settingsLabel(for type: PrimaryType) -> String {
        switch type {
        case .text:         return "Text"
        case .link:         return "Links"
        case .image:        return "Images"
        case .file:         return "Files"
        case .color:        return "Colors"
        case .code:         return "Code"
        case .credential:   return "Credentials"
        case .personalInfo: return "Personal Info"
        case .other:        return "Other"
        }
    }

    /// The per-category controls are interactive only while the master animation is on; greyed
    /// otherwise (decision 5). The single home of the "disabled when master off" rule, so the view's
    /// `.disabled(...)` reads a tested predicate rather than owning the logic.
    static func controlsEnabled(_ settings: AppSettings) -> Bool { settings.captureAnimationEnabled }
}
```

### The General-tab checklist

In `GeneralTab`, replace the lone master toggle's section with the master + the sub-section:

```swift
Section {
    Toggle("Launch CopyNest at login", isOn: $settings.launchAtLogin)
    Toggle("Animate menu-bar icon on copy", isOn: $settings.captureAnimationEnabled)
}
Section("Pulse for these categories") {
    ForEach(CaptureAnimationCategoryList.categories, id: \.self) { type in
        Toggle(CaptureAnimationCategoryList.settingsLabel(for: type), isOn: Binding(
            get: { settings.captureAnimationCategories.contains(type) },
            set: { isOn in
                if isOn { settings.captureAnimationCategories.insert(type) }
                else { settings.captureAnimationCategories.remove(type) }
            }
        ))
    }
    Text("Unchecked categories still appear in history and update the count; they just don't pulse the icon.")
        .font(.callout)
        .foregroundStyle(.secondary)
}
.disabled(!CaptureAnimationCategoryList.controlsEnabled(settings))
```

The checked state reads set membership directly (so the greyed list still shows the user's choices,
decision 5); the binding's set mutates the set, which routes through `update(settings:)` (the change is
logged and takes effect on the next capture with no relaunch). Then route the TTL-list labels
(`CategoryTTLRow(label: CaptureAnimationCategoryList.settingsLabel(for: .text), …)` for each of its
shown categories) and the Sync-list labels (`Toggle(CaptureAnimationCategoryList.settingsLabel(for:
type), …)` in place of `type.rawValue.capitalized`) through the same helper.

## 3. The seam: carry the committed category to the gate (content-free)

### The signature change

```swift
/// Fired when a copy is committed to history (a fresh insert OR a dedup-bump of an existing row).
/// The single signal the UI uses to refresh the open panel, the header count, and the menu-bar pulse,
/// so every capture path (poll, image, folder-watch) is covered. Carries ONLY the committed category
/// (the PrimaryType enum, metadata) so ui-14 can gate the pulse per category; never any content,
/// preview, or bytes. Runs off the main actor; the handler hops as needed.
public typealias CaptureHandler = @Sendable (PrimaryType) -> Void
```

`PrimaryType` is a fixed category enum (nine string cases), not content. The handler receives the
category and nothing else: no `ContentRef`, no preview snippet, no byte size. The seam stays inside the
existing telemetry rule (which already permits the category + byte size in the metadata-only capture log
line) and is in fact stricter (it carries only the category).

### Compute the escalated category once, pass it to both sites (the security correction)

In `handle(...)`, after `let hasPlainText = …` (line `:260`) and before the dedup check (`:270`), the
classifier `outcome` and the loop's `primary` are both final, so build the escalated category once:

```swift
// The committed category, escalated exactly as the stored row's primaryType is (below): a
// credential/PII label wins over the raw type. Computed ONCE here so the dedup-bump path and the
// insert path report the SAME category. Passing the raw `primary` at the dedup-bump (the light
// plan's wording) would let a re-copied password report as .text and pulse even when the user muted
// .credential, a leak. This keeps the mute honest on both paths.
let committedType: PrimaryType =
    outcome.labels.contains(where: { $0.isCredentialShape }) ? .credential
  : outcome.labels.contains(where: { $0.isPII }) ? .personalInfo
  : primary
```

Then:

- **Dedup-bump site (`:274`):** `onCapture?(committedType)`.
- **Item construction (`:291-293`):** set `primaryType: committedType` (replacing the inline ternary, so
  there is one source of truth for the category).
- **Post-insert site (`:339`):** `onCapture?(committedType)`.

A skip still fires nothing (the `onSkip` paths return before any `onCapture`), so a muted-or-not pulse
only ever follows a real commit, unchanged from today.

### The gate

`AppDelegate.handleCaptureCommitted(category:)`:

```swift
@MainActor
private func handleCaptureCommitted(category: PrimaryType) async {
    if settings.shouldAnimateCapture(for: category) { menuBar?.pulseCapture() }
    if let logStore { Task { await logStore.purge(now: Date()) } }
    // panel + count refresh stay UNCONDITIONAL (only the animation is gated)
    guard !captureRefreshInFlight else { captureRefreshPending = true; return }
    captureRefreshInFlight = true
    defer { captureRefreshInFlight = false }
    repeat {
        captureRefreshPending = false
        await refreshPanelIfNeeded()
        refreshMenuBarCount()
    } while captureRefreshPending
}
```

`pulseCapture()` is still parameterless: the category stops at this gate and never reaches the menu bar.

## 4. Security decision (call it out explicitly)

**Does pulsing per-category leak anything? Decision: keep the pulse visually identical for every
category; gate only WHETHER it fires, never HOW it looks.** This is a security rule the implementer must
follow, not a style preference.

- **The baseline is already observable.** Today the icon pulses on every commit, so "something was
  copied just now" is already visible to anyone watching the menu bar. ui-14 does not add a new
  observation channel for THAT fact; it only lets the user SUPPRESS the pulse for chosen categories.
- **A per-category VISUAL would be a real leak.** If a credential capture produced a distinct pulse
  (a red dot, a lock badge, a different shape), a shoulder-surfer would learn "a password was just
  copied" from the icon alone. That is exactly the concealed-by-default violation CLAUDE.md §6 forbids.
  So the pulse must be the SAME `MenuBarIconState.capturing` visual regardless of category, and ui-14
  enforces this structurally: the category is consumed by `shouldAnimateCapture(for:)` and never passed
  into `MenuBarController`/`pulseCapture()`, so there is no code path that COULD render a per-category
  pulse. `pulseCapture()` stays parameterless.
- **The on/off-per-category channel is user-configured and points the safe way by default.** The default
  is all-on (no per-category signal at all). The privacy-positive use is muting `.credential`, which
  makes copying a password produce NO pulse (the icon stays idle), the better-than-today outcome. The
  only way the on/off state could itself signal something is an inverted config the USER deliberately
  chose (for example, muting everything EXCEPT credentials, so a pulse means "a secret"). That is the
  user's own setting on the user's own screen, against the user's own shoulder-surfer threat model; we
  do not prevent it, but the default never lands there and the metadata-only animation set is logged so
  the choice is auditable. The rule that does the security work is the same-visual rule above.
- **The seam carries metadata only.** `onCapture` carries the `PrimaryType` enum, never content; the
  pulse decision is a `Bool`; nothing about the clip's bytes reaches the icon. Confirmed by the
  signature (`@Sendable (PrimaryType) -> Void`) and the parameterless `pulseCapture()`.

## 5. feature-16 logging

This is a settings change, so it rides the shipped feature-16 plumbing with no new log line:

- **The write is logged automatically.** Editing a checklist toggle writes `captureAnimationCategories`
  through `$settings` → `update(settings:)`, which emits `changeMessages(since:)`. ui-14 adds one entry,
  count form, mirroring `syncedCategories` (metadata only, no category content):

  ```swift
  if old.captureAnimationCategories != captureAnimationCategories {
      let added = captureAnimationCategories.subtracting(old.captureAnimationCategories).count
      let removed = old.captureAnimationCategories.subtracting(captureAnimationCategories).count
      note("Animated categories +\(added) -\(removed)")
  }
  ```

- **The field-count tripwire MUST be bumped** (`29 → 30` in
  `testAppSettingsFieldCountTripwireForChangeLogging`), and the field added to
  `testChangeMessagesCoversEveryField`, or the "every field is covered" guard fails. This is the one
  required test-side bookkeeping change.
- **No new log line at capture time.** The pulse gate logs nothing; the existing metadata-only capture
  activity line (`LogMessage.stored`) is unchanged. The category already flows into that line via the
  stored item, so ui-14 adds no new content to any log.

## 6. Test plan (TDD order, security first)

XCTest. The headless surface is the pure `shouldAnimateCapture` predicate, the persistence round-trip,
the `changeMessages` diff, the coordinator seam (a real `CaptureCoordinator` with a `CaptureRecorder`
spy), the shared label helper, and the fixed capturing visual. The live pulse and the checklist's
`.disabled(...)` greying are hand-/review-verified. Write the failing tests in this order; the
security-relevant ones are flagged.

### Security (write first)

| # | Test | File | Pins | Security |
|---|---|---|---|---|
| 1 | `testShouldAnimateCaptureMasterOffNeverPulsesForAnyCategory` | `AppSettingsCaptureAnimationTests` | master off → `shouldAnimateCapture(for:)` is `false` for EVERY `PrimaryType.allCases`, even with the full set; the master is the single off switch. | yes |
| 2 | `testShouldAnimateCaptureCredentialMutedDoesNotPulse` | `AppSettingsCaptureAnimationTests` | master on, `.credential` removed from the set → `shouldAnimateCapture(for: .credential) == false`, while `.text` (still in the set) → `true`. Copying a password does not announce itself. | yes |
| 3 | `testOnCaptureCarriesCredentialOnFreshInsertNotRawType` | `CaptureCoordinatorTests` | a credential-shaped capture fires `onCapture` with `.credential` (the escalated type), NOT the raw `.text`, so the gate can mute it. | yes |
| 4 | `testOnCaptureCarriesCredentialOnDedupBumpNotRawType` | `CaptureCoordinatorTests` | re-copying the same credential fires the dedup-bump `onCapture` with `.credential`, not `.text` (the §3 correction: a muted credential must not pulse on re-copy). | yes |
| 5 | `testCapturingVisualIsFixedAndCarriesNoCategory` | `MenuBarIconStateTests` | `MenuBarIconState.capturing.symbol == ("doc.on.clipboard.fill", BadgeSpec(symbol: "circle.fill", corner: .topTrailing, tint: .capturing))` and there is no category input to the state; documents that the pulse visual cannot vary by category (decision 4). | yes |
| 6 | `testCaptureAnimationCategoriesBackCompatLoadsAllOn` | `SettingsStoreTests` | a pre-feature blob (`{"maxItems":25}`) loads `captureAnimationCategories == Set(PrimaryType.allCases)`, so an upgrade keeps pulsing for everything (no silent behavior change). | yes |

### Behavior + persistence + the seam

| # | Test | File | Pins | Security |
|---|---|---|---|---|
| 7 | `testShouldAnimateCaptureMasterOnEnabledCategoryPulses` | `AppSettingsCaptureAnimationTests` | master on + category in the set → `true`, for each `PrimaryType`. | no |
| 8 | `testShouldAnimateCaptureMutedCategoryNoPulsePerType` | `AppSettingsCaptureAnimationTests` | master on, one category removed → `false` for that type, `true` for the rest, looped over all nine. | no |
| 9 | `testDefaultAnimatesEveryCategory` | `AppSettingsCaptureAnimationTests` | `.default.captureAnimationCategories == Set(PrimaryType.allCases)` and `.default` pulses for each category. | no |
| 10 | `testCaptureAnimationCategoriesRoundTrip` | `SettingsStoreTests` | save a subset (e.g. `.credential` removed) → load returns the same set. | no |
| 11 | `testOnCaptureCarriesTextForPlainTextClip` | `CaptureCoordinatorTests` | a plain-text fresh insert fires `onCapture` with `.text`. | no |
| 12 | `testOnCaptureCarriesImageForImageClip` | `CaptureCoordinatorTests` | an image clip fires `onCapture` with `.image`. | no |
| 13 | `testOnCaptureStillFiresOncePerCommit` | `CaptureCoordinatorTests` | the three existing onCapture cases (fresh insert, dedup-bump, no-fire-on-skip) still hold under the new signature (counts unchanged). | no |
| 14 | `testChangeMessagesCoversCaptureAnimationCategories` (extend `testChangeMessagesCoversEveryField`) | `AppSettingsChangeMessagesTests` | mutating `captureAnimationCategories` yields exactly one `Setting changed: …` line. | no |
| 15 | `testAppSettingsFieldCountTripwireForChangeLogging` (update) | `AppSettingsChangeMessagesTests` | the Mirror field count is `30` (was `29`); a future field must consciously update it. | no |
| 16 | `testAnimatedCategoriesReadableShape` (extend `testReadableMessageShapes`) | `AppSettingsChangeMessagesTests` | removing one category yields `"Setting changed: Animated categories +0 -1"` (count form, metadata only). | no |
| 17 | `testSettingsLabelForEveryPrimaryType` | `CaptureAnimationCategoryListTests` | each `PrimaryType.allCases` maps to a non-empty label; spot-check `.credential` → "Credentials", `.personalInfo` → "Personal Info", `.link` → "Links". | no |
| 18 | `testCategoryControlsDisabledWhenMasterOff` | `CaptureAnimationCategoryListTests` | `controlsEnabled(settings)` is `false` when `captureAnimationEnabled == false`, `true` when on (the sub-toggle-disabled-when-master-off UI-state predicate). | no |

### Handed to the user (live pass)

- The checklist renders under "Animate menu-bar icon on copy"; turning the master off greys the whole
  list (decision 5) but leaves the checkmarks visible.
- Muting `.credential`, then copying a password: the count and the open panel update, the icon does NOT
  pulse, and the pulse for a non-muted copy (a normal text copy) is unchanged in look.
- Re-copying the same muted credential still does not pulse (the dedup-bump path honors the mute, §3).
- A "Setting changed: Animated categories +0 -1" line lands in Settings ▸ Logs after the edit.

**Suite estimate:** baseline **742** at HEAD (`feb9651`). This adds roughly 18 named cases (the predicate
matrix, the persistence + back-compat round-trips, the four seam cases, the changeMessages/tripwire
updates, the label + disabled-state helper cases, the fixed-visual pin), minus the three onCapture
cases that are amended in place rather than added, netting about **+15**, so expect **~757**. Green is
the bar; the figure may shift by a case or two.

## 7. Done-when (concrete, checkable)

Refined from `ui-14-capture-animation-by-category.md` "Done when", each checkable by a test or a clear
manual step.

- [ ] **A per-category checklist appears under the master animation toggle; unchecking a category stops
      the icon pulsing for that kind while the others still pulse.** *Verify:* tests 2, 7, 8 + the live
      pass.
- [ ] **The master toggle still turns the whole animation off; with it off the per-category list is
      inert (greyed) and nothing pulses.** *Verify:* tests 1, 18 + the live greying check.
- [ ] **Silencing `.credential` means copying a password updates the count + panel but does NOT pulse,
      on a fresh copy AND a re-copy.** *Verify:* tests 2, 3, 4 + the live pass (security-relevant).
- [ ] **The pulse looks identical for every category; the category never reaches the menu bar.**
      *Verify:* test 5 + decision 4 (the parameterless `pulseCapture()`; security-relevant).
- [ ] **A pre-feature settings blob loads with every category animating (no behavior change for existing
      users).** *Verify:* test 6 (security/back-compat).
- [ ] **`captureAnimationCategories` round-trips through `SettingsStore`.** *Verify:* tests 6, 10.
- [ ] **The capture hook carries the committed `PrimaryType` (metadata only) and the gate reads it.**
      *Verify:* tests 3, 4, 11, 12, 13 + review of the `AppDelegate` wiring.
- [ ] **The new field is logged (one metadata-only line) and the field-count tripwire is updated.**
      *Verify:* tests 14, 15, 16.
- [ ] **The TTL list, the Sync list, and the checklist share one label helper.** *Verify:* test 17 +
      code review (no triplicated labels).
- [ ] **`swift build` (0 warnings) and `swift test` green (~757).**

## Security invariants (stated explicitly)

- **Same visual, on/off only.** The pulse is the one `MenuBarIconState.capturing` glyph for every
  category; ui-14 gates only whether it fires. The category is consumed by `shouldAnimateCapture(for:)`
  and never passed to `pulseCapture()`/`MenuBarController`, so a per-category pulse is structurally
  impossible. Pinned by test 5 + decision 4.
- **The mute holds on every capture path.** The escalated category is computed once and passed to both
  the dedup-bump and the insert onCapture, so a re-copied secret reports as `.credential` and stays
  muted. Pinned by tests 3, 4.
- **Metadata only.** The seam carries the `PrimaryType` enum, the pulse decision is a `Bool`, the
  changeMessages line is a count; no clip content reaches the icon or any log. Pinned by tests 5, 16.
- **No silent behavior change on upgrade.** A pre-feature blob loads all categories on, identical to the
  shipped master-on behavior. Pinned by test 6.
- **Core stays UI-free.** The predicate and the field live in `CopyNestCore` (Foundation only); the
  label/disabled helper and the checklist live in `CopyNestUI`; the menu bar never learns the category.

## Risks / open questions (recommendation first; act, don't block)

1. **Showing all nine categories vs a curated subset.** Recommend all nine (matching the Sync list and
   the default set), so every category that can pulse has a toggle and the model and UI can't drift.
   `.file`, `.color`, and `.other` are rare but real committed categories; hiding them would leave a
   pulse the user can't mute. If the list reads long, that is a later cosmetic grouping change, not a
   v1 blocker.
2. **changeMessages: count form vs naming the category.** Recommend the count form ("Animated categories
   +0 -1") to match `syncedCategories`. Naming the muted category would still be metadata (a category is
   not content), but the count form is the established precedent and keeps the one-line-per-edit guard
   simple. Pin whichever ships in test 16.
3. **The escalated-type computation moves up a few lines.** It now sits before the dedup check instead of
   only at item construction. It reads the same `outcome`/`primary` already final at that point, so it is
   a pure relocation with no new read; the item still gets the identical category. Stated so a reviewer
   does not read it as a behavior change.
4. **No live automation this loop.** The pulse render, the greying, and a live muted-credential copy are
   the user's checks (the standing preference: ask before any `copynest-ui-automation` pass). The pulse
   DECISION, the seam, the persistence, and the labels (the unit-testable parts) are fully covered.

---
*Generated: 2026-06-28*
*Based: docs/plan/ui-14-capture-animation-by-category.md (source light plan), docs/plan/ui-13-permissions-settings-detailed.md + docs/plan/feature-14-move-to-secure-reclassify-detailed.md (format/depth/voice model), CLAUDE.md §5-§7, source at HEAD feb9651: Sources/CopyNestCore/Models/{Settings,ClipItem,ClassifierLabel}.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestUI/MenuBar/{MenuBarIconState,MenuBarController}.swift, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (CategoryFilter.label), Sources/CopyNestApp/AppDelegate.swift (onCapture wiring + handleCaptureCommitted), Tests/CopyNestCoreTests/{AppSettingsChangeMessagesTests,SettingsStoreTests,CaptureCoordinatorTests,TestSupport}.swift, Tests/CopyNestUITests/MenuBarIconStateTests.swift, docs/plan/PROGRESS.md (suite 742)*
*Prompt: Expand the ui-14 light plan into an implementation-ready TDD plan: the captureAnimationCategories Set<PrimaryType> field (default all-on, additive decode), the pure AppSettings.shouldAnimateCapture(for:) gate, the CaptureCoordinator.CaptureHandler -> (PrimaryType) signature carrying the ESCALATED committed category at both onCapture sites (the security correction to passing raw `primary`), the same-visual-regardless-of-category security rule (category never reaches the menu bar; pulseCapture stays parameterless), the General-tab per-category checklist + shared label helper, the feature-16 changeMessages line + field-count tripwire bump, and the security-first test plan with the security-relevant cases flagged.*
