// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Combine

/// The live notice state the menu bar, popover, and panel banner observe. UI-free: it is an
/// `ObservableObject` (Combine only, no AppKit/SwiftUI), and all branching delegates to the pure
/// `NoticeDecision`. It reads `suppressedNotices` and `captureClipboardImages` through closures so
/// Core never imports the settings store, and emits log events through the `onLog` seam so it
/// never imports feature-16's log store.
///
/// Invariant (release blocker): a permission kind can never be muted. `suppress(_:)` guards on
/// `isSuppressible` before writing `suppressedNotices`; `snooze`, `dismiss`, and `resolve` never
/// write it. Silencing a permission notice would quietly disable a feature the user turned on.
@MainActor
public final class NoticeCenter: ObservableObject {
    /// The single live store: every active/snoozed/closed notice, ordered by first post, deduped
    /// by `notice.id`. Surfaces derive their slices from this through `NoticeDecision`.
    @Published public private(set) var entries: [NoticeEntry] = []

    /// feature-16 seam: fires on post and on every transition/action, metadata only. nil = nothing
    /// recorded. `NoticeCenter` never imports the log store; the closure takes a value type.
    public var onLog: ((NoticeLogEvent) -> Void)?

    private let settings: () -> AppSettings
    private let mutate: (@escaping (inout AppSettings) -> Void) -> Void

    public init(
        settings: @escaping () -> AppSettings,
        mutate: @escaping (@escaping (inout AppSettings) -> Void) -> Void
    ) {
        self.settings = settings
        self.mutate = mutate
    }

    // MARK: Slice accessors (delegate to NoticeDecision)

    /// Badge severity for the menu bar: Active entries only, permission outranks advisory, nil if
    /// no Active notice. THE badge-source change: a snoozed/closed notice is excluded.
    public var badgeSeverity: NoticeSeverity? { NoticeDecision.badge(for: entries) }

    /// The Active notice that drives the badge (permission-first), or nil.
    public var badgeNotice: UserNotice? { NoticeDecision.badgeNotice(for: entries) }

    /// Active ∪ Snoozed: the menu row + history banner slice.
    public var listed: [UserNotice] { NoticeDecision.listed(entries) }

    /// Active ∪ Snoozed ∪ Closed-this-session: the popover inbox slice (entries, so ui-18 can
    /// style snoozed/closed differently).
    public var inbox: [NoticeEntry] { NoticeDecision.inbox(entries) }

    /// The interim single "current notice" the banner/card shows until ui-18 renders the whole
    /// inbox: the precedence winner over the Listed slice. ui-18 supersedes this.
    public var primaryListedNotice: UserNotice? { NoticeDecision.badgeNotice(forListed: entries) }

    /// Whether a notice of `kind` is currently live (Active ∪ Snoozed ∪ Closed-this-session). The
    /// app uses this to gate a re-post and to know a permission notice is pending before resolving it.
    public func contains(kind: NoticeKind) -> Bool {
        entries.contains { $0.notice.kind == kind }
    }

    // MARK: Posting

    public func post(_ notice: UserNotice) {
        // Advisory suppression first: a muted advisory never becomes an entry and is not logged
        // (nothing fired). Permission kinds are never suppressible, so this is a no-op for them.
        guard NoticeDecision.shouldPresent(kind: notice.kind, suppressed: settings().suppressedNotices) else {
            return
        }
        if let idx = entries.firstIndex(where: { $0.id == notice.id }) {
            let wasInactive = entries[idx].state != .active
            // Advisory coalesces its count across the repeat (and across a re-arm); a permission
            // notice replaces in place (keeping the latest metadata).
            let merged: UserNotice
            if notice.kind == .oversizedImageSkipped {
                merged = UserNotice(kind: notice.kind, detail: notice.detail,
                                    count: entries[idx].notice.count + notice.count)
            } else {
                merged = notice
            }
            entries[idx].notice = merged
            entries[idx].state = .active                 // re-arm: snoozed/closed -> active
            emit(merged, wasInactive ? .reTriggered : .posted)
        } else {
            entries.append(NoticeEntry(notice: notice, state: .active))
            emit(notice, .posted)
        }
    }

    // MARK: Transitions

    /// "Later": stop the icon nagging, keep the notice in the menu and history. Sets the state to
    /// snoozed. Does NOT remove the entry, and does NOT write `suppressedNotices`.
    public func snooze(_ notice: UserNotice) {
        transition(notice.id, to: .snoozed, log: .snoozed)
    }

