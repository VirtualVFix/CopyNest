// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Combine

/// The live notice state the menu bar, popover, and panel banner observe. UI-free: it is an
/// `ObservableObject` (Combine only, no AppKit/SwiftUI), and all branching delegates to the pure
/// `NoticeDecision`. It reads `suppressedNotices` and `captureClipboardImages` through closures
/// so Core never imports the settings store.
///
/// Invariant: a permission kind can never be muted. `suppress(_:)` guards on `isSuppressible`
/// before writing `suppressedNotices`; violating it is a release blocker (silencing a permission
/// notice would quietly disable a feature the user turned on).
@MainActor
public final class NoticeCenter: ObservableObject {
    /// The single coalesced advisory (oversize), or nil. Auto-clears on read/dismiss.
    @Published public private(set) var advisory: UserNotice?

    /// All live permission/action-needed notices, deduped by id (one per folder, one
    /// capture-failure). Published so observers see every add/remove.
    @Published public private(set) var permissionNotices: [UserNotice] = []

    /// The permission notice to surface (most recent), or nil. Derived, so it can never drift
    /// from `permissionNotices`.
    public var permission: UserNotice? { permissionNotices.last }

    private let settings: () -> AppSettings
    private let mutate: (@escaping (inout AppSettings) -> Void) -> Void

    public init(
        settings: @escaping () -> AppSettings,
        mutate: @escaping (@escaping (inout AppSettings) -> Void) -> Void
    ) {
        self.settings = settings
        self.mutate = mutate
    }

    /// The badge severity for the menu bar (permission outranks advisory; nil if none).
    public var badgeSeverity: NoticeSeverity? {
        NoticeDecision.badge(for: liveNotices)
    }

    private var liveNotices: [UserNotice] {
        (advisory.map { [$0] } ?? []) + permissionNotices
    }

    // MARK: Posting

    public func post(_ notice: UserNotice) {
        switch notice.severity {
        case .advisory:
            postAdvisory(notice)
        case .permission:
            postPermission(notice)
        }
    }

    private func postAdvisory(_ notice: UserNotice) {
        guard NoticeDecision.shouldPresent(kind: notice.kind, suppressed: settings().suppressedNotices) else {
            return  // muted by the user
        }
        // Coalesce repeats of the same kind into one notice that counts ("N items not captured").
        if let existing = advisory, existing.kind == notice.kind {
            advisory = UserNotice(kind: existing.kind, detail: existing.detail, count: existing.count + 1)
        } else {
            advisory = notice
        }
    }

    private func postPermission(_ notice: UserNotice) {
        // Dedupe by id: one per folder, one capture-failure. A repeat replaces (keeps) the entry.
        permissionNotices.removeAll { $0.id == notice.id }
        permissionNotices.append(notice)
    }

    // MARK: Advisory dismissal / suppression

    /// Hide the current advisory without muting the kind (the "Got it" / auto-clear-on-view path).
    /// It returns on the next trigger unless the kind is also suppressed.
    public func acknowledgeAdvisory() {
        advisory = nil
    }

    /// Mute a suppressible kind ("Don't show this again"). Guarded: a permission kind can never
    /// enter `suppressedNotices`.
    public func suppress(_ kind: NoticeKind) {
        guard kind.isSuppressible else { return }
        mutate { $0.suppressedNotices.insert(kind.rawValue) }
        if advisory?.kind == kind { advisory = nil }
    }

    // MARK: Permission dismissal / resolution

    /// "Later": hide the current presentation. The trigger (e.g. the watcher's startup access
    /// check) re-posts it next launch. Removing it here clears the badge until then.
    public func dismiss(_ notice: UserNotice) {
        if notice.severity == .advisory {
            if advisory?.id == notice.id { advisory = nil }
            return
        }
        permissionNotices.removeAll { $0.id == notice.id }
    }

    /// Dismiss whatever the UI is showing: permission-first (Later), else acknowledge the
    /// advisory. Keeps the "which notice is on screen" rule out of the surfaces' action handlers.
    public func dismissCurrent() {
        if let permission {
            dismiss(permission)
        } else {
            acknowledgeAdvisory()
        }
    }

    /// "Grant" / "Stop watching" succeeded, or access was restored: clear the notice for good.
    /// A thin convenience over `resolvePermission(id:)` for callers that hold the live notice.
    public func resolve(_ notice: UserNotice) {
        resolvePermission(id: notice.id)
    }

    /// Clear a permission notice by id (e.g. the watcher reports a folder is readable again). The
    /// single implementation; `resolve(_:)` forwards here.
    public func resolvePermission(id: String) {
        permissionNotices.removeAll { $0.id == id }
    }

    // MARK: Cross-cutting actions

    /// The req-3/req-4 "make it stop" path: turn off clipboard image capture and clear the
    /// notices that prompted it. After this the capture-disabled gate drops images before the
    /// size check, so no further oversize/failure notice fires.
    public func disableClipboardImageCapture() {
        mutate { $0.captureClipboardImages = false }
        if advisory?.kind == .oversizedImageSkipped { advisory = nil }
        permissionNotices.removeAll { $0.kind == .clipboardCaptureFailed }
    }

    /// The folder-access notice's "Turn off folder watching": disable the whole screenshot
    /// folder-watch feature and clear every folder-access notice it raised. The watcher stops on
    /// the settings change, so no further access-lost notice fires; this is the "make the prompt
    /// stop for good" path, distinct from "Stop watching" (which drops just one folder).
    public func disableFolderWatching() {
        mutate { $0.screenshotAutoCaptureEnabled = false }
        permissionNotices.removeAll { $0.kind == .watchedFolderAccessLost }
    }
}
