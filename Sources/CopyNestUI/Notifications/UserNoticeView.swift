// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// A user choice on a notice. One handler (wired in AppDelegate to the NoticeCenter) serves both
/// the menu-bar popover card and the panel banner, so the two surfaces stay in lockstep.
public enum NoticeAction: Sendable {
    case raiseLimit          // open Settings ▸ Capture to raise the image size cap
    case disableCapture      // turn off clipboard image/screenshot capture (req-3 / req-4)
    case suppressAdvisory    // "Don't show this again" (advisory only)
    case dismiss             // hide this presentation (Got it / Later / ✕)
    case grantFolderAccess   // re-grant a watched folder
    case stopWatchingFolder  // remove this one watched folder
    case disableFolderWatching // turn off the whole screenshot folder-watch feature
}

extension UserNotice {
    /// SF Symbol + accent for a notice, shared by the card and the banner. A notice carries
    /// metadata only, so these depend on `kind`, never on content.
    var iconName: String {
        switch kind {
        case .oversizedImageSkipped: return "exclamationmark.triangle.fill"
        case .clipboardCaptureFailed: return "xmark.octagon.fill"
        case .watchedFolderAccessLost: return "folder.badge.questionmark"
        }
    }

    var accent: Color {
        severity == .permission ? .red : .orange
    }
}

/// The affirmative action buttons for a notice (shared by the popover card and the panel
/// banner). The trailing ✕ on each surface is the universal dismiss / Later, so it isn't
/// repeated here. Advisory gets mute + raise-the-cap + disable; an image-read failure gets
/// disable (never a mute, it's action-needed); a store-write failure is content-agnostic so
/// it gets dismiss-only; a folder loss gets stop + grant.
struct NoticeActionButtons: View {
    let notice: UserNotice
    let onAction: (NoticeAction) -> Void

    var body: some View {
        switch notice.kind {
        case .oversizedImageSkipped:
            Button("Don't show again") { onAction(.suppressAdvisory) }
            Button("Raise limit") { onAction(.raiseLimit) }
            Button("Disable capture") { onAction(.disableCapture) }
        case .clipboardCaptureFailed:
            // "Disable capture" only helps the image-read failure. A store-write failure
            // (disk full / crypto) is content-agnostic, so it gets dismiss-only (the ✕).
            if notice.isUnreadableImageFailure {
                Button("Disable capture") { onAction(.disableCapture) }
            }
        case .watchedFolderAccessLost:
            // Recovery first: "Grant Access…" is the fix the notice asks for. "Stop watching" drops
            // just this folder; "Turn off folder watching" (last, most destructive) disables the
            // whole feature so the prompt stops for good (only otherwise reachable via
            // Settings ▸ Capture).
            Button("Grant Access…") { onAction(.grantFolderAccess) }
            Button("Stop watching") { onAction(.stopWatchingFolder) }
            Button("Turn off folder watching") { onAction(.disableFolderWatching) }
        }
    }
}

/// The trailing dismiss control shared by both surfaces. For an advisory it acknowledges
/// (hide, no mute); for a permission notice it is "Later" (re-posts next launch).
private struct NoticeDismissButton: View {
    let onAction: (NoticeAction) -> Void
    var body: some View {
        Button { onAction(.dismiss) } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
    }
}

/// The popover card form, anchored under the menu-bar icon. Metadata only: title + message +
/// actions, no clipboard content (so it needs no screen-capture exclusion).
public struct UserNoticeView: View {
    let notice: UserNotice
    let onAction: (NoticeAction) -> Void

    public init(notice: UserNotice, onAction: @escaping (NoticeAction) -> Void) {
        self.notice = notice
        self.onAction = onAction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: notice.iconName).foregroundStyle(notice.accent)
                Text(notice.title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                NoticeDismissButton(onAction: onAction)
            }
            Text(notice.message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                NoticeActionButtons(notice: notice, onAction: onAction)
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The slim panel form, sitting above the row list (same slot shape as MaskedRecordingBanner).
struct NoticeBanner: View {
    let notice: UserNotice
    let onAction: (NoticeAction) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.iconName).foregroundStyle(notice.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(notice.accent)
                Text(notice.message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                NoticeActionButtons(notice: notice, onAction: onAction)
            }
            .controlSize(.small)
            NoticeDismissButton(onAction: onAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(notice.accent.opacity(0.08))
    }
}
#endif
