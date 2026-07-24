// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How loud a notice is and whether the user may silence it.
public enum NoticeSeverity: Sendable, Equatable {
    /// Informational. The user may mute the kind with "Don't show this again".
    case advisory
    /// Action-needed. Can NEVER be muted (the suppression guard in `NoticeCenter` enforces it):
    /// silencing it would quietly disable a feature the user turned on.
    case permission
}

/// The closed set of notice kinds. String-raw so a muted-kind set survives an app upgrade and
/// an unknown future raw value in an old blob decodes-and-ignores rather than crashing.
public enum NoticeKind: String, Codable, CaseIterable, Sendable {
    /// An image/screenshot was over the size cap and skipped (req-3). Advisory, suppressible.
    case oversizedImageSkipped
    /// A clipboard image/screenshot capture failed for a non-size reason (req-4). Action-needed.
    case clipboardCaptureFailed
    /// A watched screenshot folder can no longer be read (stale/denied bookmark). Action-needed.
    case watchedFolderAccessLost
    /// Per-app pasteboard access is still `.ask` (15.4+), so capture is deferred until granted (ui-15).
    case clipboardAccessNeeded
    /// The recording mask wants Screen Recording, but the preflight is denied (ui-15).
    case screenRecordingNeeded
    /// A security-relevant settings fallback fired on load (fix-17): a corrupt blob, or a
    /// corrupt field within it, degraded to its default. Advisory, suppressible -- unlike the
    /// permission kinds, muting "some settings were reset" doesn't hide a denied capability.
    case settingsReset
    /// A text-only clip whose every representation was over the inline-text cap and skipped
    /// (fix-19): the non-image twin of `oversizedImageSkipped`, kept separate so the wording
    /// never claims a text-only copy was a "Screenshot". Advisory, suppressible.
    case oversizedTextSkipped

    public var severity: NoticeSeverity {
        switch self {
        case .oversizedImageSkipped, .settingsReset, .oversizedTextSkipped: return .advisory
        case .clipboardCaptureFailed, .watchedFolderAccessLost,
             .clipboardAccessNeeded, .screenRecordingNeeded: return .permission
        }
    }

    /// Only advisory kinds can be muted. The one hard invariant of this subsystem.
    public var isSuppressible: Bool { severity == .advisory }
}

/// Why a capture failed, as a fixed content-free token. A `.captureFailed` notice never carries a
/// system error string (those can embed SQL + bound arguments, i.e. payload), only this cause.
/// The two cases need different copy and different remedies: `unreadable` is image-specific (the
/// "Disable capture" action helps), `storeWrite` is content-agnostic (disk full / crypto), so it
/// gets neutral wording and no image-only action.
public enum CaptureFailureReason: String, Codable, Sendable {
    case storeWrite
    case unreadable
}

/// Which not-yet-granted capability a permission notice is about (ui-15). A content-free tag: the
/// notice's `title`/`message` are computed from it, and it carries no folder id, bytes, or content.
public enum PermissionCapability: String, Codable, Sendable, Equatable {
    case clipboard
    case screenRecording
}

/// A user-facing notice. Carries METADATA ONLY, by construction: there is no clipboard-content
/// field, and `title`/`message` are computed from the metadata. A notice must never embed copied
/// text, an image, or a preview, and its strings must never be logged with content.
public struct UserNotice: Identifiable, Sendable, Equatable {
    public let kind: NoticeKind
    public let detail: Detail
    /// Coalesced occurrences (advisory). Permission notices stay at 1.
    public var count: Int

    public enum Detail: Sendable, Equatable {
        /// `limitBytes` is the cap that was exceeded, NOT the image's real size (which we don't
        /// carry to keep the path metadata-only). `sourceApp` is a display name when known.
        case oversizedImage(limitBytes: Int, sourceApp: String?)
        case captureFailed(reason: CaptureFailureReason, sourceApp: String?)
        case watchedFolderAccessLost(folderID: UUID, folderDisplayName: String)
        /// ui-15: a not-yet-granted capability. Metadata only: no id, no bytes, no content.
        case permissionNeeded(capability: PermissionCapability)
        /// fix-17: some settings fields fell back to their defaults on load. No associated data --
        /// the fallen-back field NAMES live only in `SettingsFallbackReport` and the one metadata-
        /// only log line the app writes alongside this notice, never in the notice payload itself.
        case settingsReset
        /// fix-19: the text-only nothing-fits case. Same metadata-only shape as `.oversizedImage`:
        /// `limitBytes` is the cap, never the real size; `sourceApp` is a display name when known.
        case oversizedText(limitBytes: Int, sourceApp: String?)
    }

