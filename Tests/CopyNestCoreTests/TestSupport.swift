// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import Foundation
@testable import CopyNestCore

/// Thread-safe recorder for the `@Sendable` `onSkip` callback. Tests can't mutate
/// a captured `var` from inside that closure under Swift 6 strict concurrency, so
/// they record reasons here and read them back after `await` completes.
final class SkipRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CaptureCoordinator.SkipReason] = []

    func record(_ reason: CaptureCoordinator.SkipReason) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(reason)
    }

    var reasons: [CaptureCoordinator.SkipReason] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var last: CaptureCoordinator.SkipReason? { reasons.last }
}

/// Thread-safe recorder for the `@Sendable` `onFailure` callback, same shape as `SkipRecorder`.
final class FailureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CaptureCoordinator.CaptureFailure] = []

    func record(_ failure: CaptureCoordinator.CaptureFailure) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(failure)
    }

    var failures: [CaptureCoordinator.CaptureFailure] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var last: CaptureCoordinator.CaptureFailure? { failures.last }
}

/// Thread-safe counter for the `@Sendable` `CaptureCoordinator.onCapture` callback (a
/// committed capture: fresh insert or dedup-bump). Same box pattern as `SkipRecorder`.
final class CaptureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func record() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }

    var commits: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// Thread-safe recorder for the `@Sendable` `ScreenshotWatcher.onNotice` callback.
final class NoticeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UserNotice] = []

    func record(_ notice: UserNotice) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(notice)
    }

    var notices: [UserNotice] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var last: UserNotice? { notices.last }
}

/// Thread-safe recorder for the `@Sendable` `ScreenshotWatcher.onResolveNotice` callback: the
/// folder ids whose access-lost notice the watcher cleared (readable again / dropped / stopped).
final class FolderIDRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID] = []

    func record(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(id)
    }

    var ids: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// A byte buffer that begins with the PNG magic header, used wherever a capture/OCR test
/// needs image bytes the pipeline accepts as a PNG without a real encoder. The tail is
/// deterministic filler so identical `byteCount`s produce identical bytes (the dedupe
/// tests rely on that).
func makeFakePNG(byteCount: Int = 4096) -> Data {
    var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    bytes.append(contentsOf: (0..<(byteCount - bytes.count)).map { UInt8($0 % 251) })
    return Data(bytes)
}
#endif
