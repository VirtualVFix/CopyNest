# Feature 07 · macOS detect APIs + accessBehavior: detailed implementation plan (SDK-revised)

**Track:** Feature  **Order:** 7  **Status:** Shipped (2026-06-14; accessBehavior core; async detect deferred to feature-07b)  **Depends on:** none (extends the
shipped capture seam: `PasteboardSnapshotting` / `SystemPasteboardSnapshot` / `PasteboardPoller`
/ `CaptureCoordinator.handle`, and the `InMemoryPasteboardSnapshot` test fake)
**Companion to:** `docs/plan/feature-07-macos26-detect-apis.md` (scope + done-criteria)

> **Revision note (read first).** This plan was rewritten against the **real macOS 26.2 SDK**
> headers (`NSPasteboard.h` / `NSPasteboardItem.h`) on a host running 15.7.7. The earlier draft was
> written WITHOUT the headers and got the central API model wrong: it modeled a synchronous
> `detectedTypes()` "drop-in for `types()`" and a `PasteboardAccess` enum with invented cases
> (`alwaysAllow / askEveryTime / never / unknown` mapped from non-existent `.askEveryTime` /
> `.neverAllow` labels). **The SDK truth:** (a) `accessBehavior` is a *synchronous* read-only
> property with cases `Default / Ask / AlwaysAllow / AlwaysDeny`; (b) the three detection methods
> (`detectPatterns` / `detectMetadata` / `detectValues`) are all **async** (`NS_REFINED_FOR_SWIFT`
> → Swift `async throws`) and **pattern/metadata-based**, not a synchronous UTI list; (c) the
> existing synchronous `types()` UTI list is *already* the no-read shape-learning channel the
> markers→denied→classifier funnel runs on. So the must-ship core is the **synchronous
> `accessBehavior` reflection + an `accessDenied` skip**; the existing `types()` funnel is **kept
> as-is**; the **async detect APIs are DEFERRED** (full surface recorded below for a follow-on).
> All of this gates on `if #available(macOS 15.4, *)` — confirmed correct against the SDK
> (`API_AVAILABLE(macos(15.4))` on every symbol) — NOT `26.0`.

This is the implementation-ready plan against HEAD (`cdbe0b3`). One sentence frames the design:
**CopyNest reflects the OS-owned per-app pasteboard choice by adding a synchronous, read-only
`pasteboardAccess` member to the `PasteboardSnapshotting` seam — a CopyNest-owned `PasteboardAccess`
enum mapped from `NSPasteboard.accessBehavior` behind `if #available(macOS 15.4, *)` (`.unknown`
below) — and `CaptureCoordinator.handle` gains an `accessDenied` skip that short-circuits BEFORE
any content read when the behavior is `.alwaysDeny`, while the existing synchronous `types()`
funnel (markers → denied-source → classifier) is kept verbatim because it already learns a clip's
shape without reading storable bytes and without alerting; the whole change is unit-testable
headless because the test fakes supply a canned `pasteboardAccess` exactly the way they supply
`types()` today, and the async pattern/metadata detect APIs are deferred with their exact
signatures recorded for a follow-on.** This is a SECURITY feature: it exists to honor the user's
per-app choice (`.alwaysDeny` is the hardest stop — no read at all) and to keep CopyNest on the
no-alert side of the Tahoe privacy boundary. The shippable, CI-testable work is the seam + the
`15.4` availability gate + the `accessBehavior` reflection + the `accessDenied` decision branch +
unit tests; the ≤50-LOC on-device prototype that confirms the no-byte-read path actually avoids the
alert is a MANUAL, user-run step on real Tahoe hardware (it cannot be a headless gate).

## Overview

What exists at HEAD that this plan builds on:

- **The capture funnel is already detect-before-read** (`CaptureCoordinator.handle`,
  `CaptureCoordinator.swift:108`). It reads `snapshot.types()` ONCE — the synchronous UTI list,
  which is metadata, not content, and does NOT alert — then runs three checks over that list
  WITHOUT reading storable bytes: `markerSkipReason(in: types)` (the nspasteboard skip markers,
  `:111`/`:243`), the denied-source check (`:116`), and `classifier.classify(text:types:)`
  (`:121`–`:126`; this DOES pull one utf8 string — the single acknowledged pre-store read, see
  decision 2) — and only then loops `snapshot.data(forType:)` to read bytes for storage
  (`:133`–`:150`). **This is exactly the feature GOAL's "learn shape without reading bytes, read
  contents only for items kept" — it is already satisfied by `types()`.** The only thing missing is
  honoring the user's per-app `accessBehavior` choice, which this plan adds as a short-circuit at
  the TOP of `handle`, before any of the existing funnel runs.
- **`PasteboardSnapshotting` is the one seam every reader goes through**
  (`PasteboardPoller.swift:10`): `changeCount`, `types() -> [String]`, `data(forType:)`,
  `string(forType:)`. The real `SystemPasteboardSnapshot` (`:17`) maps each to
  `NSPasteboard.general`. This protocol is exactly where the synchronous `pasteboardAccess`
  reflection is added so the real impl gates on `#available` and the fakes supply a canned value.
- **The test fakes already inject the type list.** Four conformers implement
  `PasteboardSnapshotting`: the production `SystemPasteboardSnapshot` and `InMemoryPasteboardSnapshot`
  (`InMemoryPasteboardSnapshot.swift:11`, used by `ScreenshotWatcher`), and the test-only
  `FakePasteboard` / `ContentReadRecordingPasteboard` (`CaptureCoordinatorTests.swift:562` / `:539`)
  and `MutableSnapshot` (`PasteboardPollerTests.swift:49`). The crux fake is
  **`ContentReadRecordingPasteboard`** (`:539`): it returns a canned `types()` but RECORDS every
  `data()`/`string()` content access, and the marker-skip tests assert `contentReads == []` —
  proving the skip fires before any byte is read (`CaptureCoordinatorTests.swift:29`/`:50`). The new
  `accessDenied` test EXTENDS this exact fake: it gains a canned `pasteboardAccess`, and the new
  skip test asserts the SAME `contentReads == []` invariant for `.alwaysDeny`.
- **`ScreenRecordingDetector` is the in-repo precedent for an `#available`/OS-gated AppKit seam
  with a pure, headless-tested decision** (`Security/ScreenRecordingDetector.swift`). It splits the
  live OS call (`detect()` → `CGWindowListCopyWindowInfo`, `:40`) from the PURE decision
  (`detect(windows:)`, `:49`) that the tests drive with canned data. The reflection seam here
  follows the same split: the thin OS-touching edge lives in `SystemPasteboardSnapshot` behind
  `#available`; the decision (the `accessDenied` short-circuit) lives in `CaptureCoordinator` and is
  unit-tested through the fake. **This plan invents NO new pattern.**
