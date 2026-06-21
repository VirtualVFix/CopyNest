// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import CopyNestCore

/// What the status-item glyph is showing. A view swap over one base symbol with at most
/// one badge overlay. Pure: resolve() picks the state from app signals and symbol maps it
/// to a base + badge, both unit-tested. The NSImage composition and the button.image
/// assignment are the impure edge in MenuBarController.
public enum MenuBarIconState: Equatable, Sendable {
    case idle
    case capturing        // ~150 ms pulse on a real capture commit
    case locked           // the app is locked (feature-05); a lock badge
    case syncBusy         // CloudKit pushing (feature-12 stub; never set in v1)
    case updateAvailable  // an update is waiting (ui-10 stub; never set in v1)
    case noticeAdvisory   // ui-12: a suppressible info notice (e.g. an oversized image)
    case noticePermission // ui-12: an action-needed notice (capture failed / folder access lost)

    /// Precedence when several signals are true at once, highest first:
    /// locked beats everything (the user must see the lock even mid-capture),
    /// capturing beats the rest (it is the only real transient today). An action-needed
    /// notice sits above a passive sync; a passive advisory sits below sync but above the
    /// update sparkle. Pure -> the table test pins every combination.
    public static func resolve(
        paused: Bool,            // reserved: paused shows in the quick row, not the icon (v1)
        locked: Bool,
        capturing: Bool,
        syncBusy: Bool,
        updateAvailable: Bool,
        notice: NoticeSeverity? = nil
    ) -> MenuBarIconState {
        if locked { return .locked }
        if capturing { return .capturing }
        if notice == .permission { return .noticePermission }
        if syncBusy { return .syncBusy }
        if notice == .advisory { return .noticeAdvisory }
        if updateAvailable { return .updateAvailable }
        return .idle
    }

    /// The base SF Symbol plus an optional corner badge. The base is always the
    /// clipboard glyph; the badge is the state signal. Colors match the ux #1 mock
    /// (green pulse, gray lock, accent sync, indigo sparkle, amber/red notice). Pure.
    public var symbol: (base: String, badge: BadgeSpec?) {
        switch self {
        case .idle:             return ("doc.on.clipboard", nil)
        case .capturing:        return ("doc.on.clipboard.fill", BadgeSpec(symbol: "circle.fill", corner: .topTrailing, tint: .capturing))
        case .locked:           return ("doc.on.clipboard", BadgeSpec(symbol: "lock.fill", corner: .bottomTrailing, tint: .neutral))
        case .syncBusy:         return ("doc.on.clipboard", BadgeSpec(symbol: "arrow.triangle.2.circlepath", corner: .bottomTrailing, tint: .accent))
        case .updateAvailable:  return ("doc.on.clipboard", BadgeSpec(symbol: "sparkle", corner: .topTrailing, tint: .update))
        case .noticeAdvisory:   return ("doc.on.clipboard", BadgeSpec(symbol: "exclamationmark.circle.fill", corner: .topTrailing, tint: .advisory))
        case .noticePermission: return ("doc.on.clipboard", BadgeSpec(symbol: "exclamationmark.triangle.fill", corner: .topTrailing, tint: .permission))
        }
    }
}

/// A corner badge overlaid on the base glyph. Pure data; MenuBarController composes the
/// actual layered NSImage from it.
public struct BadgeSpec: Equatable, Sendable {
    public enum Corner: Equatable, Sendable { case topTrailing, bottomTrailing }
    public enum Tint: Equatable, Sendable { case capturing, neutral, accent, update, advisory, permission }
    public let symbol: String
    public let corner: Corner
    public let tint: Tint

    public init(symbol: String, corner: Corner, tint: Tint) {
        self.symbol = symbol
        self.corner = corner
        self.tint = tint
    }
}
