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
    func data(forType type: String) -> Data?
    func string(forType type: String) -> String?
}

public final class SystemPasteboardSnapshot: PasteboardSnapshotting, @unchecked Sendable {
    public init() {}

    public var changeCount: Int {
        NSPasteboard.general.changeCount
    }

    public func types() -> [String] {
        (NSPasteboard.general.types ?? []).map(\.rawValue)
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
                await tick(snapshot)
            }
        }
    }
}
#endif
