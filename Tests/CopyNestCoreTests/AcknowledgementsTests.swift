// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// ui-11: the Acknowledgements model + the injectable `LicenseTextLoader` behind the About
/// window's license reader. `Acknowledgement.all` is the static list the view renders; the loader
/// reads each bundled license `.txt` via `Bundle.module` (mirroring `ReleaseNotesLoader`).
///
/// GPL compliance is the substantive correctness point here: the app must DISPLAY its own GPL v3
/// and BUNDLE the dependency licenses (GRDB MIT, KeyboardShortcuts MIT). The injected-`read` tests
/// pin the loader's hit/miss behaviour without bundle gymnastics; the real-bundle canaries (5-7)
/// prove the `.process` resources actually ship with the right contents. If a canary fails, a
/// license isn't shipping -- that's a compliance bug, not a test to delete.
final class AcknowledgementsTests: XCTestCase {

    // MARK: - The static list shape

    // #1: three entries, the app's own GPL v3 listed FIRST (the License button focuses it).
    func testAllListsThreeEntriesGPLFirst() {
        XCTAssertEqual(Acknowledgement.all.count, 3)
        XCTAssertEqual(Acknowledgement.all.first, .copyNestGPL)
        XCTAssertEqual(Acknowledgement.all.first?.name, "CopyNest")
        XCTAssertEqual(Acknowledgement.all.first?.licenseName, "GNU GPL v3")
        XCTAssertEqual(Acknowledgement.all.first?.licenseResource, "copynest-gpl")
    }

    // #2: the other two entries are GRDB.swift + KeyboardShortcuts (in that order), both MIT, each
    // with its expected bundled-resource base-name set.
    func testDependenciesAreGRDBAndKeyboardShortcutsBothMIT() {
        let grdb = Acknowledgement.all[1]
        XCTAssertEqual(grdb.name, "GRDB.swift")
        XCTAssertEqual(grdb.licenseName, "MIT")
        XCTAssertEqual(grdb.licenseResource, "grdb-license")

        let ks = Acknowledgement.all[2]
        XCTAssertEqual(ks.name, "KeyboardShortcuts")
        XCTAssertEqual(ks.licenseName, "MIT")
        XCTAssertEqual(ks.licenseResource, "keyboardshortcuts-license")

        // Every entry names a bundled resource (the loader keys on it; an empty one can't load).
        for ack in Acknowledgement.all {
            XCTAssertFalse(ack.licenseResource.isEmpty, "\(ack.name) has no licenseResource")
            XCTAssertFalse(ack.blurb.isEmpty, "\(ack.name) has no blurb")
        }
    }

    // MARK: - The loader with an injected read closure

    // #3: the injected lookup wins -- `text(for:)` returns exactly what `read` maps the resource to.
    func testLoaderReadsInjectedText() {
        let loader = LicenseTextLoader(read: { _ in "MIT TEXT" })
        XCTAssertEqual(loader.text(for: Acknowledgement.all[1]), "MIT TEXT")
    }

    // The loader keys on `licenseResource`, so different entries read different texts.
    func testLoaderKeysOnLicenseResource() {
        let texts = [
            "copynest-gpl": "GPL BODY",
            "grdb-license": "GRDB BODY",
            "keyboardshortcuts-license": "KS BODY"
        ]
        let loader = LicenseTextLoader(read: { texts[$0] })
        XCTAssertEqual(loader.text(for: .copyNestGPL), "GPL BODY")
        XCTAssertEqual(loader.text(for: Acknowledgement.all[1]), "GRDB BODY")
        XCTAssertEqual(loader.text(for: Acknowledgement.all[2]), "KS BODY")
    }

    // #4: a missing/unreadable resource (read -> nil) degrades to the fallback line naming the
    // component, never crashing the window. The file STILL ships; this is only the reader's
    // fallback.
    func testLoaderMissingResourceDegradesToFallback() {
        let loader = LicenseTextLoader(read: { _ in nil })
        let grdb = Acknowledgement.all[1]
        let fallback = loader.text(for: grdb)
        XCTAssertTrue(fallback.contains(grdb.name),
                      "the fallback names the component so the user can find the source")
        XCTAssertTrue(fallback.contains("unavailable"),
                      "the fallback reads as a degraded-but-safe line, not the license text")
    }

    // MARK: - Real bundle (the GPL-compliance canaries that the resources actually ship)

    // #5: the canary -- the parameterless `LicenseTextLoader()` (real `Bundle.module`) returns
    // non-empty text for ALL THREE entries. Proves the `.process` resources are wired and the
    // files were copied. If this fails, a license isn't bundling (a compliance bug).
    func testRealBundledLicenseTextsShip() {
        let loader = LicenseTextLoader()
        for ack in Acknowledgement.all {
            let text = loader.text(for: ack)
            XCTAssertFalse(
                text.isEmpty,
                "\(ack.name)'s license failed to load — check Package.swift `.process(\"Resources/\(ack.licenseResource).txt\")`"
            )
            XCTAssertFalse(
                text.contains("unavailable"),
                "\(ack.name) fell back to the missing-resource string — the bundled .txt is not shipping"
            )
        }
    }

    // #6: the real `copynest-gpl` text contains the GPL header -- the right file was copied (the
    // app shows its own GPL v3), not an empty or placeholder file.
    func testRealBundledGPLContainsSignature() {
        let gpl = LicenseTextLoader().text(for: .copyNestGPL)
        XCTAssertTrue(gpl.contains("GNU GENERAL PUBLIC LICENSE"),
                      "the bundled copynest-gpl.txt must be the GPL v3 text")
    }

    // #7: the real GRDB + KeyboardShortcuts texts each carry the MIT permission grant -- both
    // dependency licenses ship verbatim (MIT requires the notice + permission text travel with
    // the binary).
    func testRealBundledMITTextsContainPermissionGrant() {
        let loader = LicenseTextLoader()
        for ack in [Acknowledgement.all[1], Acknowledgement.all[2]] {
            XCTAssertTrue(
                loader.text(for: ack).contains("Permission is hereby granted"),
                "\(ack.name)'s bundled MIT text is missing the permission grant"
            )
        }
    }
}
