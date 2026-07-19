// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit

/// The user's per-app pasteboard-read choice, reflected from `NSPasteboard.accessBehavior`
/// (read-only; the OS owns it, CopyNest never sets it). Named for what CopyNest DOES with the
/// value, not the AppKit label, so the capture seam stays version-agnostic and the test fakes
/// can inject any value with no OS dependency. `.unknown` is the pre-15.4 / unavailable case,
/// treated as "proceed" because those OS versions have no privacy alert to honor.
public enum PasteboardAccess: Sendable, Equatable {
    case allow          // NSPasteboardAccessBehaviorAlwaysAllow
    case ask            // NSPasteboardAccessBehaviorAsk: undecided, the coordinator defers (ui-15), never reads
    case deny           // NSPasteboardAccessBehaviorAlwaysDeny: the hardest stop, never read
    case systemDefault  // NSPasteboardAccessBehaviorDefault: no per-app choice recorded yet; proceed, the OS
                        // owns any first-read alert and flips the state to .ask itself
    case unknown        // pre-15.4 / unavailable / unrecognized: proceed
}

public extension PasteboardAccess {
    /// Map the AppKit value (15.4+). Kept next to the enum so the AppKit type is confined to
    /// Core's edge. `.default` (unset / OS-decides) maps to `.systemDefault`, which proceeds; the
    /// OS itself flips to `.ask` on the app's first pasteboard read if it decides to prompt. A
    /// future or unrecognized raw value degrades to `.unknown` (proceed) via `@unknown default`,
    /// NEVER to `.deny`, so an unhandled label can never silently stop capture.
    @available(macOS 15.4, *)
    init(_ behavior: NSPasteboard.AccessBehavior) {
        switch behavior {
        case .alwaysAllow: self = .allow
        case .ask:         self = .ask
        case .alwaysDeny:  self = .deny
        case .default:     self = .systemDefault
        @unknown default:  self = .unknown
        }
    }
}
#endif
