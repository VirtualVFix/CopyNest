// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import XCTest
@testable import CopyNestUI

// ui-09: the Settings window's sidebar/detail split is driven by the pure SettingsSection
// enum (CaseIterable, one title + SF Symbol per case, in the old TabView order). Only the
// enum is headlessly testable -- the NavigationSplitView shell, the bindings, and the
// @AppStorage persistence need a live window and are review-/live-verified. These tests
// lock the section model so a reorder, a relabel, or (most importantly) a rawValue rename
// can't slip through: the @AppStorage("settings.selectedSection") key persists the
// rawValue, so renaming a case would silently drop a user's saved section back to General.
//
// ui-19 appends the `.logs` section LAST. The append-LAST rule + the unchanged raw values
// are the stability guard: a reorder or a rename would reset a user's persisted selection.
final class SettingsSectionTests: XCTestCase {

    // #1: sidebar order matches the spec (View sits between General and Capture), and ui-19's
    // `.logs` is appended LAST so the persisted selection of the existing six can't shift.
    func testAllCasesInSpecOrder() {
        XCTAssertEqual(
            SettingsSection.allCases,
            [.general, .view, .capture, .security, .sync, .keyboard, .logs]
        )
    }

    // #2: every section has a non-empty title, and the titles are the exact pre-refactor
    // .tabItem labels (a relabel that diverges from the shipped wording is caught here).
    func testEveryCaseHasNonEmptyTitle() {
        for section in SettingsSection.allCases {
            XCTAssertFalse(section.title.isEmpty, "\(section) has an empty title")
        }
        XCTAssertEqual(SettingsSection.general.title, "General")
        XCTAssertEqual(SettingsSection.view.title, "View")
        XCTAssertEqual(SettingsSection.capture.title, "Capture")
        XCTAssertEqual(SettingsSection.security.title, "Security")
        XCTAssertEqual(SettingsSection.sync.title, "Sync")
        XCTAssertEqual(SettingsSection.keyboard.title, "Keyboard")
        XCTAssertEqual(SettingsSection.logs.title, "Logs")
    }

    // #3: every section has a non-empty SF Symbol, matching the pre-refactor .tabItem symbols
    // (a swapped or emptied symbol would ship the wrong sidebar icon).
    func testEveryCaseHasSystemImage() {
        for section in SettingsSection.allCases {
            XCTAssertFalse(section.systemImage.isEmpty, "\(section) has an empty systemImage")
        }
        XCTAssertEqual(SettingsSection.general.systemImage, "gearshape")
        XCTAssertEqual(SettingsSection.view.systemImage, "slider.horizontal.3")
        XCTAssertEqual(SettingsSection.capture.systemImage, "doc.on.clipboard")
        XCTAssertEqual(SettingsSection.security.systemImage, "lock")
        XCTAssertEqual(SettingsSection.sync.systemImage, "icloud")
        XCTAssertEqual(SettingsSection.keyboard.systemImage, "keyboard")
        XCTAssertEqual(SettingsSection.logs.systemImage, "list.bullet.rectangle")
    }

    // #4: rawValues are stable identifiers and round-trip. The @AppStorage selection key
    // persists the rawValue; assert each one so a rename that would silently reset a user's
    // saved section to General is caught, and confirm SettingsSection(rawValue:) decodes back
    // to the same case.
    func testRawValuesAreStableForAppStorage() {
        let expected: [SettingsSection: String] = [
            .general: "general",
            .view: "view",
            .capture: "capture",
            .security: "security",
            .sync: "sync",
            .keyboard: "keyboard",
            .logs: "logs",
        ]
        for section in SettingsSection.allCases {
            XCTAssertEqual(section.rawValue, expected[section], "\(section) rawValue changed")
            XCTAssertEqual(
                SettingsSection(rawValue: section.rawValue),
                section,
                "\(section) does not round-trip through rawValue"
            )
        }
    }

    // #5: id == rawValue for every case (the List/Identifiable contract the sidebar relies on).
    func testIDMatchesRawValue() {
        for section in SettingsSection.allCases {
            XCTAssertEqual(section.id, section.rawValue)
        }
    }

    // E1 (ui-19): `.logs` is the LAST case. Appending last leaves the existing six at their
    // positions, so a user who last viewed Security still decodes to .security. Inserting it
    // anywhere else is the failure this pins.
    func testLogsIsLastCase() {
        XCTAssertEqual(SettingsSection.allCases.last, .logs, "the Logs section must be appended LAST")
    }

    // E3 (ui-19): the first six raw values + their order are unchanged after the append, so the
    // persisted @AppStorage("settings.selectedSection") can never shift to a different section.
    func testExistingRawValuesUnchangedAfterAppendingLogs() {
        XCTAssertEqual(
            SettingsSection.allCases.prefix(6).map(\.rawValue),
            ["general", "view", "capture", "security", "sync", "keyboard"],
            "appending .logs must not move or rename the existing six sections"
        )
        XCTAssertEqual(SettingsSection.logs.rawValue, "logs")
    }
}
#endif
