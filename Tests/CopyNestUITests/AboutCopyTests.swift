// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestUI

// ui-11: AboutCopy is the pure copy seam behind the custom About window -- the acronym
// AttributedString builder and the version-line formatter. The NSWindow hosting and the
// NSWorkspace.open button actions are the impure edges (review/live verified); everything a
// unit test can reach is here.
//
// The load-bearing pair is the acronym: the bold runs are the product promise (CLAUDE.md §1).
// These tests reconstruct the plain string and the emphasized string from the AttributedString
// runs, so a wrong edit to the builder's run list fails the build rather than silently changing
// the emphasis. The 6th bold character is the LOWERCASE `e` of "Ne[e]ds"; case-insensitively the
// bold runs spell "CopyNest". Do NOT "correct" the expectation to COPYNEST.
final class AboutCopyTests: XCTestCase {

    /// Splits the acronym AttributedString into (plainConcat, boldConcat, boldRunCount).
    /// A run counts as bold when it carries `.stronglyEmphasized` (the marker the builder sets via
    /// `inlinePresentationIntent`). AttributedString coalesces adjacent same-attribute runs, so the
    /// bold-run count is one per emphasized letter (each bold letter is fenced by plain text).
    private func classifyAcronym() -> (plain: String, bold: String, boldRunCount: Int) {
        let attributed = AboutCopy.acronymAttributed()
        var plain = ""
        var bold = ""
        var boldRunCount = 0
        for run in attributed.runs {
            let text = String(attributed[run.range].characters)
            plain += text
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                bold += text
                boldRunCount += 1
            }
        }
        return (plain, bold, boldRunCount)
    }

    // MARK: - Acronym

    // #1: the run list's plain-text concatenation reproduces the promise string letter-for-letter
    // (and equals the exposed AboutCopy.promiseText). The promise can't drift from CLAUDE.md §1.
    func testAcronymPlainTextEqualsThePromiseString() {
        XCTAssertEqual(classifyAcronym().plain, "Copy Once · Paste Your Needs · Secure and Trust")
        XCTAssertEqual(classifyAcronym().plain, AboutCopy.promiseText,
                       "the rendered plain text must match the exposed promiseText")
    }

    // #2: concatenating ONLY the emphasized runs yields the literal "COPYNeST" -- the exact
    // emphasis. The 6th bold char is the LOWERCASE `e` (the second `e` of "Needs" is bold, the
    // first is not). Case-insensitively it spells the product name "CopyNest".
    func testAcronymBoldRunsSpellCopyNest() {
        XCTAssertEqual(classifyAcronym().bold, "COPYNeST",
                       "bold runs are the literal promise chars C O P Y N e S T (6th is lowercase e)")
        XCTAssertEqual(classifyAcronym().bold.lowercased(), "copynest",
                       "case-insensitively the bold runs spell the product name")
    }

    // #3: exactly 8 emphasized runs (C,O,P,Y,N,e,S,T) -- a guard that no extra or missing letter
    // is emphasized even if the concatenations happened to line up.
    func testAcronymHasExactlyEightEmphasizedRuns() {
        XCTAssertEqual(classifyAcronym().boldRunCount, 8)
    }

    // MARK: - Version line

    // #4: both strings present -> "Version <short> (build <build>)".
    func testVersionLineFull() {
        XCTAssertEqual(AboutCopy.versionLine(short: "0.1.0", build: "1"), "Version 0.1.0 (build 1)")
    }

    // #5: a missing build drops the "(build …)" suffix entirely (no "(build )" / "(null)").
    func testVersionLineMissingBuildDropsSuffix() {
        XCTAssertEqual(AboutCopy.versionLine(short: "0.1.0", build: nil), "Version 0.1.0")
        XCTAssertEqual(AboutCopy.versionLine(short: "0.1.0", build: ""), "Version 0.1.0",
                       "an empty build string is treated the same as a missing one")
    }

    // #6: a missing short version falls back to "0.0.0" (AppDelegate.currentVersion's fallback),
    // so the window never shows an empty or "(null)" version.
    func testVersionLineMissingShortUsesFallback() {
        XCTAssertEqual(AboutCopy.versionLine(short: nil, build: nil), "Version 0.0.0")
        XCTAssertEqual(AboutCopy.versionLine(short: "", build: nil), "Version 0.0.0",
                       "an empty short version uses the same 0.0.0 fallback")
    }
}
#endif
