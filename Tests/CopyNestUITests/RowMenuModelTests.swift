// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestCore
@testable import CopyNestUI

/// ui-07: the pure `RowMenuModel.sections(for:isLocked:)` matrix. The model is the ONE
/// place visibility lives (both the SwiftUI `.contextMenu` and the ⌘. NSMenu render it
/// verbatim), so these cases lock which entries appear for which row shape/state. The
/// security-relevant rows: a secret-shaped link offers no Open URL (a content-reading
/// action must not appear on a redacted/credential row), secrets are NOT hidden from the
/// menu (the funnel gates them at action time, visibility != security), and the five
/// unbuilt entries stay absent rather than shipping as dead rows.
final class RowMenuModelTests: XCTestCase {

    /// One row in whatever shape a case needs. Mirrors the `makeRow` helpers in the VM
    /// tests; `sourceBundleID`/`sourceAppName` drive the Never-capture entry, `pinned`
    /// flips Pin/Unpin, and `primaryType`/`redacted` drive Open URL via `isSecretShaped`.
    private func makeRow(
        primaryType: PrimaryType = .text,
        sourceBundleID: String? = "com.example.app",
        sourceAppName: String? = nil,
        pinned: Bool = false,
        redacted: Bool = false,
        preview: String = "x"
    ) -> HistoryRow {
        HistoryRow(
            id: UUID(), primaryType: primaryType, sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName, capturedAt: Date(), expiresAt: nil,
            pinned: pinned, redacted: redacted, byteSize: 0, preview: preview, labels: []
        )
    }

    /// Flat id list across every section, in display order, for order assertions.
    private func ids(_ sections: [[RowMenuEntry]]) -> [String] {
        sections.flatMap { $0.map(\.id) }
    }

    private func entry(_ sections: [[RowMenuEntry]], id: String) -> RowMenuEntry? {
        sections.flatMap { $0 }.first { $0.id == id }
    }

    // 1. A standard text row with a source app: the exact id order and the section
    // grouping, no Open URL (text is not a link).
    func testStandardTextRowSectionsAndOrder() {
        let sections = RowMenuModel.sections(for: makeRow(), isLocked: false)

        XCTAssertEqual(ids(sections),
                       ["paste", "paste-plain", "copy", "pin", "ttl", "move-to-secure", "never-capture", "details", "delete"])
        // The grouped sections (separators render between them). ui-17 adds Move to Secure to the
        // pin/ttl state section for a non-secret row.
        XCTAssertEqual(sections.map { $0.map(\.id) }, [
            ["paste", "paste-plain", "copy"],
            ["pin", "ttl", "move-to-secure"],
            ["never-capture", "details"],
            ["delete"]
        ])
        XCTAssertNil(entry(sections, id: "open-url"), "a text row offers no Open URL")
    }

    // 2. A link row gains the Open URL section, between the pin/ttl section and the
    // never-capture/details section.
    func testLinkRowShowsOpenURL() {
        let sections = RowMenuModel.sections(for: makeRow(primaryType: .link), isLocked: false)

        XCTAssertEqual(ids(sections),
                       ["paste", "paste-plain", "copy", "pin", "ttl", "move-to-secure", "open-url", "never-capture", "details", "delete"])
        let openURL = entry(sections, id: "open-url")
        XCTAssertEqual(openURL?.title, "Open URL")
        XCTAssertEqual(openURL?.action, .openURL)
    }

    // 3. A redacted (secret-shaped) link row hides Open URL: a content-reading action
    // must not appear on a row whose content is masked. Visibility reads isSecretShaped.
    func testSecretShapedLinkRowHidesOpenURL() {
        let sections = RowMenuModel.sections(for: makeRow(primaryType: .link, redacted: true), isLocked: false)

        XCTAssertNil(entry(sections, id: "open-url"),
                     "a secret-shaped link must not offer Open URL (the read could touch its content)")
        // But it is still a normal menu otherwise.
        XCTAssertNotNil(entry(sections, id: "paste"))
        XCTAssertNotNil(entry(sections, id: "delete"))
    }