    public init(kind: NoticeKind, detail: Detail, count: Int = 1) {
        self.kind = kind
        self.detail = detail
        self.count = count
    }

    public var severity: NoticeSeverity { kind.severity }

    /// The ordered affirmative buttons for this notice, as data, computed from kind + detail.
    /// `.later` (snooze) is appended to EVERY notice. The ✕ close (`.dismiss`) is NOT here: it is
    /// universal chrome the surface renders separately. Titles are metadata only (the folder
    /// display name, never content). This is the data that replaces NoticeActionButtons' per-kind
    /// switch; adding a NoticeKind needs only an entry here, no view edit (ui-18 just loops over it).
    public var actions: [NoticeActionDescriptor] {
        var list: [NoticeActionDescriptor]
        switch detail {
        case .oversizedImage:
            list = [
                .init(id: .raiseLimit, title: "Raise limit", role: .primary),
                .init(id: .disableCapture, title: "Disable capture", role: .standard),
                .init(id: .suppressAdvisory, title: "Don't show again", role: .destructive),
            ]
        case .captureFailed(let reason, _):
            switch reason {
            case .unreadable:
                // "Disable capture" is the only remedy for an unreadable image -> primary.
                list = [.init(id: .disableCapture, title: "Disable capture", role: .primary)]
            case .storeWrite:
                // A store-write failure (disk full / crypto) has no image-only remedy: Later + the
                // ✕ chrome are the only moves.
                list = []
            }
        case .watchedFolderAccessLost(_, let folderDisplayName):
            list = [
                .init(id: .grantFolderAccess, title: "Grant Access…", role: .primary),
                // The folder display name is interpolated from detail metadata, never content.
                .init(id: .stopWatchingFolder, title: "Stop watching \(folderDisplayName)", role: .standard),
                .init(id: .disableFolderWatching, title: "Turn off folder watching", role: .destructive),
            ]
        case .permissionNeeded(let capability):
            switch capability {
            case .clipboard:
                list = [
                    .init(id: .grantClipboardAccess, title: "Grant access…", role: .primary),
                    .init(id: .reviewPermissions, title: "Review permissions…", role: .standard),
                ]
            case .screenRecording:
                // Primary action triggers the in-process grant (CGRequestScreenCaptureAccess shows the
                // system prompt + registers the app), falling back to the System Settings deep-link if
                // the prompt can't grant. The action id stays `.openScreenRecordingSettings` (its
                // on-disk log token), but the behavior is now "grant, then settings" (see AppDelegate).
                list = [
                    .init(id: .openScreenRecordingSettings, title: "Grant access…", role: .primary),
                    .init(id: .reviewPermissions, title: "Review permissions…", role: .standard),
                ]
            }
        case .settingsReset:
            list = [.init(id: .suppressAdvisory, title: "Don't show again", role: .destructive)]
        case .oversizedText:
            // No "Disable capture" remedy here: unlike images, there is no text-capture toggle to
            // turn off, so raising the cap or muting the advisory are the only moves.
            list = [
                .init(id: .raiseLimit, title: "Raise limit", role: .primary),
                .init(id: .suppressAdvisory, title: "Don't show again", role: .destructive),
            ]
        }
        list.append(.init(id: .later, title: "Later", role: .cancel))
        return list
    }

    /// Stable dedupe identity: one advisory per kind, one permission per folder, one capture
    /// failure overall. `NoticeCenter` keys live notices on this.
    public var id: String {
        switch detail {
        case .watchedFolderAccessLost(let folderID, _):
            return Self.watchedFolderAccessLostID(folderID: folderID)
        default:
            return kind.rawValue
        }
    }

    /// The dedupe id a `watchedFolderAccessLost` notice carries, derived so the watcher's resolve
    /// call and the posted notice's `id` can't drift apart.
    public static func watchedFolderAccessLostID(folderID: UUID) -> String {
        "\(NoticeKind.watchedFolderAccessLost.rawValue):\(folderID.uuidString)"
    }

