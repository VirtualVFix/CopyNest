// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The presentation state of a LIVE notice. Resolved is deliberately NOT here: resolving removes
/// the entry entirely (it survives only in the log), so a live entry is always one of these.
public enum NoticeLifecycleState: Sendable, Equatable {
    case active     // just posted or just re-triggered: the badge flags it; listed; in the inbox
    case snoozed    // "Later": no badge; STILL listed (menu + history); in the inbox
    case closed     // ✕: no badge; NOT listed; STILL in the inbox this session
}

/// A live notice plus its presentation state. `NoticeCenter` stores one ordered array of these,
/// deduped by `notice.id`. Equatable + Sendable so the slices publish cleanly and `NoticeDecision`
/// stays pure.
public struct NoticeEntry: Sendable, Equatable, Identifiable {
    public var notice: UserNotice
    public var state: NoticeLifecycleState
    public var id: String { notice.id }

    public init(notice: UserNotice, state: NoticeLifecycleState = .active) {
        self.notice = notice
        self.state = state
    }
}

/// What just happened to a notice: the `onLog` / feature-16 vocabulary. `posted` is a first
/// appearance; `reTriggered` is a re-post that re-armed a snoozed/closed entry back to active;
/// `action` carries the dispatched functional action token.
public enum NoticeTransition: Sendable, Equatable {
    case posted
    case reTriggered
    case opened          // click -> popover (ui-18 wires the click; no state change)
    case snoozed
    case closed          // ✕
    case suppressed
    case resolved
    case action(NoticeAction)
}

/// One metadata-only log event emitted by `NoticeCenter.onLog`. It carries a `UserNotice` (which
/// is metadata only BY CONSTRUCTION: there is no content field) plus the transition. feature-16
/// maps it to a log entry. It NEVER carries clipboard content.
public struct NoticeLogEvent: Sendable, Equatable {
    public let notice: UserNotice
    public let transition: NoticeTransition

    public init(notice: UserNotice, transition: NoticeTransition) {
        self.notice = notice
        self.transition = transition
    }
}