    // 4. A credential row keeps Paste / Copy / Delete: secrets are NOT hidden from the
    // menu. The FUNNEL gates them at action time; visibility is not the security boundary.
    func testCredentialRowKeepsPasteCopyDelete() {
        let sections = RowMenuModel.sections(for: makeRow(primaryType: .credential), isLocked: false)

        XCTAssertNotNil(entry(sections, id: "paste"), "a credential is still pasteable (gated, not hidden)")
        XCTAssertNotNil(entry(sections, id: "copy"), "a credential is still copyable (gated, not hidden)")
        XCTAssertNotNil(entry(sections, id: "delete"))
        // A credential is not a link, so no Open URL regardless of the secret shape.
        XCTAssertNil(entry(sections, id: "open-url"))
    }

    // 5. A pinned row flips the Pin entry to Unpin, title and icon.
    func testPinnedRowShowsUnpin() {
        let pinned = RowMenuModel.sections(for: makeRow(pinned: true), isLocked: false)
        let unpinned = RowMenuModel.sections(for: makeRow(pinned: false), isLocked: false)

        let pinEntryWhenPinned = entry(pinned, id: "pin")
        XCTAssertEqual(pinEntryWhenPinned?.title, "Unpin")
        XCTAssertEqual(pinEntryWhenPinned?.systemImage, "pin.slash")

        let pinEntryWhenUnpinned = entry(unpinned, id: "pin")
        XCTAssertEqual(pinEntryWhenUnpinned?.title, "Pin")
        XCTAssertEqual(pinEntryWhenUnpinned?.systemImage, "pin")
    }

    // 6. A row with no sourceBundleID has no Never-capture entry (nothing to deny);
    // Show details remains in the same section.
    func testNoBundleIDHidesNeverCapture() {
        let sections = RowMenuModel.sections(for: makeRow(sourceBundleID: nil), isLocked: false)

        XCTAssertNil(entry(sections, id: "never-capture"), "no source bundle id -> nothing to never-capture")
        XCTAssertNotNil(entry(sections, id: "details"), "Show details survives a nil source")
        // Without never-capture, the info section is just [details]. The non-secret row still carries
        // Move to Secure in the pin/ttl section (ui-17).
        XCTAssertEqual(sections.map { $0.map(\.id) }, [
            ["paste", "paste-plain", "copy"],
            ["pin", "ttl", "move-to-secure"],
            ["details"],
            ["delete"]
        ])
    }

    // 7. The Never-capture title prefers the app name, falling back to the bundle id.
    func testNeverCaptureTitlePrefersAppName() {
        let named = RowMenuModel.sections(
            for: makeRow(sourceBundleID: "com.tinyspeck.slackmacgap", sourceAppName: "Slack"),
            isLocked: false
        )
        XCTAssertEqual(entry(named, id: "never-capture")?.title, "Never capture from \u{201C}Slack\u{201D}",
                       "the curly-quoted app name when present")

        let unnamed = RowMenuModel.sections(
            for: makeRow(sourceBundleID: "com.tinyspeck.slackmacgap", sourceAppName: nil),
            isLocked: false
        )
        XCTAssertEqual(entry(unnamed, id: "never-capture")?.title,
                       "Never capture from \u{201C}com.tinyspeck.slackmacgap\u{201D}",
                       "the bundle id when the app name is nil")
    }

    // 8. While locked the model returns no sections at all: defense in depth on top of
    // the locked panel rendering no rows and the ⌘. handler sitting behind the lock gate.
    func testLockedReturnsEmptySections() {
        let sections = RowMenuModel.sections(for: makeRow(primaryType: .link), isLocked: true)
        XCTAssertTrue(sections.isEmpty, "a locked panel exposes no menu (defense in depth)")
    }

