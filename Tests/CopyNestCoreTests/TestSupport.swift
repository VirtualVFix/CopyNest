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
#endif
