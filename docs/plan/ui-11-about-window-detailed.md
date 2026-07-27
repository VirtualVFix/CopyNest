# UI 11 · Custom About + Acknowledgements: detailed implementation plan

**Track:** UI  **Order:** 18  **Status:** Done* (2026-06-14; user live pass pending)  **Depends on:** ui-08 (the `MenuBarController.Action.about` case + the popover's About row + `AppDelegate.showAbout`), ui-10 (the `showWhatsNew` window pattern + its OWN `whatsNewCloseObserver` / `restoreAccessoryPolicyWhenWhatsNewCloses`; the `Bundle.module`-on-CopyNestCore `.process` resource bundling with NO project.yml sources entry; the injectable-loader + real-bundle-canary shape from `ReleaseNotesLoader` / `ReleaseNotesTests`)
**Companion to:** `docs/plan/ui-11-about-window.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (64fc669). It names the exact files, the
pure testable seams (the acronym `AttributedString` builder, the version-string formatter, the
`Acknowledgements` model + injectable license loader), the bundled license texts, the About
window mirroring `showWhatsNew`, and the button actions. One sentence frames the design: **a new
`AboutView` (a retained `NSWindow` hosting SwiftUI, built once with its OWN close observer
`aboutCloseObserver`, exactly like `showWhatsNew`) replaces `orderFrontStandardAboutPanel`, shows
the icon / name / version+build / tagline / the exact CopyNest acronym / a one-line security
statement / copyright + GPL v3, and its buttons open the website + source repo, the bundled GPL
text, the existing What's New window, and an `AcknowledgementsView` that lists GRDB +
KeyboardShortcuts (both MIT) with their FULL bundled license texts plus the app's own GPL v3 -- the
license texts ride `Bundle.module` on CopyNestCore via `.process`, read through an injectable
loader, proven shipped by a real-bundle canary.** This is the lowest-security-surface plan in the
set: no clipboard content, no crypto, no Keychain, no network, no new entitlement. The only real
care is **GPL compliance** (bundle the dependency licenses + display the app's own GPL), the
**own-close-observer** (don't clobber the Settings or What's New restorer), and reproducing the
**CopyNest acronym letter-for-letter**.

## Overview

What exists at HEAD that this plan builds on:

- **`AppDelegate.showAbout()` is a two-line stub.** It calls
  `NSApp.activate(ignoringOtherApps:)` then `NSApp.orderFrontStandardAboutPanel(nil)`
  (`AppDelegate.swift:638`). THIS PLAN replaces the body with a custom-window presenter that
  mirrors `showWhatsNew()` exactly.
- **`showWhatsNew()` is the window pattern to mirror** (`AppDelegate.swift:695`). It: reads
  `currentVersion` from the bundle; flips `NSApp.setActivationPolicy(.regular)` +
  `activate(ignoringOtherApps:)` (an `.accessory` app's window won't become key otherwise); if the
  window already exists, `makeKeyAndOrderFront` and returns; else builds
  `NSWindow(contentViewController: NSHostingController(rootView:))`, sets `title` / `styleMask` /
  `isReleasedWhenClosed = false` / `center()`, retains it in `private var whatsNewWindow`, calls
  `restoreAccessoryPolicyWhenWhatsNewCloses(window)`, then `makeKeyAndOrderFront`. The About
  window is the SAME shape with its own retained `aboutWindow` and its own
  `aboutCloseObserver`.
- **The own-close-observer rule is already proven by ui-10.**
  `restoreAccessoryPolicyWhenWhatsNewCloses` (`AppDelegate.swift:735`) stores its observer in a
  DEDICATED `whatsNewCloseObserver` property, SEPARATE from `settingsCloseObserver`, precisely so
  closing one `.regular`-flipping window can't overwrite another's `.accessory`-restore (a
  lingering Dock icon). The ui-10 review flagged exactly this class of bug. The About window is a
  THIRD such window and gets its OWN `aboutCloseObserver` + `restoreAccessoryPolicyWhenAboutCloses`
  the same way. Do NOT reuse `settingsCloseObserver` or `whatsNewCloseObserver`.
- **`MenuBarController.Action.about` and `.whatsNew` already exist** (`MenuBarController.swift:20`,
  `:22`) and the popover already routes both: `configureMenuBar`'s switch has
  `case .about: self.showAbout()` and `case .whatsNew: self.showWhatsNew()`
  (`AppDelegate.swift:206`, `:209`). The popover's About row is already wired (ui-08). So THIS
  PLAN needs NO `MenuBarController` change and NO new Action case: it only rewrites `showAbout`'s
  body. (The About window's internal "What's New" button calls the existing `showWhatsNew()`.)
- **`currentVersion` already reads the bundle** (`AppDelegate.swift:647`):
  `Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"`. The About
  window adds a build read (`CFBundleVersion`) the same way. `Info.plist` ships
  `CFBundleShortVersionString = 0.1.0` / `CFBundleVersion = 1` / `CFBundleName = CopyNest`.
- **The `Bundle.module`-on-CopyNestCore bundling is established by ui-10.** `CopyNestCore` already
  has a `resources: [.process("Resources/release-notes.json")]` block (`Package.swift:37`) and a
  `Sources/CopyNestCore/Resources/` directory. The dependency license texts are MORE resources in
  that SAME directory, added to the SAME `.process` list. `project.yml` already pulls CopyNestCore
  as a PACKAGE PRODUCT with a guard comment ("Do NOT add the JSON to this target's `sources`");
  the license texts ride that same product bundle, so project.yml needs NO change (the guard
  comment already covers the principle; this plan widens it to "resources" in passing).
- **The injectable-loader + real-bundle-canary shape is established by ui-10.**
  `ReleaseNotesLoader` (`ReleaseNotes.swift`) has `init(data:)` (tests inject bytes),
  `init(bundle:resource:ext:)` (production-with-explicit-bundle), and a parameterless `init()`
  that resolves `Bundle.module` in the BODY (the SPM-generated `module` accessor is `internal` and
  cannot be a public default argument -- a subtlety the Acknowledgements loader must copy exactly).
  `ReleaseNotesTests.testRealBundledNotesLoadAndContainCurrentVersionKey` is the canary proving the
  `.process` resource actually ships. The Acknowledgements loader mirrors all of this.
- **The dependency licenses are both MIT** (confirmed at HEAD):
  `.build/checkouts/GRDB.swift/LICENSE` ("Copyright (C) 2015-2025 Gwendal Roué", MIT permission
  text) and `.build/checkouts/KeyboardShortcuts/license` ("MIT License / Copyright (c) Sindre
  Sorhus"). The app's own license is GNU GPL v3 (`LICENSE` at the repo root, the full GPLv3 text).

The binding rules this plan inherits:

- **ui-10 own-close-observer discipline:** every `.regular`-flipping retained window gets its OWN
  `willCloseNotification` observer property; never share one (the Dock-icon-clobber bug). The
  About window adds `aboutCloseObserver`.
- **ui-10 bundling discipline:** a resource read by Core code rides `Bundle.module` on the
  CopyNestCore SPM target via `.process`; never add it to the app target's project.yml `sources`
  (the double-bundle trap that breaks `Bundle.module`). A real-bundle canary test proves it ships.
- **ui-08 pure-seam discipline:** `MenuBarController` can't be constructed under `swift test` (a
  real `NSStatusItem`), and an `NSWindow`/`NSHostingController` can't either. So all the testable
  logic lives in pure seams: the acronym `AttributedString` builder, the version-string formatter,
  and the `Acknowledgements` model + license loader are pure/injectable; the window and the
  `NSWorkspace.open` button actions are the impure edges, review/live verified.
- **CLAUDE.md §1 acronym/promise:** the About panel's acronym line MUST reproduce the exact
  emphasis (see decision 2). CLAUDE.md §8: the app is GNU GPL v3.
- **CLAUDE.md §6 security:** trivially satisfied here -- no clipboard content, no decrypt, no
  Keychain, no network, nothing logged. Stated plainly in the security note so a reviewer doesn't
  hunt for a threat that isn't there.

### The six decisions, locked

1. **The About surface is a SwiftUI `AboutView` in a retained `NSWindow`, mirroring
   `showWhatsNew()` with its OWN `aboutWindow` + `aboutCloseObserver`.** `AppDelegate.showAbout()`
   drops `orderFrontStandardAboutPanel` and instead builds/retains one `AboutView` window exactly
   the way `showWhatsNew` builds the What's New window: `.regular` while up, `.accessory` on its
   own close via a DEDICATED `aboutCloseObserver` (NOT `settingsCloseObserver`, NOT
   `whatsNewCloseObserver`). **Window size: fixed `360 × 520`** (ux #14 draws a 380pt-wide modest
   fixed window; 360 matches the Acknowledgements sheet width and leaves room for the button rows
   + the security line; the height holds icon + name + version + tagline + the two-line acronym +
   the security pill + two button rows + copyright). `styleMask = [.titled, .closable]` (fixed,
   not resizable, like What's New). Content (top to bottom, all centered per the ux #14 mockup):
   the app icon, "CopyNest", "Version 0.1.0 (build 1)" from `CFBundleShortVersionString` /
   `CFBundleVersion`, the tagline "A private clipboard history for your Mac.", the acronym line
   (decision 2), a one-line security statement, the button rows (decision 3), and "© 2026 CopyNest
   · GNU GPL v3". Rejected: the SwiftUI `.aboutCommand` / a `Settings`-style scene (an `.accessory`
   app's standard windows don't reliably surface -- the same reason `openSettings` hosts its own
   `NSWindow`, `AppDelegate.swift:594`).

2. **The acronym line reproduces the CLAUDE.md §1 promise letter-for-letter, rendered as an
   `AttributedString` with the emphasized letters bold.** The exact string and emphasis, quoted
   from CLAUDE.md §1 / `README.md` / ux #14:

   > **C**opy **O**nce · **P**aste **Y**our **N**e**e**ds · **S**ecure and **T**rust

   The emphasized letters spell **CopyNest**: `C·o·p·y` from "**C**opy **O**nce **P**aste **Y**our",
   then `N·e·s·t` from "**N**e**e**ds **S**ecure **T**rust". The bold characters, in order, are:
   **C** (Copy), **O** (Once), **P** (Paste), **Y** (Your), **N** (Needs), the second **e** in
   "N**e**eds" (Ne**e**ds), **S** (Secure), **T** (Trust). Reproducing the literal characters of
   the promise, that is `C, O, P, Y, N, e, S, T` (the sixth is LOWERCASE, the literal `e` of
   "Needs"), so the bold-run concatenation is the literal string `COPYNeST`, which case-insensitively
   reads as the product name "CopyNest". The plain (non-bold) text is "opy ", "nce · ", "aste ",
   "our ", "N" + the FIRST "e" of Needs ... to avoid any ambiguity, the rendering is built from an
   explicit ordered list of `(text, isBold)` runs, NOT by guessing which letters to embolden. The
   canonical run list (this is the source of truth the implementer copies verbatim into the builder
   and the test):

   ```
   ("C", bold) ("opy ", plain) ("O", bold) ("nce · ", plain)
   ("P", bold) ("aste ", plain) ("Y", bold) ("our ", plain)
   ("N", bold) ("e", plain) ("e", bold) ("ds · ", plain)
   ("S", bold) ("ecure and ", plain) ("T", bold) ("rust", plain)
   ```

   Concatenating the run texts yields exactly:
   `Copy Once · Paste Your Needs · Secure and Trust`
   and concatenating only the bold runs yields exactly the literal string `COPYNeST` (the sixth
   emphasized character is the LOWERCASE `e` from "Ne**e**ds" -- the bold runs reproduce the literal
   characters of the promise, which case-insensitively spell the product name "CopyNest"; do NOT
   "correct" the test to `COPYNEST`, the lowercase `e` is the real sixth bold character). The
   builder is a pure function `AboutCopy.acronymAttributed() -> AttributedString` that walks this
   run list, appending each run with `.inlinePresentationIntent = .stronglyEmphasized` on the bold
   runs. Two tests pin it: the plain-text concatenation equals the promise string, and the bold-run
   concatenation equals the literal `COPYNeST` (decision drives correctness through these).
   Rejected: a single
   `Text("**C**opy **O**nce…")` markdown literal (SwiftUI's markdown is fine for display but is NOT
   unit-testable for "are exactly these letters bold", and a stray edit could silently change the
   emphasis -- the explicit run list + the two assertions make a wrong emphasis a test failure).

3. **Six buttons, each with a locked action; "Check for Updates" is dropped in favor of
   "What's New".** Two rows, mirroring ux #14:
   - **Row 1 (prominent):** **Website**, **Source**, **License**.
     - **Website** -> `NSWorkspace.shared.open(AboutLinks.website)`.
     - **Source** -> `NSWorkspace.shared.open(AboutLinks.sourceRepo)`.
     - **License** -> opens the app's own GPL v3 text. It reuses the `AcknowledgementsView`'s
       full-text reader rather than a second sheet: License opens the Acknowledgements window
       scrolled to (or pre-selecting) the **CopyNest -- GNU GPL v3** entry. (One reader, two entry
       points: License and Acknowledgements both open the same window; License just makes the GPL
       entry the focus. Simpler than two sheets and keeps the GPL text in one place.)
   - **Row 2 (plain):** **What's New**, **Acknowledgements**.
     - **What's New** -> calls the EXISTING `showWhatsNew()` (ui-10). No new logic; the same window
       the menu/badge use. (`showWhatsNew` no-ops gracefully if the current version has no notes
       entry -- `AppDelegate.swift:697` -- which is correct.)
     - **Acknowledgements** -> opens the `AcknowledgementsView` window (the bundled-license reader).
   - **"Check for Updates" is DROPPED, not shown.** There is NO network update mechanism (no
     Sparkle, no remote changelog -- ui-10 ships bundled notes only and named "no Check-for-Updates
     / Sparkle-style updater" as an explicit non-goal). A button labeled "Check for Updates…" that
     only re-shows local notes would be **dishonest** (it implies a network check that does not
     exist), and the codebase forbids no-op affordances (the ui-07 hidden-not-disabled rule). The
     honest surface for "what changed" is **What's New**, which this window already has. So the
     second row is **What's New** + **Acknowledgements** only; "Check for Updates" is omitted
     entirely (hidden, not disabled). This is called out as a deliberate deviation from the ux #14
     mockup in Non-goals and Risks. (Decision: omit. Justification: hidden is more honest than a
     button that fakes a network check; "What's New" already carries the changelog need.)

   **URLs (`AboutLinks`).** The repo's public GitHub URL is not asserted anywhere in the tree, so
   define named constants the implementer fills with the real repo before shipping:

   ```swift
   public enum AboutLinks {
       // TODO(ship): replace with the real public repo/site before release.
       public static let website = URL(string: "https://copynest.ai")!
       public static let sourceRepo = URL(string: "https://github.com/copynest/CopyNest")!
   }
   ```

   These are placeholders (the bundle id is `ai.copynest.CopyNest`, so `copynest.ai` /
   `github.com/copynest/CopyNest` are the natural guesses); the implementer confirms or replaces
   the literals. They are NOT a network call -- `NSWorkspace.open` hands the URL to the default
   browser; the app itself makes no request. `AboutLinks` lives in `CopyNestUI` next to `AboutView`
   (no Core dependency needed; they're UI-only constants). A force-unwrapped static `URL(string:)`
   on a compile-time literal is the established repo idiom; the values are constant and valid.

4. **`Acknowledgements` is a static list (not Codable from a JSON file): each entry's metadata is
   a Swift literal, but its FULL license TEXT is loaded from a bundled resource through an
   injectable loader.** The metadata (name, blurb, license short-name, the license resource
   filename) is small, fixed, and version-controlled in code -- a JSON file for three rows would be
   ceremony. But the license TEXTS are large verbatim files that MUST ship for GPL compliance, so
   they are bundled resources read at display time (not string literals baked into Swift -- a
   multi-hundred-line GPL as a Swift string is unreadable and easy to corrupt). The model:

   ```swift
   public struct Acknowledgement: Equatable, Sendable {
       public let name: String          // "GRDB.swift"
       public let blurb: String         // "Encrypted SQLite history store"
       public let licenseName: String   // "MIT"
       public let licenseResource: String  // "grdb-license" (bundled .txt, no extension)
       public init(...) { ... }
   }
   ```

   The three entries (the order the view renders), as a static list:
   - **CopyNest** -- "This application" -- **GNU GPL v3** -- resource `copynest-gpl` (the repo
     `LICENSE`, copied into Resources). Listed FIRST: the GPL compliance point is "show the app's
     own license", and the License button focuses this entry.
   - **GRDB.swift** -- "Encrypted SQLite history store" -- **MIT** -- resource `grdb-license` (from
     `.build/checkouts/GRDB.swift/LICENSE`).
   - **KeyboardShortcuts** -- "Global ⌥⌘V hotkey" -- **MIT** -- resource `keyboardshortcuts-license`
     (from `.build/checkouts/KeyboardShortcuts/license`).

   The `AcknowledgementsView` lists each entry (name · blurb · license short-name, the ux #14
   sheet layout) and shows the selected entry's FULL license text in a scrollable region
   (`ScrollView` + selectable `Text`). The static list is a `public static let all:
   [Acknowledgement]` on the model so a test can assert its shape; the full texts are loaded
   lazily by the loader (decision 5) when an entry is selected, so the view doesn't read three
   files up front. Rejected: a Codable JSON manifest of the deps (needless indirection for a
   fixed three-row list whose blurbs are UI copy); license texts as Swift string constants
   (unreadable, corruption-prone, and they'd bloat the binary's `__TEXT` for no benefit over a
   bundled resource).

5. **The license texts ride `Bundle.module` on CopyNestCore via `.process`, read through an
   injectable `LicenseTextLoader` that mirrors `ReleaseNotesLoader`; a real-bundle canary proves
   all three ship.** The three `.txt` files go in `Sources/CopyNestCore/Resources/` (alongside the
   existing `release-notes.json`) and are added to the SAME `.process` list in `Package.swift`.
   The loader:

   ```swift
   public struct LicenseTextLoader: Sendable {
       /// Inject a lookup for tests; production resolves Bundle.module.
       private let read: @Sendable (String) -> String?

       /// Test seam: a closure mapping a resource base-name -> its text (or nil).
       public init(read: @escaping @Sendable (String) -> String?) { self.read = read }

       /// Production-with-explicit-bundle. NOTE: Bundle.module is resolved by the
       /// parameterless init below, NOT here as a default arg (the SPM `module` accessor is
       /// internal and cannot be a public default value -- the same constraint ReleaseNotesLoader
       /// documents).
       public init(bundle: Bundle) {
           self.read = { name in
               bundle.url(forResource: name, withExtension: "txt")
                   .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
           }
       }

       /// Production convenience: read the texts shipped in the CopyNestCore resource bundle.
       public init() { self.init(bundle: .module) }

       /// The full license text for an acknowledgement, or a short fallback string if the
       /// resource is missing/unreadable (a missing license file must never crash the window;
       /// it degrades to a "license text unavailable -- see <repo>" line, GPL-safe because the
       /// app STILL ships the file, this is only the in-app reader's fallback).
       public func text(for ack: Acknowledgement) -> String {
           read(ack.licenseResource) ?? "License text unavailable. See \(ack.name)'s repository."
       }
   }
   ```

   The injectable `read` closure is the test seam (inject a dictionary-backed lookup; no
   `Bundle.module` gymnastics), the parameterless `init()` is the production entry, and the
   real-bundle canary (`AcknowledgementsTests.testRealBundledLicenseTextsShip`) loads each of the
   three texts via `LicenseTextLoader()` and asserts non-empty + a recognizable substring (e.g.
   the GPL text contains "GNU GENERAL PUBLIC LICENSE", the MIT texts contain "Permission is hereby
   granted") -- the canary that the `.process` resources are wired AND the right files were copied.
   This mirrors `ReleaseNotesTests.testRealBundledNotesLoadAndContainCurrentVersionKey` exactly.

6. **The pure/testable seam is `AboutCopy` (the acronym builder + the version formatter) and the
   `Acknowledgement` model + `LicenseTextLoader`; the `NSWindow`/SwiftUI hosting and the
   `NSWorkspace.open` calls are the impure edge.** Everything a unit test can reach is pure:
   - `AboutCopy.acronymAttributed() -> AttributedString` -- the run-list builder (decision 2).
   - `AboutCopy.versionLine(short:build:) -> String` -- formats "Version 0.1.0 (build 1)" from the
     two bundle strings; a missing build reads as a `?`-free graceful form ("Version 0.1.0"); a
     missing short version reads as "Version 0.0.0" (the `currentVersion` fallback shape). Pure,
     so the formatting is unit-tested without a bundle.
   - `Acknowledgement.all` -- the static list shape.
   - `LicenseTextLoader` -- the injectable loader (decision 5).
   The `AboutView` / `AcknowledgementsView` SwiftUI bodies (render the pure outputs), the
   `aboutWindow` / `acknowledgementsWindow` `NSWindow` plumbing, and the `NSWorkspace.open` button
   actions are the impure edges -- review-confirmed and on the user's live checklist, not
   unit-tested. (Same split as ui-10: the decision/loader are tested; the window + the icon flip
   are review/live verified.)

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/About/AboutCopy.swift` **(new)** | the PURE seam: `AboutCopy.acronymAttributed()` (the run-list `AttributedString` builder, decision 2) + `AboutCopy.versionLine(short:build:)` (the version formatter); GPL header |
| `Sources/CopyNestCore/About/Acknowledgements.swift` **(new)** | the `Acknowledgement` model (name/blurb/licenseName/licenseResource) + `Acknowledgement.all` static list (CopyNest GPL, GRDB MIT, KeyboardShortcuts MIT) + the injectable `LicenseTextLoader` (mirrors `ReleaseNotesLoader`: `init(read:)` test seam, `init(bundle:)`, parameterless `init()` resolving `Bundle.module`, `text(for:)` with a missing-file fallback) |
| `Sources/CopyNestUI/About/AboutView.swift` **(new)** | the SwiftUI About body (ux #14): icon, "CopyNest", the version line, tagline, the acronym (renders `AboutCopy.acronymAttributed()`), the one-line security statement, the two button rows (Website/Source/License · What's New/Acknowledgements), copyright + GPL v3. Takes closures for the button actions (`onWebsite`, `onSource`, `onLicense`, `onWhatsNew`, `onAcknowledgements`) so the view stays window-free and testable-adjacent |
| `Sources/CopyNestUI/About/AcknowledgementsView.swift` **(new)** | the bundled-license reader (ux #14 sheet): lists `Acknowledgement.all` (name · blurb · license short-name), shows the selected entry's full text via `LicenseTextLoader.text(for:)` in a scrollable selectable `Text`; an optional `focus: Acknowledgement?` so the License button opens it on the GPL entry |
| `Sources/CopyNestUI/About/AboutLinks.swift` **(new)** | `AboutLinks.website` / `AboutLinks.sourceRepo` URL constants (placeholders with a `TODO(ship)`); UI-only |
| `Sources/CopyNestCore/Resources/copynest-gpl.txt` **(new)** | the repo `LICENSE` (GPL v3) copied here, bundled for the in-app reader (`.process`) |
| `Sources/CopyNestCore/Resources/grdb-license.txt` **(new)** | GRDB's MIT text copied from `.build/checkouts/GRDB.swift/LICENSE` (`.process`) |
| `Sources/CopyNestCore/Resources/keyboardshortcuts-license.txt` **(new)** | KeyboardShortcuts' MIT text copied from `.build/checkouts/KeyboardShortcuts/license` (`.process`) |
| `Sources/CopyNestApp/AppDelegate.swift` | rewrite `showAbout()` to build/retain the `AboutView` window (mirroring `showWhatsNew`) with its OWN `aboutWindow` + `aboutCloseObserver` + `restoreAccessoryPolicyWhenAboutCloses`; add `showAcknowledgements(focus:)` (same window shape, own `acknowledgementsWindow` + `acknowledgementsCloseObserver`); wire the About buttons (Website/Source → `NSWorkspace.open`; License → `showAcknowledgements(focus: .copyNestGPL)`; What's New → `showWhatsNew()`; Acknowledgements → `showAcknowledgements(focus: nil)`) |
| `Package.swift` | add the three `.txt` files to the `CopyNestCore` target's existing `resources:` `.process` list (next to `release-notes.json`) |
| `project.yml` | NO `sources` change (the license texts ride the CopyNestCore package product, like `release-notes.json`); widen the existing guard comment from "the JSON" to "the JSON + license texts" so a future editor doesn't add them to the app target |
| `docs/ui-design.md` §15 | PARTIAL → SHIPPED; note the "Check for Updates" button was intentionally dropped (no network updater) in favor of "What's New"; the acronym renders via `AboutCopy.acronymAttributed()` |
| `docs/feature-implementation.md` §10 | "About window" + "Acknowledgements sheet" rows → Shipped; note Check-for-Updates omitted (honest: no Sparkle) |
| `Tests/CopyNestUITests/AboutCopyTests.swift` **(new)** | the acronym builder (plain-text concat == the promise string; bold-run concat == the literal `COPYNeST`) + the version formatter (full, missing-build, missing-short) |
| `Tests/CopyNestCoreTests/AcknowledgementsTests.swift` **(new)** | the static-list shape (3 entries; CopyNest is GPL v3 and first; both deps MIT) + the loader with an injected `read` (hit, miss-fallback) + the real-bundle canary (all three `.txt` load via `LicenseTextLoader()` and contain their signature substrings) |

Untouched on purpose: `MenuBarController.swift` (the `.about` / `.whatsNew` Action cases + the
popover's About row + the `configureMenuBar` switch already exist from ui-08/ui-10; this plan only
rewrites `showAbout`'s BODY), `WhatsNewView.swift` / the ui-10 update-notes machinery (the About
window's What's New button calls the existing `showWhatsNew()` unchanged), the capture/store/crypto
layers (no clipboard content, no decrypt, no new query), `ScreenCapturePolicy`/`PanelWindow` (the
About and Acknowledgements windows show no clipboard content, so no capture exclusion is needed --
the same call ui-10 made for the What's New window).

## Implementation steps

### Step 1: `AboutCopy.swift` (the pure seam: acronym + version formatter)

`Sources/CopyNestUI/About/AboutCopy.swift`, GPL header. Pure, no AppKit, no bundle reads -- the
two functions a unit test pins.

```swift
#if canImport(SwiftUI)
import SwiftUI

/// Pure About-window copy builders: the CopyNest acronym (with the exact C-O-P-Y-N-E-S-T
/// emphasis from CLAUDE.md §1) and the version line. No bundle reads, no AppKit -- the testable
/// seam (the window/NSWorkspace calls are the impure edge).
public enum AboutCopy {
    /// The promise string, emphasized letter-for-letter per CLAUDE.md §1 / README.md / ux #14.
    /// The bold runs, in order, are the literal promise characters C O P Y N e S T (the 6th is
    /// the LOWERCASE e of Ne[e]ds), case-insensitively spelling the product name CopyNest. Built
    /// from an explicit ordered run list so the emphasis can't drift silently; two tests pin
    /// (plain concat == the promise; bold concat == the literal "COPYNeST").
    public static func acronymAttributed() -> AttributedString {
        // (text, isBold). Concatenating .0 yields "Copy Once · Paste Your Needs · Secure and
        // Trust"; concatenating the bold .0 yields the literal "COPYNeST" (lowercase 6th e). DO
        // NOT reorder or re-letter (or "fix" the e to uppercase) without updating AboutCopyTests
        // -- the emphasis is the product promise.
        let runs: [(String, Bool)] = [
            ("C", true), ("opy ", false), ("O", true), ("nce · ", false),
            ("P", true), ("aste ", false), ("Y", true), ("our ", false),
            ("N", true), ("e", false), ("e", true), ("ds · ", false),
            ("S", true), ("ecure and ", false), ("T", true), ("rust", false)
        ]
        var result = AttributedString()
        for (text, isBold) in runs {
            var run = AttributedString(text)
            if isBold { run.inlinePresentationIntent = .stronglyEmphasized }
            result.append(run)
        }
        return result
    }

    /// The plain promise string (the non-emphasized concatenation), exposed so a test can assert
    /// the run list reconstructs it exactly. Also handy if a non-attributed fallback is ever
    /// needed.
    public static let promiseText = "Copy Once · Paste Your Needs · Secure and Trust"

    /// "Version 0.1.0 (build 1)" from the two bundle strings. A missing build drops the
    /// "(build …)" suffix; a missing short version uses the same "0.0.0" fallback as
    /// AppDelegate.currentVersion, so the window never shows an empty or "(null)" version.
    public static func versionLine(short: String?, build: String?) -> String {
        let v = (short?.isEmpty == false ? short! : "0.0.0")
        if let build, !build.isEmpty { return "Version \(v) (build \(build))" }
        return "Version \(v)"
    }
}
#endif
```

Notes the implementer should not re-litigate: the run list is the source of truth; the two tests
(Step 6) reconstruct the promise string and the literal `COPYNeST` from it, so a wrong edit fails
the build.
`.inlinePresentationIntent = .stronglyEmphasized` is the AttributedString way to mark bold without
hard-coding a font (it respects Dynamic Type + the system bold weight, CLAUDE.md §5 Dark
Mode/contrast). The view renders it with a plain `Text(AboutCopy.acronymAttributed())`.

### Step 2: `Acknowledgements.swift` (the model + the static list + the injectable loader)

`Sources/CopyNestCore/About/Acknowledgements.swift`, GPL header. In CopyNestCore (no UI), so the
model + loader are pure and the loader can resolve `Bundle.module` (the Core bundle that carries
the texts). Mirrors `ReleaseNotesLoader` exactly.

```swift
import Foundation

/// One bundled open-source component shown in the Acknowledgements window. Metadata is a code
/// literal (small, fixed); the FULL license text is a bundled resource read by LicenseTextLoader
/// (large, verbatim, shipped for GPL compliance -- never a Swift string constant).
public struct Acknowledgement: Equatable, Sendable {
    public let name: String
    public let blurb: String
    public let licenseName: String
    /// The bundled resource base-name (a .txt in CopyNestCore Resources), e.g. "grdb-license".
    public let licenseResource: String

    public init(name: String, blurb: String, licenseName: String, licenseResource: String) {
        self.name = name
        self.blurb = blurb
        self.licenseName = licenseName
        self.licenseResource = licenseResource
    }
}

public extension Acknowledgement {
    /// The app's own GPL v3 entry (listed first; the About "License" button focuses it).
    static let copyNestGPL = Acknowledgement(
        name: "CopyNest", blurb: "This application",
        licenseName: "GNU GPL v3", licenseResource: "copynest-gpl"
    )

    /// The rendered list, in order: the app's GPL first, then the MIT dependencies.
    static let all: [Acknowledgement] = [
        copyNestGPL,
        Acknowledgement(name: "GRDB.swift", blurb: "Encrypted SQLite history store",
                        licenseName: "MIT", licenseResource: "grdb-license"),
        Acknowledgement(name: "KeyboardShortcuts", blurb: "Global ⌥⌘V hotkey",
                        licenseName: "MIT", licenseResource: "keyboardshortcuts-license")
    ]
}

/// Loads a bundled license text by resource base-name. Injectable for tests (a closure lookup),
/// production reads Bundle.module. A missing/unreadable file degrades to a short fallback string
/// (the window must never crash on a missing resource; the file STILL ships -- this is only the
/// in-app reader's fallback). Mirrors ReleaseNotesLoader's three-init shape.
public struct LicenseTextLoader: Sendable {
    private let read: @Sendable (String) -> String?

    /// Test/explicit seam: map a resource base-name -> its text (or nil).
    public init(read: @escaping @Sendable (String) -> String?) { self.read = read }

    /// Production-with-explicit-bundle. Bundle.module is resolved by the parameterless init,
    /// NOT here as a default arg: the SPM `module` accessor is internal and can't be a public
    /// default value (the constraint ReleaseNotesLoader documents).
    public init(bundle: Bundle) {
        self.read = { name in
            bundle.url(forResource: name, withExtension: "txt")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
    }

    /// Production convenience: read the texts shipped in the CopyNestCore resource bundle.
    public init() { self.init(bundle: .module) }

    public func text(for ack: Acknowledgement) -> String {
        read(ack.licenseResource) ?? "License text unavailable. See \(ack.name)'s repository."
    }
}
```

Notes: the loader does NOT throw (a missing license file degrades to the fallback line, never
crashes the window). The `read` closure is `@Sendable` so the struct stays `Sendable` (it may be
captured into a SwiftUI view). `Acknowledgement.all` is the shape a test asserts; `text(for:)` is
covered by an injected `read` (hit + miss) and a real-bundle canary (Step 6).

### Step 3: bundle the license texts -- `Package.swift` + the three `.txt` files

The three license texts go in `Sources/CopyNestCore/Resources/` (the directory already exists from
ui-10's `release-notes.json`) and are added to the SAME `.process` list. **Copy the texts from
their sources** (do this as a file copy, not by hand-typing):

- `Sources/CopyNestCore/Resources/copynest-gpl.txt` ← the repo root `LICENSE` (the full GPL v3).
- `Sources/CopyNestCore/Resources/grdb-license.txt` ← `.build/checkouts/GRDB.swift/LICENSE` (MIT,
  "Copyright (C) 2015-2025 Gwendal Roué").
- `Sources/CopyNestCore/Resources/keyboardshortcuts-license.txt` ←
  `.build/checkouts/KeyboardShortcuts/license` (MIT, "Copyright (c) Sindre Sorhus").

(The `.build/checkouts/` paths are the resolved SPM dependency sources; their license files are
the canonical texts. If `.build` is clean, run `swift build` first to populate the checkouts, or
copy the same texts from the dependencies' GitHub repos -- they're identical. The texts are
committed into the repo as the bundled resources; they don't read from `.build` at runtime.)

**`Package.swift`** -- add the three files to the existing `CopyNestCore` `resources:` block:

```swift
.target(
    name: "CopyNestCore",
    dependencies: [
        .product(name: "GRDB", package: "GRDB.swift"),
        "CJSCPrivate"
    ],
    path: "Sources/CopyNestCore",
    resources: [
        .process("Resources/release-notes.json"),
        // The About window's Acknowledgements reader (ui-11). The app's own GPL v3 plus the
        // bundled dependency licenses (GRDB MIT, KeyboardShortcuts MIT), read via
        // Bundle.module in LicenseTextLoader. Bundling the dependency licenses + showing the
        // app's GPL is the GPL-compliance point. `.process` copies each flat into the resource
        // bundle, which is what bundle.url(forResource:withExtension:"txt") expects. They ride
        // into the signed .app via the CopyNestCore package product (no project.yml change).
        .process("Resources/copynest-gpl.txt"),
        .process("Resources/grdb-license.txt"),
        .process("Resources/keyboardshortcuts-license.txt")
    ]
)
```

**`project.yml`** -- NO `sources` change. Widen the existing guard comment so the principle now
names the license texts too:

```yaml
# CopyNestCore carries release-notes.json AND the About-window license texts (copynest-gpl,
# grdb-license, keyboardshortcuts-license .txt) as SPM resources (.process). Pulling it as a
# package product makes those bundles travel into the .app automatically. Do NOT add any of
# them to this target's `sources`: that would double-bundle and break the Bundle.module path
# the loaders read (ui-10/ui-11). Real-bundle canary tests guard this.
```

### Step 4: `AboutView.swift` + `AcknowledgementsView.swift` + `AboutLinks.swift` (the SwiftUI bodies)

`Sources/CopyNestUI/About/AboutView.swift` -- a plain SwiftUI view rendering the pure outputs; it
owns NO window logic and NO `NSWorkspace` calls (those are closures the app supplies), so it stays
a dumb renderer.

```swift
#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// The custom About window (ux #14): the app's identity card, tuned to the security story.
/// Renders the pure AboutCopy outputs; the buttons call closures the app wires to NSWorkspace /
/// showWhatsNew / showAcknowledgements. Shows no clipboard content -- only static app metadata --
/// so it needs no screen-capture exclusion (same call ui-10 made for the What's New window).
public struct AboutView: View {
    public let versionLine: String          // AboutCopy.versionLine(short:build:) from the app
    public let onWebsite: () -> Void
    public let onSource: () -> Void
    public let onLicense: () -> Void
    public let onWhatsNew: () -> Void
    public let onAcknowledgements: () -> Void

    public init(versionLine: String,
                onWebsite: @escaping () -> Void, onSource: @escaping () -> Void,
                onLicense: @escaping () -> Void, onWhatsNew: @escaping () -> Void,
                onAcknowledgements: @escaping () -> Void) {
        self.versionLine = versionLine
        self.onWebsite = onWebsite; self.onSource = onSource
        self.onLicense = onLicense; self.onWhatsNew = onWhatsNew
        self.onAcknowledgements = onAcknowledgements
    }

    public var body: some View {
        VStack(spacing: 6) {
            // App icon: NSImage(named: "AppIcon") via the app bundle, or an SF Symbol fallback
            // (the asset is in the .app, not the SPM module; under `swift run` the symbol shows).
            appIcon
                .frame(width: 84, height: 84)
                .padding(.bottom, 6)
            Text("CopyNest").font(.system(size: 22, weight: .bold))
            Text(versionLine).font(.caption).foregroundStyle(.secondary)
            Text("A private clipboard history for your Mac.")
                .font(.callout).padding(.top, 6)
            // The acronym, emphasized letter-for-letter (AboutCopy). multilineTextAlignment so
            // it wraps to two lines like the ux #14 mockup.
            Text(AboutCopy.acronymAttributed())
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.top, 4)
            securityLine.padding(.top, 12)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button("Website", action: onWebsite)
                Button("Source", action: onSource)
                Button("License", action: onLicense)
            }
            HStack(spacing: 4) {
                Button("What's New", action: onWhatsNew).buttonStyle(.link)
                Button("Acknowledgements", action: onAcknowledgements).buttonStyle(.link)
            }.padding(.top, 4)
            Text("© 2026 CopyNest · GNU GPL v3")
                .font(.caption2).foregroundStyle(.tertiary).padding(.top, 12)
        }
        .padding(28)
        .frame(width: 360, height: 520)
    }

    private var securityLine: some View {
        Label("Encrypted on device · the key lives in your Keychain · nothing leaves unencrypted",
              systemImage: "lock.fill")
            .font(.caption2).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private var appIcon: some View {
        // AppIcon lives in the app's asset catalog (CopyNestApp), not this SPM module; fall back
        // to a tinted SF Symbol so `swift run` and previews still render something sensible.
        if let nsImage = NSImage(named: "AppIcon") {
            return AnyView(Image(nsImage: nsImage).resizable())
        }
        return AnyView(
            Image(systemName: "doc.on.clipboard.fill")
                .resizable().scaledToFit().foregroundStyle(.tint)
        )
    }
}
#endif
```

`Sources/CopyNestUI/About/AcknowledgementsView.swift` -- the bundled-license reader (ux #14
sheet). Lists `Acknowledgement.all`, shows the selected entry's full text scrollably.

```swift
#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// The Acknowledgements window (ux #14 sheet): the app's GPL + the bundled dependency licenses.
/// Listing each dependency and showing its full bundled text is the GPL-compliance surface.
/// Static metadata from Acknowledgement.all; full texts via the injectable LicenseTextLoader.
public struct AcknowledgementsView: View {
    private let loader: LicenseTextLoader
    @State private var selected: Acknowledgement

    /// `focus` pre-selects an entry (the About "License" button passes .copyNestGPL); nil starts
    /// on the first entry. `loader` defaults to the real bundle; tests inject one.
    public init(focus: Acknowledgement? = nil, loader: LicenseTextLoader = LicenseTextLoader()) {
        self.loader = loader
        _selected = State(initialValue: focus ?? Acknowledgement.all.first!)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open-source components").font(.headline)
            Text("CopyNest is GPL v3. These libraries ship inside it.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(Acknowledgement.all, id: \.name) { ack in
                Button { selected = ack } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ack.name).font(.callout).bold()
                            Text(ack.blurb).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ack.licenseName).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(ack == selected ? Color.secondary.opacity(0.12) : .clear)
            }
            Divider()
            ScrollView {
                Text(loader.text(for: selected))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Full license texts are bundled in the app and linked from the source repository.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 460, height: 520)
    }
}
#endif
```

`Sources/CopyNestUI/About/AboutLinks.swift` -- the URL constants (decision 3):

```swift
import Foundation

/// External destinations for the About window's Website / Source buttons. NSWorkspace.open hands
/// these to the default browser; the app itself makes no network request. Placeholders until the
/// real public repo/site is confirmed.
public enum AboutLinks {
    // TODO(ship): confirm or replace with the real public site/repo before release.
    public static let website = URL(string: "https://copynest.ai")!
    public static let sourceRepo = URL(string: "https://github.com/copynest/CopyNest")!
}
```

### Step 5: `AppDelegate.swift` (rewrite `showAbout`, add `showAcknowledgements`)

Replace the `showAbout` body (`AppDelegate.swift:638`) and add an Acknowledgements presenter, both
mirroring `showWhatsNew` (`:695`) and its `restoreAccessoryPolicyWhenWhatsNewCloses` (`:735`) with
THEIR OWN retained windows + observers. New state near `whatsNewWindow` / `whatsNewCloseObserver`:

```swift
private var aboutWindow: NSWindow?
private var aboutCloseObserver: NSObjectProtocol?
private var acknowledgementsWindow: NSWindow?
private var acknowledgementsCloseObserver: NSObjectProtocol?
```

`showAbout()` (the body that replaces `orderFrontStandardAboutPanel`):

```swift
/// Present the custom About window (ux #14), replacing orderFrontStandardAboutPanel. Reuses the
/// showWhatsNew window pattern exactly: build once, retain in `aboutWindow`, flip to .regular
/// while up so an .accessory app's window can become key, back to .accessory on its OWN close via
/// `aboutCloseObserver` (NOT the Settings or What's New observer -- sharing one would clobber the
/// other's Dock-icon restore, the ui-10 bug). Shows no clipboard content, so no ScreenCapturePolicy
/// exclusion (the same call ui-10 made for What's New).
private func showAbout() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    if let aboutWindow {
        aboutWindow.makeKeyAndOrderFront(nil)
        return
    }
    let version = AboutCopy.versionLine(
        short: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    )
    let view = AboutView(
        versionLine: version,
        onWebsite: { NSWorkspace.shared.open(AboutLinks.website) },
        onSource: { NSWorkspace.shared.open(AboutLinks.sourceRepo) },
        onLicense: { [weak self] in self?.showAcknowledgements(focus: .copyNestGPL) },
        onWhatsNew: { [weak self] in self?.showWhatsNew() },
        onAcknowledgements: { [weak self] in self?.showAcknowledgements(focus: nil) }
    )
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.title = "About CopyNest"
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.center()
    self.aboutWindow = window
    restoreAccessoryPolicyWhenAboutCloses(window)
    window.makeKeyAndOrderFront(nil)
}

/// Drops back to .accessory once the About window closes. Mirrors the Settings/What's New
/// restorers but stores its OWN observer so the three windows can't clobber each other.
private func restoreAccessoryPolicyWhenAboutCloses(_ window: NSWindow) {
    aboutCloseObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { _ in
        MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
    }
}
```

`showAcknowledgements(focus:)` (the License + Acknowledgements target; same window shape, own
window + observer):

```swift
/// Present the Acknowledgements window (the bundled-license reader). `focus` pre-selects an
/// entry: the About "License" button passes `.copyNestGPL` so it opens on the app's own GPL;
/// the "Acknowledgements" button passes nil (starts on the first entry). Same window pattern as
/// About/What's New, own retained window + observer. No clipboard content.
private func showAcknowledgements(focus: Acknowledgement?) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    if let acknowledgementsWindow {
        acknowledgementsWindow.makeKeyAndOrderFront(nil)
        return
    }
    let view = AcknowledgementsView(focus: focus)   // loader defaults to Bundle.module
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.title = "Acknowledgements"
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.center()
    self.acknowledgementsWindow = window
    acknowledgementsCloseObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { _ in
        MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
    }
    window.makeKeyAndOrderFront(nil)
}
```

One subtlety the implementer should know: because the Acknowledgements window is built ONCE and
retained (`isReleasedWhenClosed = false`), a second open with a different `focus` will NOT
re-select (the `if let acknowledgementsWindow { makeKeyAndOrderFront; return }` short-circuits, so
the `@State selected` from the first build persists). For v1 that is acceptable -- License and
Acknowledgements both open the same reader, and re-opening keeps the last-viewed entry, which is
fine. If per-entry focus on re-open is wanted later, the window can be rebuilt each time (drop the
retain) or the focus pushed via a binding; noted in Risks, not built for v1.

Wire-ups: NONE beyond these methods. `configureMenuBar`'s `case .about: self.showAbout()` already
dispatches the menu/popover About action to this rewritten method; no Action case is added.

### Step 6: doc sync

- `docs/ui-design.md` §15: PARTIAL → **SHIPPED** (custom SwiftUI About window + the
  Acknowledgements reader). Add a line: the ux #14 "Check for Updates…" button was intentionally
  dropped (there is no network/Sparkle updater) in favor of "What's New", which carries the
  changelog; the acronym renders via `AboutCopy.acronymAttributed()` (the C-O-P-Y-N-E-S-T emphasis
  is unit-pinned).
- `docs/feature-implementation.md` §10: "About window (#14)" → Shipped (custom panel replaces
  `orderFrontStandardAboutPanel`); "Acknowledgements sheet (#14)" → Shipped (GRDB + KeyboardShortcuts
  MIT + the app's GPL v3, full texts bundled on CopyNestCore, read via `LicenseTextLoader`). Note
  Check-for-Updates omitted (honest: no remote update mechanism).

## Security / invariants note

The lowest-surface plan in the set; state it plainly so a reviewer doesn't hunt for a threat that
isn't there:

- **No clipboard content, no decrypt, no Keychain.** The About and Acknowledgements windows render
  only static app metadata (name, version, the acronym, copyright) and bundled license texts. They
  touch NO `HistoryQuery`, NO `crypto.open`, NO `ClipStore`, NO master key. So -- like the ui-10
  What's New window -- they correctly need NO `ScreenCapturePolicy` exclusion; that absence is
  deliberate, not an oversight (stated here so a reviewer doesn't flag it).
- **No network.** `NSWorkspace.open(url)` hands a URL to the default browser; the APP makes no
  request. "Check for Updates" is deliberately omitted precisely because there is no network update
  mechanism and a button that faked one would be dishonest (see decision 3). The license texts are
  bundled, read-only files; nothing is fetched.
- **No new entitlement, nothing leaves the device, nothing logged.** No persisted state at all
  (the About window reads the bundle and the static `Acknowledgement.all`; it writes nothing). No
  content or metadata is logged.
- **GPL compliance is the one substantive correctness point.** The app is GNU GPL v3 (CLAUDE.md §8;
  `LICENSE`). Compliance here means (a) the app DISPLAYS its own GPL v3 (the About "License" button
  → the Acknowledgements reader focused on the CopyNest/GPL entry), and (b) it BUNDLES and shows the
  full license texts of its dependencies (GRDB MIT, KeyboardShortcuts MIT -- both MIT requires the
  copyright notice + permission text ship with the binary). The bundled `.txt` resources + the
  real-bundle canary test are what make this real; if the canary fails, a license isn't shipping
  and that's a compliance bug, not a test to delete.
- **The own-close-observer invariant (the one bug class to avoid).** The About and Acknowledgements
  windows each flip the activation policy to `.regular` while up and must restore `.accessory` on
  close via their OWN `aboutCloseObserver` / `acknowledgementsCloseObserver` -- never reuse
  `settingsCloseObserver` or `whatsNewCloseObserver`. Sharing one observer lets closing one window
  overwrite another's restore, leaving a lingering Dock icon (the exact ui-10 review finding).
- **The acronym must stay exact.** The C·O·P·Y·N·e·S·T emphasis is the product promise (CLAUDE.md
  §1; the 6th bold character is the lowercase `e` of "Needs"); the run-list builder + the two
  assertions (plain concat == the promise string, bold concat == the literal `COPYNeST`) make a
  wrong emphasis a test failure, not a silent regression.

## Non-goals

- **No "Check for Updates" button / Sparkle / auto-update.** There is no network update mechanism
  (ui-10 ships bundled notes only and named this a non-goal). The ux #14 mockup draws a "Check for
  Updates…" button; this plan deliberately OMITS it (hidden, not disabled) because a no-op button
  that implies a network check is dishonest and the codebase forbids dead affordances. "What's New"
  (which opens the ui-10 window) is the honest changelog surface and IS present. This is the one
  intentional deviation from the ux #14 mockup.
- **No remote/fetched license data or "latest version" check.** The acknowledgements + license
  texts are bundled; nothing is fetched or compared against a server.
- **No per-entry focus on RE-opening the retained Acknowledgements window.** The window is built
  once and keeps its last-viewed entry on re-open (decision in Step 5); rebuilding-per-open for
  fresh focus is deferred (noted in Risks).
- **No markdown/rich rendering of license texts.** They render as monospaced, selectable plain
  text in a scroll view -- verbatim, which is what license compliance wants.
- **No localization of the About copy.** The tagline, security line, and acronym are English (the
  package's `defaultLocalization` is `en`); a localized About is out of scope for v1.

## Test plan

XCTest, all pure/injectable -- no AppKit, no `Bundle.module` mocking gymnastics (the license loader
takes an injectable `read` closure; the canary uses the real `Bundle.module` deliberately). The
acronym builder, the version formatter, and the acknowledgements model + loader are the whole
testable surface; the windows and the `NSWorkspace.open` calls are the impure edges, review/live
verified. Modest growth from the 438 baseline (~13 new): this is a small, low-surface plan.

### `AboutCopyTests.swift` (new, UI tests, ~6 cases)

The acronym + version formatter (the pure copy seam):

| # | Test | Locks in |
|---|---|---|
| 1 | `testAcronymPlainTextEqualsThePromiseString` | the run-list's plain-text concatenation == `"Copy Once · Paste Your Needs · Secure and Trust"` (== `AboutCopy.promiseText`) -- the promise is reproduced letter-for-letter |
| 2 | `testAcronymBoldRunsSpellCopyNest` | concatenating only the emphasized (`.stronglyEmphasized`) runs == the literal `"COPYNeST"` (the 6th bold character is the LOWERCASE `e` of "Needs"; case-insensitively it spells the product name "CopyNest") -- the EXACT emphasis (the second `e` of "Needs" is bold, the first is not) |
| 3 | `testAcronymHasExactlyEightEmphasizedRuns` | there are exactly 8 bold runs (C,O,P,Y,N,E,S,T) -- a guard that no extra/missing letter is emphasized |
| 4 | `testVersionLineFull` | `versionLine(short: "0.1.0", build: "1")` == `"Version 0.1.0 (build 1)"` |
| 5 | `testVersionLineMissingBuildDropsSuffix` | `versionLine(short: "0.1.0", build: nil)` == `"Version 0.1.0"` (no "(build )") |
| 6 | `testVersionLineMissingShortUsesFallback` | `versionLine(short: nil, build: nil)` == `"Version 0.0.0"` (matches AppDelegate.currentVersion's fallback; never empty/"(null)") |

Tests 1-3 reconstruct the string from the `AttributedString` runs (iterate `runs` /
`characters`), so they fail if the builder's run list is edited wrongly -- the emphasis can't drift
silently.

### `AcknowledgementsTests.swift` (new, Core tests, ~7 cases)

The model + the loader with injected data, plus the real-bundle canary:

| # | Test | Locks in |
|---|---|---|
| 1 | `testAllListsThreeEntriesGPLFirst` | `Acknowledgement.all` has 3 entries; `all.first == .copyNestGPL` and its `licenseName == "GNU GPL v3"` (the app's own license is shown and first) |
| 2 | `testDependenciesAreGRDBAndKeyboardShortcutsBothMIT` | the other two are GRDB.swift + KeyboardShortcuts, both `licenseName == "MIT"`, with the expected `licenseResource` base-names |
| 3 | `testLoaderReadsInjectedText` | `LicenseTextLoader(read: { _ in "MIT TEXT" }).text(for: someAck) == "MIT TEXT"` (the injected lookup wins) |
| 4 | `testLoaderMissingResourceDegradesToFallback` | `LicenseTextLoader(read: { _ in nil }).text(for: grdb)` returns the fallback string (mentions the name, never crashes) -- a missing file can't break the window |
| 5 | `testRealBundledLicenseTextsShip` | the CANARY: `LicenseTextLoader()` (real `Bundle.module`) returns non-empty text for ALL THREE entries -- proves the `.process` resources are wired and the files copied (the GPL-compliance guarantee) |
| 6 | `testRealBundledGPLContainsSignature` | the real `copynest-gpl` text contains `"GNU GENERAL PUBLIC LICENSE"` -- the right file was copied (not an empty/placeholder) |
| 7 | `testRealBundledMITTextsContainPermissionGrant` | the real `grdb-license` and `keyboardshortcuts-license` texts each contain `"Permission is hereby granted"` (the MIT signature) -- both dep licenses ship verbatim |

Tests 5-7 are the GPL-compliance canaries (mirroring `ReleaseNotesTests`'s real-bundle canary):
if a license stops shipping or the wrong file is copied, they fail.

Suite count: 438 → **≈451** (6 + 7 = 13 new). The exact figure may shift a case; green is the bar.
Expected ripple: none in the existing suite. No `AppSettings` field, no `MenuBarController` change
(the `.about` / `.whatsNew` cases already exist), no schema/query change. `showAbout` is an
AppDelegate method not constructed under `swift test`, so its rewrite breaks nothing headless.

### Verified by review / live pass, not unit test

- **The About window renders** (icon, name, the version line, tagline, the acronym with the right
  letters bold, the security line, the two button rows, copyright): review confirms `AboutView`
  renders `AboutCopy.acronymAttributed()` and the closures are wired; the user live pass eyeballs
  the window (decision below). The acronym EMPHASIS is unit-pinned (tests 1-3); the visual
  bold-rendering is the live check.
- **The buttons act:** Website/Source open the browser to the `AboutLinks` URLs (review confirms
  `NSWorkspace.open`; live confirms the browser opens); License opens the Acknowledgements reader on
  the GPL entry; What's New opens the existing ui-10 window; Acknowledgements opens the reader.
- **The Acknowledgements reader shows the full bundled texts:** the real-bundle canary proves the
  texts SHIP (headless); live confirms selecting GRDB / KeyboardShortcuts / CopyNest shows each
  full scrollable license.
- **The own-close-observer is correct:** review confirms `aboutCloseObserver` /
  `acknowledgementsCloseObserver` are SEPARATE properties from `settingsCloseObserver` /
  `whatsNewCloseObserver`; live confirms opening About + Settings + What's New together and closing
  them in any order always drops back to `.accessory` (no lingering Dock icon).
- **Bundling in the signed `.app`:** `testRealBundledLicenseTextsShip` proves the SPM/`swift test`
  path; an `.app` build (`make app` / xcodebuild) + opening Acknowledgements confirms the texts are
  in the signed bundle (the package-product bundle path, like ui-10's notes).

## UI-verification note

This loop runs **no live automation** (the standing preference: for UI plans, ask before running
the `copynest-ui-automation` live pass; the user often verifies the UI themselves). Hand the visual
About + Acknowledgements windows to the user. The headless surfaces (the acronym emphasis, the
version formatter, the acknowledgements model + the real-bundle license canary) are fully
unit-covered above; the visual/impure edges below need the live app.

**User live checklist:**

1. Menu-bar popover (or the standard app menu) → **About CopyNest** opens the custom window (NOT
   the system about panel): icon, "CopyNest", "Version 0.1.0 (build 1)", the tagline, the acronym
   line with **C·O·P·Y·N·E·S·T** rendered bold (the second `e` of "Needs" bold, the first not),
   the lock security line, the two button rows, "© 2026 CopyNest · GNU GPL v3".
2. **Website** and **Source** each open the default browser to the configured URL (confirm the
   `AboutLinks` placeholders were replaced with the real repo/site, or note they're still
   placeholders).
3. **License** opens the Acknowledgements window scrolled to / selecting the **CopyNest · GNU GPL
   v3** entry; its full GPL text is shown and scrollable.
4. **What's New** opens the existing ui-10 What's New window (same as the menu/badge path).
5. **Acknowledgements** opens the reader listing CopyNest (GPL v3), GRDB.swift (MIT),
   KeyboardShortcuts (MIT); selecting each shows its FULL license text, scrollable and selectable.
6. Open About + Settings + What's New together, close them in different orders → the app always
   drops back to a menu-bar-only app (no Dock icon lingers). This is the own-close-observer proof.
7. "Check for Updates" is ABSENT (intentional): the second row is What's New · Acknowledgements
   only.

## Done-criteria checklist

Restated from `ui-11-about-window.md` "Done when":

- [ ] **About CopyNest opens the custom panel.** *Verify:* `showAbout` builds the `AboutView`
      window (review, replacing `orderFrontStandardAboutPanel`); `AboutCopyTests` pin the acronym
      emphasis + the version line; live check 1.
- [ ] **The acronym is reproduced letter-for-letter (the bold runs spell CopyNest).** *Verify:*
      `AboutCopyTests` 1-3 (plain concat == the promise; bold concat == the literal `COPYNeST`;
      exactly 8 bold runs); live
      check 1.
- [ ] **Acknowledgements lists the bundled licenses, full texts shown.** *Verify:*
      `AcknowledgementsTests` (the list shape 1-2 + the real-bundle canary 5-7 that all three
      `.txt` ship with their signature substrings); the `Package.swift` `.process` resources + the
      `project.yml` no-`sources` note; live checks 3 + 5.
- [ ] **GPL compliance: the app shows its own GPL v3 and bundles the dependency licenses.**
      *Verify:* `Acknowledgement.copyNestGPL` first + `testRealBundledGPLContainsSignature` +
      `testRealBundledMITTextsContainPermissionGrant`; the License button focuses the GPL entry
      (review); live checks 3 + 5.
- [ ] **The About/Acknowledgements windows have their OWN close observers (no Dock-icon clobber).**
      *Verify:* `aboutCloseObserver` / `acknowledgementsCloseObserver` separate from the Settings /
      What's New observers (review); live check 6.
- [ ] **`swift build` and `swift test` green (≈451), zero warnings.**

## Risks / open questions

1. **The placeholder URLs.** `AboutLinks.website` / `.sourceRepo` are guesses (`copynest.ai` /
   `github.com/copynest/CopyNest`, from the `ai.copynest.CopyNest` bundle id). The implementer must
   confirm or replace them with the real public site/repo before shipping (a release-checklist
   item; the `TODO(ship)` marks them). Not a functional risk -- a wrong URL just opens the wrong
   page; no app behavior depends on it.
2. **The "Check for Updates" omission deviates from the ux #14 mockup.** The mockup draws the
   button; this plan drops it (no network updater; an honest "What's New" replaces it). If the
   project owner wants the button back, the honest options are: relabel it "Release Notes" and have
   it call `showWhatsNew()` (same as the What's New button -- redundant), or leave it omitted (this
   plan's pick). Documented; revisit only if the owner objects.
3. **The bundled GPL text is large.** The full GPL v3 is ~35 KB of text; bundling it as a `.txt`
   resource adds that to the `.app` (negligible). It renders in a `ScrollView` -- fine. The MIT
   texts are tiny. No size concern, noted for completeness.
4. **Re-opening the retained Acknowledgements window keeps its last-viewed entry, ignoring a new
   `focus`.** Because the window is built once (`isReleasedWhenClosed = false`, the retain pattern),
   opening it via License (focus GPL) then via Acknowledgements (focus nil) re-shows the same window
   with whatever was last selected. Acceptable for v1 (both entry points open the same reader). If
   per-open focus matters later: drop the retain (rebuild each open) or push focus through a
   `@Binding`. Noted, not built.
5. **The app icon under `swift run` vs the signed `.app`.** `AppIcon` lives in the CopyNestApp asset
   catalog, not the CopyNestUI SPM module, so `NSImage(named: "AppIcon")` resolves in the signed
   `.app` but not under unbundled `swift run`; `AboutView.appIcon` falls back to an SF Symbol so
   the window still renders sensibly in `make run` / previews. Cosmetic; the real icon shows in the
   shipped app.
6. **Three `.regular`-flipping windows now share the policy dance.** With Settings (ui-09), What's
   New (ui-10), and now About + Acknowledgements, four retained windows each flip to `.regular` on
   open and restore `.accessory` on close via four separate observers. The invariant (own observer
   per window) holds, but the live check (#6) opening several together and closing in different
   orders is the proof that the four restorers compose correctly (closing the LAST one drops the
   Dock icon; closing an earlier one while another is still up correctly stays `.regular`). This is
   the one interaction worth the live pass.

---
*Generated: 2026-06-13*
*Based: docs/plan/ui-11-about-window.md (the 3 steps + done-criteria), docs/plan/PROGRESS.md (ui-08 the .about/.whatsNew Action cases + the popover About row + showAbout dispatch; ui-10 the showWhatsNew window pattern + its OWN whatsNewCloseObserver/restoreAccessoryPolicyWhenWhatsNewCloses, the Bundle.module-on-CopyNestCore .process bundling with NO project.yml sources entry, the injectable-loader + real-bundle-canary shape), docs/feature-implementation.md §10 (About window #14 + Acknowledgements sheet #14), docs/ui-design.md §15 (the ASCII mockup + the bold-letters-spell-CopyNest note), docs/ui/ux-design.html #14 (the about-icon/name/version/tagline/acronym/security-line/two-button-rows/copyright layout, the <b>C</b>opy <b>O</b>nce markup, and the Acknowledgements sheet listing GRDB + KeyboardShortcuts MIT), CLAUDE.md §1 (the CopyNest acronym/promise: "Copy Once · Paste Your Needs · Secure and Trust", bold letters spell C·o·p·y then N·e·s·t) + §8 (GNU GPL v3), source at HEAD 64fc669: Sources/CopyNestApp/AppDelegate.swift (showAbout stub at :638, the showWhatsNew window pattern at :695 + restoreAccessoryPolicyWhenWhatsNewCloses at :735 + whatsNewCloseObserver at :687, currentVersion at :647, openSettings at :594 + settingsCloseObserver, the configureMenuBar action switch with case .about/.whatsNew), Sources/CopyNestUI/MenuBar/MenuBarController.swift (the Action enum with .about/.whatsNew already present), Sources/CopyNestUI/Updates/WhatsNewView.swift (the SwiftUI window-body pattern to mirror), Sources/CopyNestCore/Updates/ReleaseNotes.swift (the ReleaseNotesLoader three-init shape: init(data:)/init(bundle:)/init() resolving Bundle.module, the internal-module-accessor subtlety), Tests/CopyNestCoreTests/ReleaseNotesTests.swift (the real-bundle canary pattern), Package.swift (CopyNestCore already has resources: [.process("Resources/release-notes.json")]; the license texts add to that list) + project.yml (CopyNestCore pulled as a package product with the guard comment, sources lists only CopyNestApp), Sources/CopyNestApp/Resources/Info.plist (CFBundleShortVersionString 0.1.0 / CFBundleVersion 1 / CFBundleName CopyNest), LICENSE (the repo's full GPL v3 text), .build/checkouts/GRDB.swift/LICENSE (MIT, Gwendal Roué) + .build/checkouts/KeyboardShortcuts/license (MIT, Sindre Sorhus); format model: docs/plan/ui-10-update-notes-detailed.md (the closest sibling: bundled-resource + reused-window patterns)*
*Prompt: Expand the ui-11 light plan into an implementation-ready plan for the lowest-security-surface feature in the set: a custom SwiftUI About window replacing orderFrontStandardAboutPanel (mirroring ui-10's showWhatsNew with its OWN aboutCloseObserver, NOT a shared one), showing icon/name/version+build/tagline/the exact CopyNest acronym (an AttributedString built from an explicit C-O-P-Y-N-E-S-T run list, two tests pinning plain-concat==the-promise and bold-concat==the-literal-COPYNeST)/a one-line security statement/copyright+GPL v3; six buttons with Check-for-Updates DROPPED (honest: no network/Sparkle updater) in favor of What's New (calls the existing showWhatsNew); an Acknowledgement static-list model + an injectable LicenseTextLoader (mirroring ReleaseNotesLoader: init(read:)/init(bundle:)/init() resolving Bundle.module, missing-file fallback) loading the dependency licenses (GRDB MIT, KeyboardShortcuts MIT) + the app's own GPL v3 as bundled .txt resources on CopyNestCore via .process (NO project.yml sources change); an AcknowledgementsView reader showing the full scrollable texts; a real-bundle canary proving all three license texts ship (the GPL-compliance guarantee); a ~13-case test plan growing the suite from 438 to ≈451.*