    // 9. The Set TTL submenu carries all five choices with stable ids, the exact
    // intervals (from now), and forever -> nil.
    func testTTLSubmenuChoicesAndIntervals() {
        let sections = RowMenuModel.sections(for: makeRow(), isLocked: false)
        let ttl = entry(sections, id: "ttl")
        XCTAssertNotNil(ttl, "the Set TTL parent entry is present")
        XCTAssertNil(ttl?.action, "the submenu parent carries no direct action")

        let submenu = ttl?.submenu ?? []
        XCTAssertEqual(submenu.map(\.id),
                       ["ttl-oneHour", "ttl-oneDay", "ttl-sevenDays", "ttl-thirtyDays", "ttl-forever"],
                       "five choices, stable ids in order")
        XCTAssertEqual(submenu.map(\.title), ["1 hour", "1 day", "7 days", "30 days", "Keep forever"])

        // Intervals counted from now: 3600 / 86 400 / 604 800 / 2 592 000 / nil.
        XCTAssertEqual(RowMenuTTL.oneHour.interval, 3600)
        XCTAssertEqual(RowMenuTTL.oneDay.interval, 86_400)
        XCTAssertEqual(RowMenuTTL.sevenDays.interval, 604_800)
        XCTAssertEqual(RowMenuTTL.thirtyDays.interval, 2_592_000)
        XCTAssertNil(RowMenuTTL.forever.interval)
        // And the entries' actions carry the matching choice.
        XCTAssertEqual(submenu.first { $0.id == "ttl-oneHour" }?.action, .setTTL(.oneHour))
        XCTAssertEqual(submenu.first { $0.id == "ttl-forever" }?.action, .setTTL(.forever))
    }

    // 10. Delete is destructive and the last entry, alone in its own (final) section.
    func testDeleteIsDestructiveAndLastSection() {
        let sections = RowMenuModel.sections(for: makeRow(), isLocked: false)

        let delete = entry(sections, id: "delete")
        XCTAssertEqual(delete?.isDestructive, true, "Delete carries the destructive role")
        XCTAssertEqual(sections.last?.map(\.id), ["delete"], "Delete is alone in the final section")
        // Nothing else is destructive.
        let otherDestructive = sections.flatMap { $0 }.filter { $0.id != "delete" && $0.isDestructive }
        XCTAssertTrue(otherDestructive.isEmpty, "only Delete is destructive")
    }

    // 11. The remaining unbuilt entries are absent (hidden, not disabled): their backing
    // features do not exist. feature-06 added "Paste with transform" (now dropped from this
    // set and covered by the transform-submenu cases below); the other four stay absent.
    func testUnbuiltEntriesAreAbsent() {
        // Exercise both a plain and a link row so neither shape sneaks one in.
        for row in [makeRow(), makeRow(primaryType: .link), makeRow(primaryType: .credential)] {
            let titles = Set(RowMenuModel.sections(for: row, isLocked: false).flatMap { $0 }.map(\.title))
            // "Move to Secure" left this set in ui-17: it is now modeled (the inline shield + this
            // menu entry both route to feature-14's reclassify). The still-unbuilt four stay absent.
            for absent in ["Add tag\u{2026}", "Add tag...",
                           "Edit before paste\u{2026}", "Edit before paste...",
                           "Save to file\u{2026}", "Save to file..."] {
                XCTAssertFalse(titles.contains(absent), "\(absent) must not appear (its feature is not built)")
            }
        }
    }

    // MARK: - feature-06: the "Paste with transform" submenu

