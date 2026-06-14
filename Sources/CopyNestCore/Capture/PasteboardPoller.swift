// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import Foundation

public protocol PasteboardSnapshotting: Sendable {
    var changeCount: Int { get }
    func types() -> [String]
    /// The user's per-app read choice, reflected from `NSPasteboard.accessBehavior` (15.4+),
    /// `.unknown` below. Synchronous, read-only, no byte read, no alert. CopyNest never writes it.
    var pasteboardAccess: PasteboardAccess { get }
    func data(forType type: String) -> Data?
    func string(forType type: String) -> String?
}

public extension PasteboardSnapshotting {
    /// Default: no per-app choice known, so proceed. Conformers with no access API (the test
    /// fakes, ScreenshotWatcher's synthesized snapshots) inherit this for free, a no-op delta,
    /// exactly the behavior below 15.4.
    var pasteboardAccess: PasteboardAccess { .unknown }
}

public final class SystemPasteboardSnapshot: PasteboardSnapshotting, @unchecked Sendable {
    public init() {}

    public var changeCount: Int {
        NSPasteboard.general.changeCount
    }

    public func types() -> [String] {
        (NSPasteboard.general.types ?? []).map(\.rawValue)
    }

    /// The single OS-touching edge for the access reflection (mirrors how
    /// `ScreenRecordingDetector.detect()` is the only place touching `CGWindowList`). A
    /// synchronous property read on 15.4+: no byte read, no alert. CopyNest never sets it.
    public var pasteboardAccess: PasteboardAccess {
        if #available(macOS 15.4, *) {
            return PasteboardAccess(NSPasteboard.general.accessBehavior)
        } else {
            return .unknown
        }
    }

    public func data(forType type: String) -> Data? {
        NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(type))
    }

    public func string(forType type: String) -> String? {
        NSPasteboard.general.string(forType: NSPasteboard.PasteboardType(type))
    }
}

public actor PasteboardPoller {
    public typealias Tick = @Sendable (PasteboardSnapshotting) async -> Void

    private let snapshot: PasteboardSnapshotting
    private var settings: AppSettings
    private var lastChangeCount: Int
    private var task: Task<Void, Never>?
    private var boostedUntil: Date?
    /// changeCounts produced by CopyNest's own paste write, to advance past without ticking
    /// so we never re-capture what we just re-placed. Pruned as the count moves past them.
    private var skipChangeCounts: Set<Int> = []

    public init(snapshot: PasteboardSnapshotting = SystemPasteboardSnapshot(), settings: AppSettings = .default) {
        self.snapshot = snapshot
        self.settings = settings
        self.lastChangeCount = snapshot.changeCount
    }

    public func updateSettings(_ settings: AppSettings) {
        self.settings = settings
    }

    public func start(tick: @escaping Tick) {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.run(tick: tick)
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    public func boost() {
        boostedUntil = Date().addingTimeInterval(settings.pollingBoostSeconds)
    }

    /// Mark a changeCount as CopyNest's own paste write so the next poll advances past it
    /// without ticking. Registered before the synthesized ⌘V, so it wins the race with the
    /// poll timer in practice. Pruning happens in the poll loop, so a paste made while
    /// capture is paused leaves an entry until polling resumes — bounded by pastes-while-
    /// paused and cleared on the first resumed tick (everything `<= current` is dropped).
    public func skipChangeCount(_ count: Int) {
        skipChangeCounts.insert(count)
    }

    private func currentHz() -> Double {
        if let until = boostedUntil, until > Date() {
            return settings.pollingBoostHz
        }
        boostedUntil = nil
        return settings.pollingIdleHz
    }

    private func run(tick: @escaping Tick) async {
        while !Task.isCancelled {
            let interval = 1.0 / currentHz()
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            let current = snapshot.changeCount
            if current != lastChangeCount {
                lastChangeCount = current
                let selfWrite = skipChangeCounts.remove(current) != nil
                // changeCount is monotonic; drop any markers we've now moved past so the set
                // can't grow when a self-write is overtaken by a real copy before the poll.
                // Guarded because the set is empty on the overwhelming majority of ticks.
                if !skipChangeCounts.isEmpty {
                    skipChangeCounts = skipChangeCounts.filter { $0 > current }
                }
                if selfWrite { continue }
                await tick(snapshot)
            }
        }
    }
}
#endif