    /// The ✕ close: remove from the menu and history, keep in the popover inbox this session. Sets
    /// the state to closed. Does NOT remove the entry, and does NOT write `suppressedNotices`.
    public func dismiss(_ notice: UserNotice) {
        transition(notice.id, to: .closed, log: .closed)
    }

    /// "Don't show again": the advisory-only permanent mute. THE ONLY transition that writes
    /// `suppressedNotices`, and only for an `isSuppressible` kind (the release-blocker guard).
    /// Removes every live entry of that kind (a muted kind must not linger).
    public func suppress(_ kind: NoticeKind) {
        guard kind.isSuppressible else { return }   // permission kind -> no write, no log
        mutate { $0.suppressedNotices.insert(kind.rawValue) }
        removeAndLog(where: { $0.kind == kind }, as: .suppressed)
    }

    /// The condition cleared (folder readable again, grant succeeded, capture disabled): remove the
    /// entry from EVERY slice. It survives only in the log. Never writes `suppressedNotices`.
    public func resolve(_ notice: UserNotice) { resolvePermission(id: notice.id) }

    /// Clear a notice by id (e.g. the watcher reports a folder is readable again). The single
    /// implementation; `resolve(_:)` forwards here.
    public func resolvePermission(id: String) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        emit(entry.notice, .resolved)
    }

    private func transition(_ id: String, to state: NoticeLifecycleState, log: NoticeTransition) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].state = state
        emit(entries[idx].notice, log)
    }

    private func emit(_ notice: UserNotice, _ transition: NoticeTransition) {
        onLog?(NoticeLogEvent(notice: notice, transition: transition))
    }

    // MARK: Cross-cutting actions

    /// The req-3/req-4 "make it stop" path: turn off clipboard image capture and clear the notices
    /// that prompted it. After this the capture-disabled gate drops images before the size check,
    /// so no further oversize/failure notice fires.
    public func disableClipboardImageCapture() {
        mutate { $0.captureClipboardImages = false }
        removeResolveAndLog(where: { $0.kind == .oversizedImageSkipped || $0.kind == .clipboardCaptureFailed },
                            action: .disableCapture)
    }

    /// The folder-access notice's "Turn off folder watching": disable the whole screenshot
    /// folder-watch feature and clear every folder-access notice it raised. The watcher stops on
    /// the settings change, so no further access-lost notice fires.
    public func disableFolderWatching() {
        mutate { $0.screenshotAutoCaptureEnabled = false }
        removeResolveAndLog(where: { $0.kind == .watchedFolderAccessLost }, action: .disableFolderWatching)
    }

    /// A surface opened the popover focused on this notice (ui-18's click->popover gesture). Logs
    /// the open (`.opened`) and otherwise does NOTHING: no state change, no removal, so the notice
    /// stays Active, the badge stays lit, and it stays listed. Opening is not a dismissal, so a
    /// click can never silence a notice. This is the only emitter of the `.opened` transition.
    public func noteOpened(_ notice: UserNotice) {
        emit(notice, .opened)
    }

    /// Record a functional action dispatched from a surface (e.g. "Grant Access…", "Raise limit")
    /// that the app handles itself, so the log gets one entry per dispatched action without the
    /// app knowing the store. State-only: no entry change here.
    public func noteAction(_ action: NoticeAction, on notice: UserNotice) {
        emit(notice, .action(action))
    }

    private func removeAndLog(where predicate: (UserNotice) -> Bool, as transition: NoticeTransition) {
        let removed = entries.filter { predicate($0.notice) }
        entries.removeAll { predicate($0.notice) }
        removed.forEach { emit($0.notice, transition) }
    }

    /// A terminal disable IS a resolution: the user turned the feature off, so the condition that
    /// raised the notice is gone. Log the click (`.action`, the audit record) then a `.resolved` for
    /// each removed entry, the same trail the stop/grant paths leave, so the Logs thread pill reads
    /// Resolved instead of falling through to Active on a stray `.action`. The `.resolved` is emitted
    /// last per entry, so it is the newest row `LogsViewModel.pill(for:)` reads.
    private func removeResolveAndLog(where predicate: (UserNotice) -> Bool, action: NoticeAction) {
        let removed = entries.filter { predicate($0.notice) }
        entries.removeAll { predicate($0.notice) }
        for entry in removed {
            emit(entry.notice, .action(action))
            emit(entry.notice, .resolved)
        }
    }
}