- **`PasteboardMarker` / `PasteboardUTI`** (`Models/PasteboardMarkers.swift`) define the skip
  markers (`ConcealedType` / `TransientType` / `AutoGeneratedType`, plus `source` for attribution)
  and the UTI constants. The funnel reuses `markerSkipReason` verbatim — markers stay the FIRST
  content gate after the `accessDenied` short-circuit.
- **The poll→handle path is one closure** (`AppDelegate.swift` `startPolling`). The poller ticks at
  most once per real `changeCount` change (`PasteboardPoller.swift:97`–`108`, with the own-write
  skip-marker logic at `:99`–`106`), the closure resolves the frontmost app, and calls
  `coordinator.handle(snapshot:sourceBundleID:sourceAppName:)`. NOTHING in this path changes: the
  reflection is entirely inside `handle` and inside the snapshot impl, so the poller, the own-write
  logic, and the AppDelegate wiring are untouched.
- **`NSPasteboardUsageDescription` already ships** (`Info.plist`): "CopyNest reads the clipboard to
  keep an encrypted history you can search and paste with ⌥⌘V." Onboarding screen 2
  (`docs/ui-design.md` §7.2; `OnboardingView.swift` "Choose **Always Allow**") already frames the
  per-app permission. This plan reads `accessBehavior` to REFLECT that choice; it requests no new
  entitlement (feature-implementation.md §3: "`accessBehavior` + `detectPatterns`/`detectValues` …
  AppKit API (no entitlement)").

The binding rules this plan inherits:

- **CLAUDE.md §5 / §6 detect-then-read (THE invariant):** "Always detect first; only read contents
  when you actually intend to store/show an item the user wants." The `types()` funnel already
  embodies this; the new `accessDenied` branch must NEVER read contents on the skip path.
- **CLAUDE.md §5 version matrix:** deployment target is macOS 15.0 (pinned in `Package.swift`
  `.macOS(.v15)` and `project.yml` `deploymentTarget.macOS: "15.0"`, which must stay in sync). Any
  newer-than-target API is gated behind `if #available(...)`. `accessBehavior` is
  `API_AVAILABLE(macos(15.4))` in the SDK header (confirmed), available from 15.4 (dev-preview,
  opt-in via `EnablePasteboardPrivacyDeveloperPreview`) and ENFORCED on 26 Tahoe. This plan's gate
  is `15.4`, justified in decision 4.
- **CLAUDE.md §6 telemetry / §5.4 capture pipeline:** asking for `types()` / reading
  `accessBehavior` is free (no alert, no byte read); reading bytes is the gated action; nothing
  about a capture logs content (skip logs are reason + UTI types only,
  `CaptureCoordinator.swift:238`).
- **The pure-seam / injectable-fake discipline** (ScreenRecordingDetector, the OCR seam, the whole
  capture suite): the OS-touching code is a thin `#available` branch in the snapshot impl;
  everything a unit test reaches is the decision in `handle`, driven by an injected fake. No test
  touches a real `NSPasteboard`.

### The decisions, locked (SDK-revised)

1. **`accessBehavior` reflection is the must-ship core — synchronous, headless-testable.** The
   SDK header declares it as a plain synchronous property:
   ```objc
   @property (readonly, assign) NSPasteboardAccessBehavior accessBehavior API_AVAILABLE(macos(15.4));
   ```
   (Swift: `NSPasteboard.accessBehavior: NSPasteboard.AccessBehavior`.) Reading it does NOT read
   pasteboard contents and does NOT alert — it reflects the choice the user made in the system
   prompt. CopyNest does NOT set it (read-only; the OS owns it). The enum
   `NSPasteboardAccessBehavior` (Swift `NSPasteboard.AccessBehavior`) has exactly these cases (from
   the header, verbatim):
   - `NSPasteboardAccessBehaviorDefault = 0` → Swift `.default`
   - `NSPasteboardAccessBehaviorAsk = 1` → Swift `.ask`
   - `NSPasteboardAccessBehaviorAlwaysAllow = 2` → Swift `.alwaysAllow`
   - `NSPasteboardAccessBehaviorAlwaysDeny = 3` → Swift `.alwaysDeny`

   CopyNest models this as its own `enum PasteboardAccess { case allow, ask, deny, unknown }` (named
   for what the app DOES, not the AppKit label, so the seam stays version-agnostic and the fake can
   inject any value). The mapper (`15.4`-gated):
   - `.alwaysDeny` → `.deny` (the hardest stop)
   - `.alwaysAllow` → `.allow`
   - `.ask` → `.ask`
   - `.default` → `.ask` (treat the unset/OS-decides value as ask, which proceeds)
   - pre-15.4 / unavailable → `.unknown` (proceed; those OS versions have no privacy alert to honor)
   - `@unknown default` → `.unknown` (a future label must degrade to *proceed*, NEVER silently to
     `.deny`, so an unrecognized value can never stop capture)

   `handle` short-circuits ONLY on `.deny`: `noteSkip(.accessDenied, types)` and return BEFORE any
   content read. `.allow` / `.ask` / `.default(→.ask)` / `.unknown` all PROCEED — **CopyNest does
   not try to suppress the OS ask prompt; the OS owns it.** On `.ask` the app attempts the read and
   the OS mediates; detect-first (the existing `types()` funnel) keeps the number of gated reads to
   the minimum (one per stored item).

2. **Keep the existing `types()`-based no-read funnel exactly as-is.** `NSPasteboard.general.types`
   returns the UTI list present. That is **metadata, not content** — it does NOT trip the alert, and
   the existing markers/denied/classifier funnel already runs on it WITHOUT reading storable bytes
   (the concealed-marker test proves zero content reads). **This already satisfies the feature
   GOAL** ("learn a clip's shape without reading bytes, and read contents only for items the user
   keeps"): the funnel learns shape from the UTI list, and the only storable-byte read is the
   `data(forType:)` loop that runs solely for an item being inserted. The one acknowledged pre-store
   read — the classifier's single `snapshot.string(forType: utf8PlainText)` (`:121`) — exists today,
   is the SAME read CopyNest already makes, and is kept AS-IS (it is skipped entirely on the
   `.deny` path). **This plan adds NO new read and does NOT swap the source of the type list.** The
   prior draft's `detectedTypes()` "richer synchronous type list" abstraction is removed entirely:
   there is no synchronous detect-API type list in the SDK — the detect APIs are async and
   pattern-based (decision 3), and the synchronous `types()` list is already the right no-read
   shape-learning channel.

3. **Async `detectPatterns` / `detectMetadata` / `detectValues`: DEFERRED (recommended), with the
   exact API surface recorded for a follow-on.** All three are `NS_REFINED_FOR_SWIFT`
   completion-handler methods in the header → Swift `async throws`, all `API_AVAILABLE(macos(15.4))`.
   Recorded from the SDK verbatim so the follow-on starts from truth:

   | Swift signature (refined) | Reads contents? | Alerts the user? | Returns |
   |---|---|---|---|
   | `func detectPatterns(for patterns: Set<NSPasteboard.DetectionPattern>) async throws -> Set<NSPasteboard.DetectionPattern>` | **No** ("without notifying the person") | **No** | the subset of requested patterns the contents match |
   | `func detectMetadata(for types: Set<NSPasteboard.MetadataType>) async throws -> [NSPasteboard.MetadataType: Any]` | **No** | **No** | e.g. `.contentType` → a `UTType` |
   | `func detectValues(for patterns: Set<NSPasteboard.DetectionPattern>) async throws -> [NSPasteboard.DetectionPattern: Any]` | **YES — reads contents on a match** | **YES — alerts** | the matched values themselves |

   `NSPasteboard.DetectionPattern` cases (all `API_AVAILABLE(macos(15.4))`): `.probableWebURL`,
   `.probableWebSearch`, `.number`, `.link`, `.phoneNumber`, `.emailAddress`, `.postalAddress`,
   `.calendarEvent`, `.shipmentTrackingNumber`, `.flightNumber`, `.moneyAmount`. **There is NO
   "password" / "secret" / "concealed" pattern.** `NSPasteboard.MetadataType` has `.contentType`
   (→ `UTType`).

   **Why deferred for feature-07:**
   - **It is async; the capture poll tick is synchronous.** `PasteboardPoller.run`'s tick boundary
     is `await tick(snapshot)` (`PasteboardPoller.swift:107`) and `handle` is already `async`, but
     the *snapshot reads* (`types()`, `data()`, `string()`, the new `pasteboardAccess`) are all
     synchronous protocol members. Threading an `async` `detectPatterns` call through the seam means
     making the protocol's read members async — a real refactor of the capture path and every fake.
     **Feature-07 must NOT become an async refactor of capture.**
   - **The patterns don't include secrets.** Our sensitivity model is concealed/transient/
     auto-generated markers + the entropy/Luhn classifier. None of the 11 detection patterns is a
     credential/secret shape, so a `detectPatterns` pass adds marginal signal to *our* decision (it
     would tell us "this looks like an email/URL/phone", which the classifier already handles from
     the one text read).
   - **`detectValues` alerts and reads — it is OFF the no-read/no-alert path.** It must never be
     used for shape-learning. Only `detectPatterns` / `detectMetadata` are no-read/no-alert.
   - **None of it is meaningfully verifiable headless.** Whether a real `NSPasteboard` returns a
     given pattern set is an OS behavior invisible to `swift test` (same reason the
     `SystemPasteboardSnapshot` edge is review-and-manual, not unit-tested).

   **No thin async probe is included.** A `detectPatterns`-only probe could be argued "clean", but
   it cannot be shown headless-testable (its only effect is on the impure OS edge), its signal is
   marginal for our secret-focused model, and adding an async member to the seam pulls the whole
   protocol toward async for no CI-provable gain. The honest call is full deferral with the surface
   above recorded. A follow-on plan (feature-07b) can, if desired, add an `async`
   `detectedPatterns()` member behind `#available` and re-architect the classifier to consume it —
   that is a separate, async-aware piece of work.

4. **Availability gate is `if #available(macOS 15.4, *)`, NOT `macOS 26.0` — confirmed against the
   SDK.** Every relevant symbol in `NSPasteboard.h` is annotated `API_AVAILABLE(macos(15.4))`
   (`accessBehavior`, all three detect methods, `NSPasteboardDetectionPattern`,
   `NSPasteboardMetadataType`). Gating on `26.0` would refuse to call an API the OS makes available
   at 15.4, leaving a 15.4–15.x user on the legacy byte-reading path — and on a 15.4 machine with
   the dev-preview flag ON, that user WOULD face the very prompt the feature exists to defuse. The
   deployment floor stays 15.0 (15.0–15.3 has neither the API nor the alert; legacy behavior is
   correct there). Therefore:
   - **`#available(macOS 15.4, *)`** → read `accessBehavior` and map it. This is the path that
     matters on 26 (enforced) AND on a 15.4 dev-preview machine.
   - **else (15.0–15.3)** → `pasteboardAccess` is `.unknown` (proceed); the existing `types()`
     funnel is unchanged and already satisfies detect-before-read.

   There is NO separate macOS-26 branch: 26 runs the same `15.4+` code; it is simply the release
   where the OS enforces the prompt, which is precisely what the no-read path defuses. **Final gate:
   `if #available(macOS 15.4, *)`.** This requires a doc-sync step: the light plan,
   `feature-implementation.md` §5, and `design.md` §0.5 / §2.3 / §5.4 currently say `26.0`; they are
   corrected to 15.4-available / 26-enforced (Step 6). (No longer flagged as an open disagreement —
   the SDK settles it: the symbols are `macos(15.4)`.)

5. **Seam shape for testability: ONE read-only member on `PasteboardSnapshotting`, real impl gated
   on `#available`, fakes supply a canned value via a protocol-extension default so existing fakes
   compile unedited.** The protocol gains a single synchronous member:
   ```swift
   var pasteboardAccess: PasteboardAccess { get }   // the user's per-app choice; .unknown below 15.4
   ```
   A protocol-extension default `var pasteboardAccess: PasteboardAccess { .unknown }` means **every
   existing conformer keeps compiling with no edit** — `SystemPasteboardSnapshot` and
   `InMemoryPasteboardSnapshot` override it explicitly, and the test fakes
   (`FakePasteboard`, `ContentReadRecordingPasteboard`, `MutableSnapshot`) inherit `.unknown` for
   free (so `.unknown != .deny` → they all proceed exactly as today). Only the NEW `accessDenied`
   test opts into a canned `.deny` / `.allow` / `.ask`. (Confirmed: those five are the ONLY
   conformers in the tree.) **`detectedTypes()` from the prior draft is NOT added** — there is no
   synchronous detect-API list; `types()` stays the funnel's input.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Capture/PasteboardAccess.swift` **(new)** | The CopyNest-owned `enum PasteboardAccess { case allow, ask, deny, unknown }` (`Sendable, Equatable`), plus a `15.4`-gated `init(_ behavior: NSPasteboard.AccessBehavior)` mapper with the REAL cases (`.alwaysAllow→.allow`, `.ask→.ask`, `.alwaysDeny→.deny`, `.default→.ask`, `@unknown default→.unknown`). Small, pure, no UI; the AppKit type never leaks past Core's edge. |
| `Sources/CopyNestCore/Capture/PasteboardPoller.swift` | Add `var pasteboardAccess: PasteboardAccess { get }` to the `PasteboardSnapshotting` protocol; add a protocol extension with the default `{ .unknown }` so existing conformers need no edit; implement it in `SystemPasteboardSnapshot` behind `if #available(macOS 15.4, *)` (`PasteboardAccess(NSPasteboard.general.accessBehavior)`), `.unknown` below. `types()` / `data()` / `string()` unchanged. |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | In `handle`: (a) add `case accessDenied` to `SkipReason`; (b) read `snapshot.pasteboardAccess` first and, if `.deny`, `noteSkip(.accessDenied, snapshot.types())` and return BEFORE any content read. NO other change — `let types = snapshot.types()` stays (decision 2); the markers/denied/classifier funnel and the `data(forType:)` storable-bytes loop are untouched. |
| `Sources/CopyNestCore/Capture/InMemoryPasteboardSnapshot.swift` | Add `pasteboardAccess` (stored, default `.unknown`) with an optional init param, so `ScreenshotWatcher`'s synthesized snapshots are source-compatible and unchanged, and tests can inject a value. |
| `Sources/CopyNestApp/AppDelegate.swift` | (Optional, thin, deferrable) read `SystemPasteboardSnapshot().pasteboardAccess` at launch / after an `accessDenied` skip and, when `.deny`, surface the "Always Allow required" state per `ui-design.md` §7.2. No capture-path change here — the `accessDenied` skip already lives in the coordinator. Verified live, not a headless gate. |
| `docs/design.md` §0 / §0.5 / §2.3 / §5.4 | Correct the gate `26.0` → `15.4` (adopt where available; 26 is enforcement). §0.5 "macOS 26 detect APIs / `accessBehavior` … Not called" → "`accessBehavior` reflected via `pasteboardAccess` on `PasteboardSnapshotting`, gated `15.4+`; `.alwaysDeny` short-circuits as `accessDenied`; async detect APIs deferred (feature-07b)." §2.3: correct the `accessBehavior` case list to `default / ask / alwaysAllow / alwaysDeny`. |
| `docs/feature-implementation.md` §2 (row 73) / §5 (line 241) | Row 73 `accessBehavior` Planned → Shipped (gated `15.4+`, no new entitlement); `detectPatterns/detectValues/detectMetadata` → Deferred (feature-07b). §5 "Fork the read … behind `if #available(macOS 26.0, *)`" → reflect `accessBehavior` behind `macOS 15.4`; the no-read shape-learning is the existing `types()` funnel; async detect deferred. |
| `CLAUDE.md` §5 (status line, 163–167) | Update "Adopting the 15.4 `detectPatterns`/`detectValues` APIs is a tracked enhancement, not yet wired" → `accessBehavior` is now reflected via the `pasteboardAccess` seam (gated `15.4+`), with an `accessDenied` skip for `.alwaysDeny`; the `types()` funnel is the no-read shape-learning channel; the async `detectPatterns`/`detectMetadata`/`detectValues` APIs remain deferred (feature-07b). |
| `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift` | Extend `ContentReadRecordingPasteboard` (and where needed `FakePasteboard`) with an optional `pasteboardAccess` init param (default `.unknown`); add the `accessDenied` short-circuit cases (see Test plan). Existing call sites compile unchanged (defaulted). |
| `Tests/CopyNestCoreTests/PasteboardAccessTests.swift` **(new)** | The `PasteboardAccess` mapper: each `NSPasteboard.AccessBehavior` case maps to the right CopyNest case under `15.4`; `.unknown` fallback never becomes `.deny`. (~3 cases.) |

Untouched on purpose: `PasteboardPoller`'s own-write/`changeCount` logic (the reflection is inside
`handle` and the snapshot impl, not the poll loop), `Models/PasteboardMarkers.swift` (markers reused
verbatim), the store/crypto/index/OCR layers (the storable-bytes read path and everything after it
is unchanged), `Info.plist` / `CopyNest.entitlements` (`NSPasteboardUsageDescription` already ships;
no new entitlement), `project.yml` / `Package.swift` (no resource, no dependency, no
deployment-target change; the `15.4` gate is a runtime `#available`, the floor stays `15.0`).

## Implementation steps

### Step 1: `PasteboardAccess.swift` (the CopyNest-owned access enum + the real 15.4 mapper)

`Sources/CopyNestCore/Capture/PasteboardAccess.swift`, GPL header. A small, pure value so the AppKit
`NSPasteboard.AccessBehavior` type never leaks past Core's edge and the fake can inject any value
headless.

```swift
#if canImport(AppKit)
import AppKit

/// The user's per-app pasteboard-read choice, reflected from `NSPasteboard.accessBehavior`
/// (read-only; the OS owns it, CopyNest never sets it). Named for what CopyNest DOES with the
/// value — not the AppKit label — so the capture seam stays version-agnostic and the test fakes
/// can inject any value with no OS dependency. `.unknown` is the pre-15.4 / unavailable case,
/// treated as "proceed" because those OS versions have no privacy alert to honor.
public enum PasteboardAccess: Sendable, Equatable {
    case allow      // NSPasteboardAccessBehaviorAlwaysAllow
    case ask        // NSPasteboardAccessBehaviorAsk (and .default — the OS decides; proceed)
    case deny       // NSPasteboardAccessBehaviorAlwaysDeny — the hardest stop, never read
    case unknown    // pre-15.4 / unavailable / unrecognized — proceed
}

public extension PasteboardAccess {
    /// Map the AppKit value (15.4+). Kept next to the enum so the AppKit type is confined to
    /// Core's edge. `.default` (unset / OS-decides) maps to `.ask`, which proceeds. A future or
    /// unrecognized raw value degrades to `.unknown` (proceed) via `@unknown default` — NEVER to
    /// `.deny`, so an unhandled label can never silently stop capture.
    @available(macOS 15.4, *)
    init(_ behavior: NSPasteboard.AccessBehavior) {
        switch behavior {
        case .alwaysAllow: self = .allow
        case .ask:         self = .ask
        case .alwaysDeny:  self = .deny
        case .default:     self = .ask
        @unknown default:  self = .unknown
        }
    }
}
#endif
```

These case spellings are taken from the macOS 26.2 SDK header verbatim
(`NSPasteboardAccessBehaviorDefault/Ask/AlwaysAllow/AlwaysDeny` → Swift `.default/.ask/.alwaysAllow/.alwaysDeny`),
so no on-device verification of the labels is needed. The `@unknown default` future-proofs a 27+
addition.

### Step 2: extend `PasteboardSnapshotting` + `SystemPasteboardSnapshot` (the 15.4-gated reflect)

In `PasteboardPoller.swift`, add ONE member to the protocol plus a defaulted extension, and
implement it in the real snapshot behind `#available`.

```swift
public protocol PasteboardSnapshotting: Sendable {
    var changeCount: Int { get }
    func types() -> [String]
    /// The user's per-app read choice, reflected from `NSPasteboard.accessBehavior` (15.4+),
    /// `.unknown` below. Synchronous, read-only, no byte read, no alert. CopyNest never writes it.
    var pasteboardAccess: PasteboardAccess { get }
    func data(forType type: String) -> Data?
    func string(forType type: String) -> String?
}

public extension PasteboardSnapshotting {
    /// Default: no per-app choice known → proceed. Conformers with no access API (the test fakes,
    /// ScreenshotWatcher's synthesized snapshots) inherit this for free — a no-op delta, exactly
    /// the behavior below 15.4.
    var pasteboardAccess: PasteboardAccess { .unknown }
}
```

`SystemPasteboardSnapshot` (the real OS edge — the ONLY place that touches `NSPasteboard`, mirroring
how `ScreenRecordingDetector.detect()` is the only place touching `CGWindowList`):

```swift
public var pasteboardAccess: PasteboardAccess {
    if #available(macOS 15.4, *) {
        return PasteboardAccess(NSPasteboard.general.accessBehavior)
    } else {
        return .unknown
    }
}
```

This is the entire OS-touching edge. It is a synchronous property read (the header declares
`accessBehavior` synchronous `readonly`), so there is no async bridging and no change to the seam's
shape. It is impure (touches `NSPasteboard.general`), so it is review-and-manual, not unit-tested;
the mapper it delegates to (Step 1) IS unit-tested.

### Step 3: `CaptureCoordinator.handle` — the `.deny` short-circuit (one new SkipReason)

`Sources/CopyNestCore/Capture/CaptureCoordinator.swift`. ONE surgical addition at the TOP of
`handle`, plus one new `SkipReason`. Everything from the existing `types()` read down is unchanged.

```swift
public enum SkipReason: String, Sendable {
    case concealedMarker
    case transientMarker
    case autoGeneratedMarker
    case deniedSource
    case accessDenied        // NEW: the user set accessBehavior = .alwaysDeny for CopyNest
    case oversizedImage
    case oversizedText
    case empty
    case duplicate
    case classifierDrop
}

public func handle(snapshot: PasteboardSnapshotting, sourceBundleID: String?, sourceAppName: String?) async {
    // accessBehavior == .alwaysDeny: the user told the OS not to let us read. Stop BEFORE any
    // content read — including the classifier's text read below and `types()`-driven funnel.
    // Reflect the choice; never write it (the OS owns it). This is the hardest stop.
    if snapshot.pasteboardAccess == .deny {
        noteSkip(.accessDenied, snapshot.types())   // types() is metadata: no byte read, no alert
        return
    }

    let types = snapshot.types()   // UNCHANGED — the synchronous UTI list the funnel filters on

    if let skip = markerSkipReason(in: types) {       // markers stay the FIRST content gate
        noteSkip(skip, types)
        return
    }

    if let bundleID = sourceBundleID, settings.deniedBundleIDs.contains(bundleID) {
        noteSkip(.deniedSource, types)
        return
    }

    let text = snapshot.string(forType: PasteboardUTI.utf8PlainText)   // the one pre-store read
    let outcome = classifier.classify(text: text, types: types)
    if outcome.rule == .drop {
        noteSkip(.classifierDrop, types)
        return
    }

    // ... UNCHANGED from here: the data(forType:) storable-bytes loop, size checks, dedupe,
    //     insert, index, purge/capacity, OCR. Contents are read ONLY for the item being stored.
}
```

Notes: the `.deny` short-circuit is placed FIRST (before even the marker check) because it is the
hardest stop — if the user said deny, the app must not so much as read the type list for a decision
beyond logging the skip. `noteSkip(.accessDenied, snapshot.types())` logs the UTI list only (no
content), consistent with §6 telemetry — and `types()` is a non-reading metadata call, so even the
skip log triggers no byte read and no alert. The marker → denied → classifier order is otherwise
preserved exactly, so all existing `CaptureCoordinatorTests` still pass (their fakes inherit
`pasteboardAccess == .unknown`, so the new branch is a no-op: `.unknown != .deny`).

### Step 4: `InMemoryPasteboardSnapshot` — canned access for the fake

`Sources/CopyNestCore/Capture/InMemoryPasteboardSnapshot.swift`. Add the one member with an
overridable default so `ScreenshotWatcher` is unaffected and tests can inject a value.

```swift
public struct InMemoryPasteboardSnapshot: PasteboardSnapshotting, Sendable {
    public let changeCount: Int
    private let payload: [String: Data]
    private let access: PasteboardAccess     // NEW: canned access (defaults to .unknown)

    public init(changeCount: Int,
                payload: [String: Data],
                pasteboardAccess: PasteboardAccess = .unknown) {
        self.changeCount = changeCount
        self.payload = payload
        self.access = pasteboardAccess
    }

    public func types() -> [String] { Array(payload.keys) }
    public var pasteboardAccess: PasteboardAccess { access }
    public func data(forType type: String) -> Data? { payload[type] }
    public func string(forType type: String) -> String? {
        payload[type].flatMap { String(data: $0, encoding: .utf8) }
    }
}
```

(`ScreenshotWatcher` constructs `InMemoryPasteboardSnapshot(changeCount:payload:)` with the new
param defaulted, so it is source-compatible and behaviorally identical — synthesized file snapshots
are always `.unknown` → proceed, which is correct.)

The test fakes in `CaptureCoordinatorTests.swift` get the same treatment **only where a new test
needs it**: `ContentReadRecordingPasteboard` gains an optional `pasteboardAccess` init param
(defaulting to `.unknown`) so the new `accessDenied` test can inject `.deny`/`.allow`/`.ask` while
still recording content reads; existing tests that construct it with just `types:` keep compiling
via the default. `FakePasteboard` similarly gains an optional `pasteboardAccess` param (defaulted),
used by the new proceed-path tests only. `MutableSnapshot` (`PasteboardPollerTests.swift`) needs no
edit — it inherits the `.unknown` extension default.

### Step 5: AppDelegate (optional, thin, deferrable) — reflect `.deny` in the UI

`Sources/CopyNestApp/AppDelegate.swift`. The capture-path behavior (the `accessDenied` skip) is
already complete in the coordinator. This step only REFLECTS the state to the user, per
`ui-design.md` §7.2: read `SystemPasteboardSnapshot().pasteboardAccess` at launch (and optionally on
an `accessDenied` skip via the existing `onSkip` hook) and, when `.deny`, surface a banner /
onboarding re-prompt ("Always Allow required"). No capture logic here; no test gate — verified on the
live checklist. If the project prefers to defer the UI surface entirely, the capture-side
`accessDenied` skip stands alone and is fully testable; the banner is a follow-up.

### Step 6: doc sync (correct 26.0 → 15.4; record the async deferral)

- `docs/design.md` §0 (line 25) / §0.5 (line 66) / §2.3 (line 146) / §5.4: change the planned fork
  gate from `if #available(macOS 26.0, *)` to `if #available(macOS 15.4, *)` (adopt where available;
  26 is enforcement). §0.5 line 66 "macOS 26 detect APIs / `accessBehavior`. Not called; no
  `if #available(macOS 26)` capture fork." → "`accessBehavior` reflected via `pasteboardAccess` on
  `PasteboardSnapshotting`, gated `15.4+`; `.alwaysDeny` short-circuits as `accessDenied`. Async
  detect APIs (`detectPatterns`/`detectMetadata`/`detectValues`) deferred — feature-07b." §2.3 line
  146: correct the case list to `default / ask / alwaysAllow / alwaysDeny` (the SDK names).
- `docs/feature-implementation.md` §2 row 73: `accessBehavior` Planned → Shipped (gated `15.4+`, no
  new entitlement); `detectPatterns/detectValues/detectMetadata` → Deferred (feature-07b). §5 lines
  241–245: the reflect is `macOS 15.4`, not `26.0`; the no-read shape-learning is the existing
  `types()` funnel; async detect deferred.
- `CLAUDE.md` §5 status (lines 163–167): `accessBehavior` reflected via the `pasteboardAccess` seam
  (gated `15.4+`) with an `accessDenied` skip for `.alwaysDeny`; the `types()` funnel is the no-read
  shape-learning channel; the async detect APIs remain deferred.

### Step 7 (MANUAL, on-Tahoe): the ≤50-LOC feasibility prototype — NOT a CI gate

Per the light plan's "Done when" and design.md §12.550, the user runs this on real macOS Tahoe (or a
15.4 machine with the dev preview enabled) to confirm the no-byte-read path actually avoids the
alert and that `.alwaysDeny` is honored. Exact setup:

```bash
# Enable the developer preview of the privacy alert for CopyNest's bundle id (15.4+):
defaults write ai.copynest.CopyNest EnablePasteboardPrivacyDeveloperPreview -bool yes
# (Reset the per-app TCC choice between runs if needed:)
#   tccutil reset Pasteboard ai.copynest.CopyNest
```

Then, in a disposable ≤50-LOC harness (or a temporary debug menu item), exercise:
1. **No-read path:** poll `changeCount`, call `types()` and read `pasteboardAccess` — confirm NO
   alert appears (asking for types/behavior is free).
2. **Storable read path:** read `data(forType:)` for an item — confirm the alert appears at most
   once per app (and respects the user's subsequent always/ask/deny choice).
3. **`.alwaysDeny` path:** set the app's choice to "Never" in the prompt, copy something — confirm
   `pasteboardAccess` reads `.deny`, the coordinator logs `skip accessDenied`, and reads no bytes
   (the `accessDenied` short-circuit).

This is a FEASIBILITY check, disposable, hand-run; it does not ship and is not part of `swift test`.

## Security / invariants note

This IS a security feature — it honors the user's per-app choice and keeps CopyNest on the
no-alert side of the Tahoe privacy boundary. State the invariant plainly:

- **THE INVARIANT: reflect/detect first, read storable contents only for an item being stored, never
  read on a skip path; `.alwaysDeny` is the hardest stop (no read at all).** The order in `handle`
  is: read `pasteboardAccess` (synchronous, no byte read, no alert) → `.deny`? short-circuit
  (`accessDenied`, not even `types()`-driven funnel runs) → `types()` (non-reading metadata) →
  markers? skip → denied source? skip → classify (the one pre-store text read) → drop? skip → ONLY
  THEN the `data(forType:)` storable-bytes loop for the row being inserted. No `data()` byte is read
  on ANY skip path (accessDenied / concealed / transient / auto-generated / denied / classifierDrop).
  This is exactly what the existing `ContentReadRecordingPasteboard` zero-content-read tests prove
  today; the new `accessDenied` test EXTENDS that proof to the `.deny` path.
- **`.alwaysDeny` is the hardest stop.** When the user told the OS "Never," the fork returns before
  any read — including the classifier's text read. The app reflects the choice; it never overrides
  it and never writes `accessBehavior`. `.ask` / `.default` / `.allow` / `.unknown` all proceed; the
  OS owns the ask prompt and CopyNest does not try to suppress it.
- **Reflection adds no exposure.** `pasteboardAccess` is a synchronous property read on 15.4+ (no
  byte read, no alert) and collapses to `.unknown` below 15.4. The existing `types()` funnel is
  unchanged. Skip logs remain reason + UTI types only (`CaptureCoordinator.swift:238`) — never
  content, per §6 telemetry. `noteSkip` logs the reason + UTI list only; it never logs content.
- **No new attack surface.** No new entitlement (`NSPasteboardUsageDescription` already ships), no
  Keychain, no network, no new persisted state, no new resource. The change is a thin
  `#available`-gated synchronous read of one OS value plus one decision branch.
- **The one acknowledged pre-store read is unchanged, not new.** The classifier's single
  `string(forType: utf8PlainText)` read (`:121`) exists today and is the SAME read; this feature does
  not add it, and the `.deny` path skips it entirely. Tightening the classifier to a pattern-only
  (no-string-read) classify — possibly using the deferred async `detectMetadata`/`detectPatterns` —
  is out of scope (feature-07b) and could only further reduce reads.
- **The deferred async detect APIs do not weaken anything by being deferred.** `detectValues` READS
  and ALERTS, so it must never be on the shape-learning path; deferring it keeps CopyNest strictly on
  the no-read/no-alert channel (`types()` + `accessBehavior`). When/if `detectPatterns` is adopted in
  feature-07b, it is no-read/no-alert and additive.

## The macOS version matrix (kept in sync with CLAUDE.md §5)

| macOS | Privacy alert | CopyNest path | Why |
|---|---|---|---|
| 15.0 – 15.3 (Sequoia) | None (legacy) | `pasteboardAccess` → `.unknown` (proceed); `types()` funnel unchanged | No `accessBehavior` API and no alert; the existing `types()` funnel already satisfies detect-before-read. |
| 15.4 – 15.x (Sequoia, dev preview) | Dev-preview only, opt-in via `EnablePasteboardPrivacyDeveloperPreview` | `#available(macOS 15.4, *)` → mapped `accessBehavior`; `.alwaysDeny`→`accessDenied` skip | The API EXISTS here (`API_AVAILABLE(macos(15.4))`). This is why the gate is 15.4, not 26. |
| 26.x (Tahoe) | **Enforced for end users** | SAME `15.4+` code (no separate branch) | 26 is where the prompt is enforced — the no-read `types()` path defuses it and the `.alwaysDeny` short-circuit honors the user's enforced choice. |
| 27.x+ | Continued tightening | SAME `15.4+` code | Forward-compatible; `@unknown default` in the access mapper degrades a new `NSPasteboardAccessBehavior` value to `.unknown` (proceed), never `.deny`. |

Deployment floor stays **macOS 15.0** (`Package.swift` `.macOS(.v15)` + `project.yml`
`deploymentTarget.macOS: "15.0"`, kept in sync per CLAUDE.md §5). The `15.4` gate is a runtime
`#available` inside `SystemPasteboardSnapshot`, not a floor change.

## Non-goals

- **No async refactor of the capture path.** The seam's read members stay synchronous. Adopting the
  async `detectPatterns`/`detectMetadata`/`detectValues` (all `async throws` in the SDK) is a
  separate, async-aware follow-on (feature-07b), not this feature.
- **No `detectValues` on any path.** It reads contents and alerts; it is off the no-read/no-alert
  channel by definition.
- **No synchronous "detected type list" abstraction.** The SDK has no such thing; `types()` is the
  synchronous no-read shape channel and is kept.
- **No floor raise to 26 and no separate macOS-26 code path.** 26 runs the same `15.4+` code; it is
  the enforcement release, not a distinct branch.
- **No write to `accessBehavior`.** It is `readonly` in the SDK; the OS owns the choice; the app
  reflects it and never sets it.
- **No new entitlement or Info.plist key.** `NSPasteboardUsageDescription` already ships; the
  `accessBehavior` read needs no entitlement (feature-implementation.md §3). Apple's emerging
  usage-string key (design.md §2.3) is not adopted until finalized.
- **No suppression of the OS prompt.** On `.ask` (and `.default`) the app does not pre-empt or hide
  the system alert; detect-first only minimizes the number of gated reads (one per stored item).
- **The onboarding re-prompt UI is a thin reflect, deferrable.** The capture-side `accessDenied`
  skip is the in-scope, tested deliverable; the banner/re-prompt (Step 5) is a follow-up verified
  live.

## Test plan

XCTest, all headless/injectable — no real `NSPasteboard`, no OS dependency, no sleeps (the access
value is injected through the fake exactly like `types()` is today). The `.deny` short-circuit in
`handle` and the `PasteboardAccess` mapper are the whole testable surface; the
`SystemPasteboardSnapshot` `#available` branch (the OS-touching `accessBehavior` read) is the impure
edge, confirmed by the manual on-Tahoe prototype (Step 7), NOT unit-tested. This mirrors the
ScreenRecordingDetector split (the pure `detect(windows:)` is tested; the live `detect()` is not).

### Added to `CaptureCoordinatorTests.swift` (Core, ~5 new cases)

Extends the `ContentReadRecordingPasteboard` zero-content-read pattern. All drive
`CaptureCoordinator.handle` with a fake that supplies a canned `pasteboardAccess` and records every
content access.

| # | Test | Locks in |
|---|---|---|
| 1 | `testAccessDenyShortCircuitsWithoutAnyContentRead` | `pasteboardAccess == .deny` → `onSkip == .accessDenied`, **zero `data()`/`string()` reads**, zero inserts (the hardest stop: not even the classifier text read fires) — via `ContentReadRecordingPasteboard`, asserting `contentReads == []` |
| 2 | `testAccessAllowProceedsAndStores` | `.allow` + plain text → stored once (proceeds exactly as today) |
| 3 | `testAccessAskProceeds` | `.ask` → proceeds and stores (the app attempts the read; the OS mediates the prompt) |
| 4 | `testAccessUnknownProceeds` (default fake) | `.unknown` (the protocol-extension default / pre-15.4) → proceeds, identical to the pre-feature path (back-compat for every existing fake) |
| 5 | `testDenyBeatsMarkersAndDeniedSource` | `.deny` AND a concealed marker AND a denied bundle id all present → the skip is `.accessDenied` (the `.deny` short-circuit is first), `contentReads == []` |

(No `detectedTypes`-funnel cases — there is no detected-types swap in this revision; the existing
21 `CaptureCoordinatorTests` already cover the `types()` funnel and remain unedited.)

### `PasteboardAccessTests.swift` (new, Core, ~3 cases, 15.4-gated)

The enum mapper, guarded by `if #available(macOS 15.4, *)` (the test host / CI is ≥15.4; the SDK is
26.2 so the symbols compile):

| # | Test | Locks in |
|---|---|---|
| 1 | `testMapsAllFourBehaviors` | `.alwaysAllow`→`.allow`, `.ask`→`.ask`, `.alwaysDeny`→`.deny`, `.default`→`.ask` |
| 2 | `testDefaultProceedsNotDeny` | `.default` maps to a PROCEED value (`.ask`), never `.deny` (an unset choice must not stop capture) |
| 3 | `testEnumEquatableForDenyAndUnknown` | `.deny`/`.unknown`/`.allow`/`.ask` compare as the `handle` branch uses them (cheap guard that the case used in the short-circuit is the one the mapper produces) |

### Verified by review / manual on-Tahoe, NOT unit test

- **The `SystemPasteboardSnapshot.pasteboardAccess` `#available` branch** — the actual
  `NSPasteboard.general.accessBehavior` read. Review confirms it is confined to the one impl behind
  `#available(macOS 15.4, *)` with the `.unknown` fallback; the MANUAL on-Tahoe prototype (Step 7)
  confirms the read reflects the user's choice and the no-read path avoids the alert.
- **The AppDelegate `.deny` reflect UI** (Step 5, if built): review + live (the "Always Allow
  required" banner appears when the user chose Never).
- **CI suite stays green and unchanged elsewhere:** every existing `CaptureCoordinatorTests` /
  `PasteboardPollerTests` / `ScreenshotWatcherTests` passes unedited (the protocol-extension default
  keeps all fakes compiling; the new `handle` branch is a no-op for `.unknown`).

Suite count: 452 → **≈460** (5 + 3 = 8 new test methods). Smaller than the prior draft's ≈15 because
the async detect APIs are deferred and there is no detected-types funnel to re-prove. The exact
figure may shift a case; green is the bar. Expected ripple: none in the existing suite — the new
protocol member has a default, the new `handle` branch is inert for the existing fakes (`.unknown`),
and no existing call site changes.

## Done-criteria checklist

Restated from `feature-07-macos26-detect-apis.md` "Done when", split CI-verifiable vs manual.

### CI-verifiable (headless, `swift test`)

- [ ] **`accessBehavior == .alwaysDeny` short-circuits before any read (the hardest stop).**
      *Verify:* `CaptureCoordinatorTests` 1 + 5 (`.accessDenied`, `contentReads == []`, `.deny` beats
      markers/denied) + `PasteboardAccessTests` 1 (`.alwaysDeny` → `.deny`).
- [ ] **`accessBehavior` is reflected correctly for every value.** *Verify:* `PasteboardAccessTests`
      1–3 (allow/ask/deny/default mapping; `.default` proceeds; `.unknown`/unhandled never becomes
      `.deny`).
- [ ] **Contents are never read on a skip path (the security invariant), and the no-read shape
      funnel is intact.** *Verify:* `CaptureCoordinatorTests` 1 (the new `accessDenied` zero-read)
      plus the EXISTING marker-skip zero-content-read tests (concealed/transient/auto-generated),
      which remain green — proving the kept `types()` funnel still reads no bytes on a skip.
- [ ] **Proceed paths unchanged; no new entitlement; capture path otherwise unchanged.** *Verify:*
      `CaptureCoordinatorTests` 2/3/4 (allow/ask/unknown store identically) + no `*.entitlements` /
      `Info.plist` diff (review).
- [ ] **`swift build` and `swift test` green (≈460), zero warnings.**

### Manual, on-Tahoe (or 15.4 dev preview) — user-run, NOT a CI gate

- [ ] **A normal copy triggers at most the expected one-time per-app prompt.** *Verify:* the Step 7
      prototype paths 1–2 on real Tahoe (`EnablePasteboardPrivacyDeveloperPreview` set): the no-read
      path (`types()` + `pasteboardAccess`) raises no alert; the storable read raises it at most once
      per app.
- [ ] **The ≤50-LOC prototype confirms the no-byte-read path avoids the alert.** *Verify:* Step 7
      path 1 (disposable harness; design.md §12.550).
- [ ] **`.alwaysDeny` honored end-to-end.** *Verify:* Step 7 path 3 — set the app's choice to Never;
      `pasteboardAccess` reads `.deny`, capture logs `skip accessDenied`, no bytes read; and (if Step
      5 built) the "Always Allow required" banner appears.

## Risks / open questions

1. **The deferred async detect surface is recorded but unverified-on-device.** The async
   `detectPatterns` / `detectMetadata` / `detectValues` signatures and the no-read/no-alert vs
   read+alert split are taken from the macOS 26.2 SDK header (authoritative), but their runtime
   behavior on Tahoe is not exercised by this feature. feature-07b owns adopting them; until then
   the no-read channel is `types()` + `accessBehavior` only. **Low risk — deferral means no async
   surface ships now.**
2. **`accessBehavior` runtime semantics on a real device.** The header settles the *type* (sync,
   readonly, four cases) and the *availability* (`macos(15.4)`), so the code compiles and the mapper
   is fully unit-tested. What the OS actually returns for a given user choice, and whether a
   `.alwaysDeny` read attempt fails vs returns nil, is confirmed by the Step 7 prototype, not by CI.
   The `.deny` short-circuit means CopyNest never *attempts* the read under deny regardless.
3. **The classifier's pre-store string read remains** (`:121`) — unchanged from today, skipped on the
   `.deny` path. It is the one acknowledged pre-store read. Tightening `classify` to run off the
   deferred async `detectMetadata`/`detectPatterns` (no string read) would reduce reads further and is
   feature-07b; it cannot increase exposure. Noted so a reviewer doesn't flag the read as a
   regression.
4. **`.ask` / `.default` behavior is the OS's, not the app's.** On ask the app proceeds and the OS may
   prompt on the gated storable read; detect-first only minimizes the count (one per stored item).
   CopyNest cannot suppress or pre-empt the prompt, and does not try. Mitigation if the cadence feels
   heavy: onboarding nudges toward "Always Allow" (already screen 2), not a code change.
5. **ScreenshotWatcher / synthesized snapshots.** `InMemoryPasteboardSnapshot.pasteboardAccess`
   defaults to `.unknown`, so the file-ingestion path always proceeds — no behavior change. That
   caller constructs the snapshot with the new param defaulted. Noted for completeness.

---
*Generated: 2026-06-14 (SDK-revised)*
*Based: docs/plan/feature-07-macos26-detect-apis.md (the 4 steps + done-criteria incl. the ≤50-LOC prototype); the macOS 26.2 SDK headers NSPasteboard.h / NSPasteboardItem.h (authoritative — accessBehavior is a synchronous readonly property API_AVAILABLE(macos(15.4)) with cases Default/Ask/AlwaysAllow/AlwaysDeny; detectPatterns/detectMetadata/detectValues are NS_REFINED_FOR_SWIFT async throws, detectValues reads+alerts, the others do not; DetectionPattern has 11 cases none of which is a secret; MetadataType.contentType→UTType); CLAUDE.md §5 (pasteboard-privacy: detect-then-read, 15.4 API / 26 enforcement, EnablePasteboardPrivacyDeveloperPreview, the 15.0 floor pinned in two places, the tracked-but-not-wired status) + §6 (nspasteboard skip markers, detect-then-read polling note); docs/design.md §0 (version table) + §2.3 (accessBehavior + detect model; case list corrected) + §3 + §5.4 + §6.5 + §12.550 (the disposable ≤50-LOC feasibility prototype); docs/feature-implementation.md §2 row 73 + §3 + §5 (the planned fork, no new entitlement, risk low); docs/ui-design.md §7.2 (the onboarding accessBehavior re-prompt); source at HEAD cdbe0b3: Sources/CopyNestCore/Capture/PasteboardPoller.swift (the PasteboardSnapshotting protocol changeCount/types/data/string; SystemPasteboardSnapshot; the own-write/poll loop) + CaptureCoordinator.swift (handle: types()→markerSkipReason→deniedBundleIDs→classifier→data(forType:) loop; SkipReason; noteSkip logs reason+UTI only at :238) + InMemoryPasteboardSnapshot.swift (the ScreenshotWatcher fake) + Models/PasteboardMarkers.swift (PasteboardMarker + PasteboardUTI) + Security/ScreenRecordingDetector.swift (the OS-gated AppKit seam split into a live edge + a pure unit-tested decision); Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift (ContentReadRecordingPasteboard zero-content-read fake at :539 + FakePasteboard at :562 + FakeStore) + PasteboardPollerTests.swift (MutableSnapshot at :49; no-sleep style); Package.swift (.macOS(.v15)) + project.yml (deploymentTarget 15.0); format model: docs/plan/ui-10-update-notes-detailed.md + docs/plan/ui-11-about-window-detailed.md*
*Prompt: REVISE the feature-07 detailed plan against the real macOS 26.2 SDK. Replace the wrong central abstraction (synchronous detectedTypes() drop-in + invented PasteboardAccess cases) with the SDK truth: synchronous accessBehavior reflection (cases Default/Ask/AlwaysAllow/AlwaysDeny) as the must-ship core via a CopyNest PasteboardAccess enum + mapper on the PasteboardSnapshotting seam (read-only member, protocol-extension default so existing fakes compile unedited, real SystemPasteboardSnapshot reads it behind #available(macOS 15.4, *), .unknown below); a new accessDenied SkipReason short-circuiting handle BEFORE any read when .alwaysDeny (always/ask/default/unknown proceed); KEEP the existing synchronous types() no-read funnel as-is (it already learns shape without reading bytes / reads contents only for kept items); DEFER the async detectPatterns/detectMetadata/detectValues with their exact async throws signatures + the no-alert(detectPatterns/detectMetadata) vs read+alert(detectValues) distinction recorded for feature-07b; gate 15.4 not 26.0 (confirmed against the SDK) with a doc-sync step; a smaller headless test matrix (~8) extending the ContentReadRecordingPasteboard zero-content-read proof for the .deny short-circuit + the mapper.*