    // 13. A non-secret row with available transforms gains the "Paste with transform"
    // submenu; its children are exactly the handed-in transform list, each dispatching
    // .pasteWithTransform(id).
    func testPlainRowShowsTransformSubmenu() {
        let transforms: [Transform] = [.builtin(.trimWhitespace), .builtin(.jsonPretty)]
        let sections = RowMenuModel.sections(for: makeRow(), isLocked: false, transforms: transforms)

        let parent = entry(sections, id: "transform")
        XCTAssertNotNil(parent, "a non-secret row with transforms gains the submenu parent")
        XCTAssertEqual(parent?.title, "Paste with transform")
        XCTAssertNil(parent?.action, "the submenu parent carries no direct action")
        XCTAssertEqual(parent?.keyHint, .optionCommandReturn, "the parent advertises the ⌥⌘↩ last-transform hint")

        XCTAssertEqual(parent?.submenu.map(\.title), ["Trim & collapse whitespace", "JSON pretty-print"],
                       "the children list the handed-in transforms")
        XCTAssertEqual(parent?.submenu.compactMap(\.action),
                       [.pasteWithTransform(BuiltinTransform.trimWhitespace.id),
                        .pasteWithTransform(BuiltinTransform.jsonPretty.id)],
                       "each child dispatches pasteWithTransform with its id")
        XCTAssertTrue(parent?.submenu.allSatisfy { $0.keyHint == nil } ?? false,
                      "the children carry no key hint (the hint lives on the parent)")
    }

    // 14. THE invariant at the menu layer: a secret-shaped row (credential or redacted) is
    // offered NO transform entry, because a credential is never transformed. Even with a full
    // transform list, the entry must be absent.
    func testSecretShapedRowHidesTransformSubmenu() {
        let transforms: [Transform] = [.builtin(.trimWhitespace)]
        for secret in [makeRow(primaryType: .credential), makeRow(primaryType: .text, redacted: true)] {
            let sections = RowMenuModel.sections(for: secret, isLocked: false, transforms: transforms)
            XCTAssertNil(entry(sections, id: "transform"),
                         "a secret-shaped row must not offer Paste with transform (a credential is never transformed)")
            // It is still a normal menu otherwise (the gate is at action time, not visibility).
            XCTAssertNotNil(entry(sections, id: "paste"), "the row is still pasteable (gated, not hidden)")
        }
    }

    // 15. An empty transforms list omits the entry entirely (no dead submenu parent).
    func testNoTransformsHidesSubmenu() {
        let sections = RowMenuModel.sections(for: makeRow(), isLocked: false, transforms: [])
        XCTAssertNil(entry(sections, id: "transform"), "no transforms available -> no submenu parent")
        // And the default (no transforms arg) also omits it, so pre-feature-06 callers are unchanged.
        XCTAssertNil(entry(RowMenuModel.sections(for: makeRow(), isLocked: false), id: "transform"),
                     "the defaulted (empty) transforms list surfaces no submenu")
    }

    // 16. The children are the built-ins plus ONLY enabled user scripts: built through the
    // same TransformConfig.availableTransforms() the app feeds the model, so a disabled script
    // never reaches the menu (defense in depth on the store's enabled gate).
    func testTransformSubmenuListsBuiltinsAndEnabledScriptsOnly() {
        let enabled = UserScript(name: "Shout", source: "function transform(i){ return i.toUpperCase() }", enabled: true)
        let disabled = UserScript(name: "Hidden", source: "function transform(i){ return i }", enabled: false)
        let config = TransformConfig(userScripts: [enabled, disabled])
        let transforms = config.availableTransforms()

        let sections = RowMenuModel.sections(for: makeRow(), isLocked: false, transforms: transforms)
        let childTitles = entry(sections, id: "transform")?.submenu.map(\.title) ?? []

        XCTAssertEqual(childTitles.count, BuiltinTransform.allCases.count + 1,
                       "the 8 built-ins plus the one ENABLED script")
        XCTAssertTrue(childTitles.contains("Shout"), "the enabled user script appears")
        XCTAssertFalse(childTitles.contains("Hidden"), "the disabled user script is excluded")
        for builtin in BuiltinTransform.allCases {
            XCTAssertTrue(childTitles.contains(builtin.title), "\(builtin.title) is offered")
        }
    }

