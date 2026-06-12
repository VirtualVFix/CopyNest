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
