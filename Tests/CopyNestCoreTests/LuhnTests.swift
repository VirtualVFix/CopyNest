// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

final class LuhnTests: XCTestCase {
    func testValidNumbers() {
        XCTAssertTrue(Luhn.isValid("4111111111111111"))
        XCTAssertTrue(Luhn.isValid("5500000000000004"))
        XCTAssertTrue(Luhn.isValid("340000000000009"))
    }

    func testInvalidNumbers() {
        XCTAssertFalse(Luhn.isValid("4111111111111112"))
        XCTAssertFalse(Luhn.isValid("1234567890123456"))
    }
}
