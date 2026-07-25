// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import Foundation
import Combine
import CopyNestCore

/// The four-state lifecycle pill for a notice thread, derived from the newest recorded transition
/// for that notice id. `.resolved` is log-only (a resolved notice is removed from the live center),
/// which is exactly why the pill reads the log, not any live state.
public enum NoticeLogPill: Equatable { case active, snoozed, closed, resolved }

/// One rendered row in the newest-first Timeline. An `.app` row is one line; a `.notice` row is an
/// interactive thread of one notice's transitions grouped by `noticeID`.
public enum LogTimelineItem: Identifiable, Equatable {
    case app(LogEntry)
    case notice(NoticeThread)

    public var id: String {
        switch self {
        case .app(let entry):  return "app:" + entry.id.uuidString
        case .notice(let thread): return "notice:" + thread.id
        }
    }
}

/// All of one notice's transitions, grouped by `noticeID` (feature-16's stable per-notice column),
/// newest-first. Pure data the view renders (see the field comments). Metadata only: every field is
/// a `LogEntry` value or `UserNotice` metadata, never content.
public struct NoticeThread: Identifiable, Equatable {
    public let id: String                  // the noticeID this thread groups on
    public let kind: NoticeKind
    public let entries: [LogEntry]         // this thread's rows, newest-first
    public let headline: String            // the newest posted/re-triggered message, else newest row
    public let pill: NoticeLogPill         // newest transition -> Active/Snoozed/Closed/Resolved
    public let used: [NoticeAction: Date]  // action -> time of its newest use
    public let liveNotice: UserNotice?     // matched live entry (real detail/UUID), or nil
    public let displayNotice: UserNotice   // live if matched, else reconstructed from kind (actions+icon)
    public let newestTimestamp: Date       // newest row's time, for ordering in the timeline
}

@MainActor
public final class LogsViewModel: ObservableObject {
    /// The loaded feed (newest-first, already floored at the build level by the store).
    @Published public private(set) var entries: [LogEntry] = []
    @Published public private(set) var isLoading = false

    /// Client-side filters. `levelFilter` nil = All; it can never drop below the build floor because
    /// nothing below the floor was ever written (feature-16 floors at the INSERT).
    @Published public var levelFilter: LogLevel?
    @Published public var sourceFilter: LogSource?
    @Published public var searchText: String = ""

    private let store: LogReading
    private let live: () -> [NoticeEntry]
    private let onNoticeAction: (NoticeAction, UserNotice) -> Void
    public let policy: LogRetentionPolicy
    /// Injected clock, the codebase's determinism convention (mirrors HistoryPanelViewModel.now).
    /// Reserved for any time-relative rendering; timestamps themselves ride on the loaded entries.
    let now: () -> Date

    /// In-flight load. Internal, not private, so tests `await loadTask?.value` instead of sleeping.
    var loadTask: Task<Void, Never>?

    public init(store: LogReading,
                live: @escaping () -> [NoticeEntry] = { [] },
                onNoticeAction: @escaping (NoticeAction, UserNotice) -> Void = { _, _ in },
                policy: LogRetentionPolicy = .current,
                now: @escaping () -> Date = Date.init) {
        self.store = store
        self.live = live
        self.onNoticeAction = onNoticeAction
        self.policy = policy
        self.now = now
    }

    public func onAppear() { load() }

    func load() { scheduleReload() }

    /// Schedule a reload off the current event loop. Both the isLoading flip and the fetch must land
    /// AFTER the table finishes its event: load()/clear()/dispatch() all fire from inside a List row or
    /// button action (the NSTableView delegate), so a synchronous `isLoading = true` swaps the content
    /// mid-event -> "reentrant operation in NSTableView delegate". `before` runs between the flag flip
    /// and the fetch (clear() empties the store there). loadTask is assigned synchronously, so
    /// callers/tests can still `await loadTask?.value`.
    private func scheduleReload(before: @escaping () async -> Void = {}) {
        loadTask = Task { [weak self] in
            self?.isLoading = true
            await before()
            await self?.fetch()
        }
    }

    private func fetch() async {
        let rows = await store.recent(limit: policy.maxEntries, source: nil, minLevel: nil)
        guard !Task.isCancelled else { return }
        entries = rows
        isLoading = false
    }

    /// The filtered + grouped feed the view renders, newest-first.
    public var timeline: [LogTimelineItem] {
        Self.buildTimeline(
            from: Self.filter(entries, level: levelFilter, source: sourceFilter, search: searchText),
            live: live()
        )
    }

    /// Whether the Debug level segment/badge is offered. DEBUG-only: a RELEASE build floored at .info
    /// has no .debug rows and no Debug segment.
    public var showsDebugLevel: Bool { policy.minLevel == .debug }

    public var buildChipText: String { Self.buildChipText(for: policy) }
    public var retentionText: String { Self.retentionText(for: policy) }