    public var title: String {
        switch detail {
        case .oversizedImage:
            return count > 1 ? "\(count) items not captured" : "Screenshot not saved"
        case .captureFailed(let reason, _):
            // A store-write failure can hit ANY clip (text included), so it must not claim
            // "Screenshot"; only the image-read failure is screenshot-specific.
            switch reason {
            case .unreadable: return "Screenshot not captured"
            case .storeWrite: return "Couldn't save to history"
            }
        case .watchedFolderAccessLost:
            return "Folder access needed"
        case .permissionNeeded(let capability):
            switch capability {
            case .clipboard:       return "Clipboard access needed"
            case .screenRecording: return "Recording mask needs permission"
            }
        case .settingsReset:
            return "Some settings were reset"
        case .oversizedText:
            return count > 1 ? "\(count) items not captured" : "Copy not saved"
        }
    }

    public var message: String {
        switch detail {
        case .oversizedImage(let limitBytes, let sourceApp):
            let limit = Self.formatBytes(limitBytes)
            let from = sourceApp.map { " from \($0)" } ?? ""
            return "An image\(from) was over the \(limit) capture limit and wasn't saved."
        case .captureFailed(let reason, _):
            switch reason {
            case .unreadable: return "CopyNest couldn't read the image data, so it wasn't saved."
            case .storeWrite: return "CopyNest couldn't save it to history, so it wasn't captured."
            }
        case .watchedFolderAccessLost(_, let folderDisplayName):
            return "CopyNest can't read \(folderDisplayName), so new screenshots there aren't captured."
        case .permissionNeeded(let capability):
            switch capability {
            case .clipboard:
                return "CopyNest reads your clipboard to save what you copy. macOS hasn't been told to allow that yet. Grant access to start capturing."
            case .screenRecording:
                return "CopyNest masks your history while your screen is recorded, which needs Screen Recording permission to detect a recording. The panel is hidden from capture either way."
            }
        case .settingsReset:
            return "CopyNest couldn't read part of your saved settings and reset those to safe defaults. Check Settings to confirm your preferences."
        case .oversizedText(let limitBytes, let sourceApp):
            let limit = Self.formatBytes(limitBytes)
            let from = sourceApp.map { " from \($0)" } ?? ""
            return "A copy\(from) was over the \(limit) capture limit and wasn't saved."
        }
    }

    // MARK: Convenience factories

    public static func oversizedImage(limitBytes: Int, sourceApp: String? = nil) -> UserNotice {
        UserNotice(kind: .oversizedImageSkipped, detail: .oversizedImage(limitBytes: limitBytes, sourceApp: sourceApp))
    }

    /// fix-19: the text-only nothing-fits advisory. Same metadata-only contract as `oversizedImage`.
    public static func oversizedText(limitBytes: Int, sourceApp: String? = nil) -> UserNotice {
        UserNotice(kind: .oversizedTextSkipped, detail: .oversizedText(limitBytes: limitBytes, sourceApp: sourceApp))
    }

    public static func captureFailed(reason: CaptureFailureReason, sourceApp: String? = nil) -> UserNotice {
        UserNotice(kind: .clipboardCaptureFailed, detail: .captureFailed(reason: reason, sourceApp: sourceApp))
    }

    /// True for the image-read failure (vs a content-agnostic store-write failure). Drives the
    /// image-specific "Disable capture" action; a store write offers no image-only remedy.
    public var isUnreadableImageFailure: Bool {
        if case .captureFailed(.unreadable, _) = detail { return true }
        return false
    }

    public static func watchedFolderAccessLost(folderID: UUID, folderDisplayName: String) -> UserNotice {
        UserNotice(kind: .watchedFolderAccessLost,
                   detail: .watchedFolderAccessLost(folderID: folderID, folderDisplayName: folderDisplayName))
    }

    public static func clipboardAccessNeeded() -> UserNotice {
        UserNotice(kind: .clipboardAccessNeeded, detail: .permissionNeeded(capability: .clipboard))
    }

    public static func screenRecordingNeeded() -> UserNotice {
        UserNotice(kind: .screenRecordingNeeded, detail: .permissionNeeded(capability: .screenRecording))
    }

    public static func settingsReset() -> UserNotice {
        UserNotice(kind: .settingsReset, detail: .settingsReset)
    }

    private static func formatBytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
