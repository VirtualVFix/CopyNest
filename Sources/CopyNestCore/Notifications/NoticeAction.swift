// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A user choice on a notice, dispatched by `AppDelegate.handleNoticeAction`. This is THE stable
/// dispatch contract: a surface emits a case, the app maps it to a `NoticeCenter` transition or a
/// folder/settings action. It lives in Core (not the UI) so `UserNotice.actions` can be computed
/// here; the UI references it via `import CopyNestCore`. `Hashable` so it can serve as a
/// `NoticeActionDescriptor`'s `Identifiable` id.
public enum NoticeAction: Sendable, Hashable {
    case raiseLimit            // open Settings ▸ Capture to raise the image size cap
    case disableCapture        // turn off clipboard image/screenshot capture (req-3 / req-4)
    case suppressAdvisory      // "Don't show again" (advisory only -> suppress)
    case later                 // "Later" -> snooze (badge clears, notice stays listed)
    case dismiss               // the ✕ close -> dismiss (removed from listed, kept in the inbox)
    case grantFolderAccess     // re-grant a watched folder
    case stopWatchingFolder    // remove this one watched folder
    case disableFolderWatching // turn off the whole screenshot folder-watch feature
    case reviewPermissions          // open Settings ▸ Permissions (ui-13 deep-link)
    case grantClipboardAccess       // one user-initiated read so the 15.4+ pasteboard prompt appears
    case openScreenRecordingSettings // open the Screen Recording System Settings pane directly
}

public extension NoticeAction {
    /// Stable string token for the app_log `action` column and the JSON export. NOT the same as
    /// adding a rawValue (that would change the enum's shape): a hand-written map keeps the on-disk
    /// token stable even if a case is renamed. New cases MUST get a token here (the round-trip test
    /// over every case fails otherwise).
    var logToken: String {
        switch self {
        case .raiseLimit: return "raiseLimit"
        case .disableCapture: return "disableCapture"
        case .suppressAdvisory: return "suppressAdvisory"
        case .later: return "later"
        case .dismiss: return "dismiss"
        case .grantFolderAccess: return "grantFolderAccess"
        case .stopWatchingFolder: return "stopWatchingFolder"
        case .disableFolderWatching: return "disableFolderWatching"
        case .reviewPermissions: return "reviewPermissions"
        case .grantClipboardAccess: return "grantClipboardAccess"
        case .openScreenRecordingSettings: return "openScreenRecordingSettings"
        }
    }

    init?(logToken: String) {
        switch logToken {
        case "raiseLimit": self = .raiseLimit
        case "disableCapture": self = .disableCapture
        case "suppressAdvisory": self = .suppressAdvisory
        case "later": self = .later
        case "dismiss": self = .dismiss
        case "grantFolderAccess": self = .grantFolderAccess
        case "stopWatchingFolder": self = .stopWatchingFolder
        case "disableFolderWatching": self = .disableFolderWatching
        case "reviewPermissions": self = .reviewPermissions
        case "grantClipboardAccess": self = .grantClipboardAccess
        case "openScreenRecordingSettings": self = .openScreenRecordingSettings
        default: return nil
        }
    }
}

/// How a surface should style an action button. Pure data: the UI (ui-18) maps each role to a
/// SwiftUI button style. No styling lives in Core.
public enum NoticeActionRole: Sendable, Equatable {
    case primary       // the recommended/affirmative action (default-button styling)
    case standard      // a normal secondary action
    case destructive   // heavier, visually distinct ("Don't show again", "Turn off watching")
    case cancel        // de-emphasized ("Later")
}

/// One action button declared as data: the dispatch id, a metadata-only title, and a style role.
/// It NEVER holds a closure, so Core keeps not importing AppKit; the id is what the surface
/// dispatches back through `handleNoticeAction`.
public struct NoticeActionDescriptor: Sendable, Identifiable, Equatable {
    public let id: NoticeAction        // both the SwiftUI identity and the dispatch token
    public let title: String           // built from kind + detail metadata only
    public let role: NoticeActionRole

    public init(id: NoticeAction, title: String, role: NoticeActionRole) {
        self.id = id
        self.title = title
        self.role = role
    }
}