    // 12. Key hints appear ONLY on the two entries whose keys really work in the panel
    // today (↩ on Paste, ⌥↩ on Paste as plain text); every other entry has none, per
    // the ui-02 no-dead-hints rule.
    func testKeyHintsOnlyOnPasteEntries() {
        let sections = RowMenuModel.sections(for: makeRow(primaryType: .link), isLocked: false)

        XCTAssertEqual(entry(sections, id: "paste")?.keyHint, .returnKey)
        XCTAssertEqual(entry(sections, id: "paste-plain")?.keyHint, .optionReturn)

        for other in ["copy", "pin", "ttl", "open-url", "never-capture", "details", "delete"] {
            XCTAssertNil(entry(sections, id: other)?.keyHint, "\(other) advertises no key hint")
        }
    }

    // MARK: - ui-17: the "Move to Secure" entry (the feature-14 reclassify surface)

    /// The item-state section (the one carrying Pin) as ids, for placement assertions.
    private func stateSectionIDs(_ sections: [[RowMenuEntry]]) -> [String]? {
        sections.first { $0.contains { $0.id == "pin" } }?.map(\.id)
    }

    // ui-17.1. A non-secret row offers a "Move to Secure" entry routing to .moveToSecure,
    // glyphed lock.shield (matching the inline shield).
    func testNonSecretRowOffersMoveToSecure() {
        let move = entry(RowMenuModel.sections(for: makeRow(), isLocked: false), id: "move-to-secure")
        XCTAssertEqual(move?.title, "Move to Secure")
        XCTAssertEqual(move?.systemImage, "lock.shield")
        XCTAssertEqual(move?.action, .moveToSecure)
    }

    // ui-17.2. SECURITY: an already-secret row (credential OR redacted) is NEVER offered the
    // escalate -- it has nothing to escalate, so the entry is hidden (the same isSecretShaped
    // gate the inline shield reads, so the two surfaces can't disagree).
    func testSecretShapedRowHidesMoveToSecure() {
        for secret in [makeRow(primaryType: .credential), makeRow(redacted: true)] {
            let sections = RowMenuModel.sections(for: secret, isLocked: false)
            XCTAssertNil(entry(sections, id: "move-to-secure"),
                         "a secret-shaped row must not offer Move to Secure (nothing to escalate)")
            // Still a normal menu otherwise: the gate is visibility-of-this-entry, not the whole menu.
            XCTAssertNotNil(entry(sections, id: "paste"))
            XCTAssertNotNil(entry(sections, id: "delete"))
        }
    }

    // ui-17.3. The entry sits in the item-state section AFTER Set TTL for a non-secret row;
    // a secret row's state section stays [pin, ttl].
    func testMoveToSecureSitsInStateSectionAfterTTL() {
        XCTAssertEqual(stateSectionIDs(RowMenuModel.sections(for: makeRow(), isLocked: false)),
                       ["pin", "ttl", "move-to-secure"],
                       "Move to Secure follows Set TTL in the item-state section")
        XCTAssertEqual(stateSectionIDs(RowMenuModel.sections(for: makeRow(primaryType: .credential), isLocked: false)),
                       ["pin", "ttl"],
                       "a secret row's state section is unchanged")
    }

    // ui-17.4. The entry advertises no key hint: there is no global hotkey for Move to Secure,
    // and the no-dead-hints rule forbids advertising one.
    func testMoveToSecureHasNoKeyHint() {
        let move = entry(RowMenuModel.sections(for: makeRow(), isLocked: false), id: "move-to-secure")
        XCTAssertNotNil(move, "precondition: the entry exists on a non-secret row")
        XCTAssertNil(move?.keyHint, "Move to Secure advertises no key hint (no binding exists)")
    }
}
#endif