    /// Clear all (no undo): empty the store, then reload to the now-empty feed.
    public func clear() {
        scheduleReload { [weak self] in await self?.store.clear() }
    }

    /// Export... the metadata-only JSON. The store builds it; the view writes it to the chosen URL.
    public func exportData() async -> Data { await store.export() }

    /// Dispatch a still-live notice's action from the Logs, then reload so the thread reflects the
    /// new transition (the button flips to its used state, the pill updates). Acts on the LIVE
    /// notice (real detail/UUID), never a reconstructed historical one.
    public func dispatch(_ action: NoticeAction, on liveNotice: UserNotice) {
        onNoticeAction(action, liveNotice)
        scheduleReload()
    }

    /// The per-action overlay the Logs feed `NoticeActionButtons.actionState`: a used action is
    /// disabled with its past-tense label + time; a live Active/Snoozed thread's unused action
    /// dispatches; anything else (resolved/closed, or no live notice) no longer applies. The
    /// `.enabled` branch is the only one that dispatches, and it is gated on a live notice, so a
    /// reconstructed historical notice can never be acted on (CLAUDE.md §6 dispatch invariant).
    public func state(for action: NoticeAction, in thread: NoticeThread) -> NoticeActionState {
        if let at = thread.used[action] {
            return .used(label: noticeActionPastTenseLabel(for: action), at: at)
        }
        if thread.liveNotice != nil, thread.pill == .active || thread.pill == .snoozed {
            return .enabled
        }
        return .notApplicable
    }

    // MARK: - Pure helpers (unit-tested without a store or a view)

    /// Client-side over one load: the dataset is bounded (<= policy.maxEntries metadata rows), so
    /// three composable filters with zero async latency per keystroke beat a re-query storm and keep
    /// grouping stable. The level test only narrows UP; nothing below the build floor was ever
    /// written, so it can't surface a sub-floor row.
    static func filter(_ entries: [LogEntry], level: LogLevel?, source: LogSource?, search: String) -> [LogEntry] {
        entries.filter { e in
            (level == nil || e.level >= level!) &&
            (source == nil || e.source == source) &&
            (search.isEmpty
                || e.message.localizedCaseInsensitiveContains(search)
                || e.category.localizedCaseInsensitiveContains(search))
        }
    }

    /// Build the newest-first Timeline: app rows pass through one-for-one; `.notice` rows for one
    /// notice identity collapse into a single thread positioned at the notice's newest row. Threads
    /// group by `LogEntry.noticeID` (feature-16's stable per-notice column), never by parsing the
    /// message, so two folders with the same display name still thread apart.
    static func buildTimeline(from entries: [LogEntry], live: [NoticeEntry]) -> [LogTimelineItem] {
        let ordered = entries.sorted { isOlder($1, $0) }   // newest first
        var items: [LogTimelineItem] = []
        var seen: Set<String> = []
        for entry in ordered {
            switch entry.source {
            case .app:
                items.append(.app(entry))
            case .notice:
                let key = threadKey(for: entry)
                guard seen.insert(key).inserted else { continue }
                let rows = ordered.filter { $0.source == .notice && threadKey(for: $0) == key }
                items.append(.notice(makeThread(key: key, entries: rows, live: live)))
            }
        }
        return items
    }

    /// The grouping key: the notice's stable id. Every notice row carries one; the id-fallback is
    /// defensive (a malformed row threads as its own singleton rather than merging unrelated rows).
    static func threadKey(for entry: LogEntry) -> String {
        entry.noticeID ?? entry.id.uuidString
    }

    /// Assemble one thread from its (newest-first) rows + the live snapshot. `displayNotice` is the
    /// matched LIVE notice when present (real detail for dispatch), else a kind-only reconstruction
    /// used purely for the button list + icon of a historical thread (whose buttons never dispatch).
    static func makeThread(key: String, entries: [LogEntry], live: [NoticeEntry]) -> NoticeThread {
        let kind = entries.compactMap(\.kind).first ?? .oversizedImageSkipped
        let liveNotice = live.first { $0.id == key }?.notice
        return NoticeThread(
            id: key,
            kind: kind,
            entries: entries,
            headline: headline(for: entries),
            pill: pill(for: entries),
            used: used(in: entries),
            liveNotice: liveNotice,
            displayNotice: liveNotice ?? reconstruct(kind: kind),
            newestTimestamp: entries.first?.timestamp ?? .distantPast
        )
    }

    /// The newest "this happened" line (a posted/re-triggered row), falling back to the newest
    /// surviving row if a search hid the posted one. Always the exact metadata string the store
    /// wrote, so no reconstruction can introduce a wrong figure.
    static func headline(for entries: [LogEntry]) -> String {
        entries.first(where: isPostedRow)?.message ?? entries.first?.message ?? ""
    }

