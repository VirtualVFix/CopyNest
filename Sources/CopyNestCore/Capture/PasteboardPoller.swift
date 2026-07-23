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
    /// fix-14: the `org.nspasteboard.source` value, if the copying app declared one. On
    /// `SystemPasteboardSnapshot` this is a live pasteboard value read -- call only on proceed
    /// paths, after the .deny/.ask gates (see `CaptureCoordinator.handle`).
    func declaredSource() -> String?
}

public extension PasteboardSnapshotting {
    /// Default: no per-app choice known, so proceed. Conformers with no access API (the test
    /// fakes, ScreenshotWatcher's synthesized snapshots) inherit this for free, a no-op delta,
    /// exactly the behavior below 15.4.
    var pasteboardAccess: PasteboardAccess { .unknown }

    /// Default: no declared source. Conformers that never set up the marker (most test fakes,
    /// ScreenshotWatcher's synthesized snapshots) inherit this for free.
    func declaredSource() -> String? { nil }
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

    public func declaredSource() -> String? {
        string(forType: PasteboardMarker.source.rawValue)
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
    /// fix-13 D5: count of in-flight self-writes (registered via `beginSelfWrite()`, closed by
    /// `endSelfWrite(_:)`). While > 0 the poll loop refuses to tick at all, closing the race
    /// where a tick lands between `PasteCoordinator`'s synchronous pasteboard write and the
    /// actor hop that registers its changeCount here.
    private var selfWritesInFlight = 0
    /// fix-15: while true the poll loop keeps running but never ticks, and never advances
    /// `lastChangeCount` -- so a clip copied during the pause is still unseen once resumed and
    /// gets dropped by the resume re-sync below, not captured retroactively.
    private var isPaused = false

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
        // fix-15: mirrors the init sync -- (re)starting the loop must ignore whatever already
        // sits on the pasteboard, so a stop()/start() restart (the pre-setPaused pause path)
        // never captures a clip that changed while the loop was down.
        lastChangeCount = snapshot.changeCount
        task = Task { [weak self] in
            await self?.run(tick: tick)
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// fix-15: pause/resume without stopping the loop. `AppDelegate.togglePause` used to drive
    /// pause via two unstructured Tasks (stop() then, on resume, start()); if the resume Task's
    /// start() won the actor race and ran before the pause Task's stop() landed, start() saw a
    /// live task and no-op'd, and the later stop() then killed the loop for good -- "pause can't
    /// be resumed". A single idempotent actor call has no stop/start ordering to lose: the loop
    /// keeps running throughout, `isPaused` just gates whether a tick fires, and resume re-syncs
    /// `lastChangeCount` before ticking resumes so a paused-era clip is never captured.
    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if !paused {
            lastChangeCount = snapshot.changeCount
        }
    }

    public func boost() {
        boostedUntil = Date().addingTimeInterval(settings.pollingBoostSeconds)
    }

    /// fix-13 D5: register intent to write the pasteboard ourselves, BEFORE the write happens.
    /// Pairs with `endSelfWrite(_:)`. A counter (not a Bool) so two interleaved pastes can't have
    /// the first confirm reopen the window the second is still inside.
    public func beginSelfWrite() {
        selfWritesInFlight += 1
    }

    /// Confirm a self-write: mark `count` (the changeCount our write produced) as CopyNest's own
    /// so the next poll advances past it without ticking, then close the in-flight window opened
    /// by `beginSelfWrite()`. Floored at zero so a bare call (no matching begin) is still valid.
    /// Registered before the synthesized ⌘V, so it wins the race with the poll timer in
    /// practice. Pruning happens in the poll loop, so a paste made while capture is paused
    /// leaves an entry until polling resumes — bounded by pastes-while-paused and cleared on the
    /// first resumed tick (everything `<= current` is dropped).
    public func endSelfWrite(_ count: Int) {
        skipChangeCounts.insert(count)
        if selfWritesInFlight > 0 { selfWritesInFlight -= 1 }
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
            // fix-13 D5: refuse to tick at all while a self-write is in flight (registered via
            // beginSelfWrite, not yet confirmed via endSelfWrite). lastChangeCount is not advanced
            // during the window, so the write's changeCount is evaluated fresh once the window
            // closes, on the SAME path (skipChangeCounts lookup) as any other self-write.
            if selfWritesInFlight > 0 { continue }
            // fix-15: paused -- don't tick, and don't advance lastChangeCount either, so a copy
            // made while paused stays "unseen" until setPaused(false) re-syncs the baseline.
            if isPaused { continue }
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
