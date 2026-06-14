// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI

/// Pure About-window copy builders: the CopyNest acronym (with the exact C-O-P-Y-N-e-S-T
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