    /// The message prefixes `LogStore.logMessage` writes for the non-posted transitions. The pill +
    /// used derivations key off these (feature-16 stores the message, not a transition token), so a
    /// store wording change breaks the unit tests rather than silently mis-classifying.
    private static let transitionPrefixes = [
        "Snoozed notice:", "Closed notice:", "Resolved notice:", "Muted notice", "Opened notice:",
    ]

    private static func isPostedRow(_ entry: LogEntry) -> Bool {
        entry.action == nil && !transitionPrefixes.contains(where: entry.message.hasPrefix)
    }

    /// The lifecycle pill = the newest transition. A functional action that leaves the notice live
    /// reads Active; the removing actions (grant/stop/disable) are followed by a `.resolved` row that
    /// becomes the newest and flips the pill.
    static func pill(for entries: [LogEntry]) -> NoticeLogPill {
        guard let newest = newestEntry(entries) else { return .active }
        if let action = newest.action {
            switch action {
            case .later:   return .snoozed
            case .dismiss: return .closed
            default:       return .active
            }
        }
        let message = newest.message
        if message.hasPrefix("Snoozed notice:") { return .snoozed }
        if message.hasPrefix("Closed notice:") { return .closed }
        if message.hasPrefix("Resolved notice:") { return .resolved }
        if message.hasPrefix("Muted notice") { return .resolved }
        return .active   // posted / re-triggered / opened
    }

    /// Each action the thread records, mapped to the time of its newest use. The non-action
    /// transitions map to their action equivalent (snooze -> .later, close -> .dismiss,
    /// mute -> .suppressAdvisory) so the button the user pressed reads disabled with its time.
    static func used(in entries: [LogEntry]) -> [NoticeAction: Date] {
        var result: [NoticeAction: Date] = [:]
        for entry in entries {
            guard let action = usedAction(for: entry) else { continue }
            if let existing = result[action], existing >= entry.timestamp { continue }
            result[action] = entry.timestamp
        }
        return result
    }

    private static func usedAction(for entry: LogEntry) -> NoticeAction? {
        if let action = entry.action { return action }
        if entry.message.hasPrefix("Snoozed notice:") { return .later }
        if entry.message.hasPrefix("Closed notice:") { return .dismiss }
        if entry.message.hasPrefix("Muted notice") { return .suppressAdvisory }
        return nil
    }

    private static func newestEntry(_ entries: [LogEntry]) -> LogEntry? {
        entries.max(by: isOlder)
    }

    /// Older-first compare: timestamp asc, then rowid (insertion order) asc when both entries carry
    /// one (a DB fetch), else id.uuidString asc as the fallback for in-memory-only entries (fix-07).
    /// Deterministic within any single batch (all-fetched or all-nil rowids); a mixed 3+ set can be
    /// intransitive, but production batches always come from one fetch. Shared by `buildTimeline`'s
    /// newest-first sort (which reverses the args to flip the direction) and `newestEntry`'s max lookup.
    private static func isOlder(_ lhs: LogEntry, _ rhs: LogEntry) -> Bool {
        guard lhs.timestamp == rhs.timestamp else { return lhs.timestamp < rhs.timestamp }
        if let l = lhs.rowid, let r = rhs.rowid, l != r { return l < r }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// A kind-only notice for a historical thread (no live match), used ONLY for its action list +
    /// icon. The row's message line uses the stored metadata string, and every button on a
    /// historical thread is `.notApplicable`, so the synthesized folder UUID is never dispatched.
    private static func reconstruct(kind: NoticeKind) -> UserNotice {
        switch kind {
        case .oversizedImageSkipped:  return .oversizedImage(limitBytes: 0)
        case .clipboardCaptureFailed: return .captureFailed(reason: .unreadable)
        case .watchedFolderAccessLost:
            return .watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "this folder")
        case .clipboardAccessNeeded:  return .clipboardAccessNeeded()
        case .screenRecordingNeeded:  return .screenRecordingNeeded()
        case .settingsReset:          return .settingsReset()
        case .oversizedTextSkipped:   return .oversizedText(limitBytes: 0)
        case .decryptFailure:         return .decryptFailure(count: 1)
        case .secureEnclaveFallback:  return .secureEnclaveFallback()
        }
    }

    static func buildChipText(for policy: LogRetentionPolicy) -> String {
        policy.minLevel == .debug ? "DEBUG" : "RELEASE"
    }

    static func retentionText(for policy: LogRetentionPolicy) -> String {
        let count = grouped(policy.maxEntries)
        let days = Int(policy.maxAge / 86_400)
        let levels = policy.minLevel == .debug ? "all levels" : "\(policy.minLevel.rawValue.capitalized) and up"
        return "Keeping last \(count) entries · \(days) days · \(levels)"
    }

    /// Thousands grouping with a comma, locale-independent so the footer string is deterministic
    /// (2_000 -> "2,000", 500 -> "500"). maxEntries is always positive.
    private static func grouped(_ n: Int) -> String {
        let digits = Array(String(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return out
    }
}
#endif
