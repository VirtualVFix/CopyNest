// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
@testable import CopyNestCore

/// The poller must not tick for a changeCount CopyNest itself produced (its own paste
/// re-place), otherwise the pasted clip is re-captured as a duplicate top row. A real
/// copy right after must still tick.
final class PasteboardPollerTests: XCTestCase {
    private func fastSettings() -> AppSettings {
        var s = AppSettings.default
        s.pollingIdleHz = 200 // 5 ms poll interval so the test doesn't wait on the 1 Hz idle rate
        return s
    }

    func testSkippedChangeCountDoesNotTickButNextChangeDoes() async {
        let snapshot = MutableSnapshot(changeCount: 0)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawSkipped = expectation(description: "ticked for the skipped self-write (must not happen)")
        sawSkipped.isInverted = true
        let sawReal = expectation(description: "ticked for the following real change")

        await poller.endSelfWrite(5)
        await poller.start { snap in
            switch snap.changeCount {
            case 5: sawSkipped.fulfill()
            case 6: sawReal.fulfill()
            default: break
            }
        }

        snapshot.set(5) // our own paste write
        await fulfillment(of: [sawSkipped], timeout: 0.4)

        snapshot.set(6) // a genuine copy
        await fulfillment(of: [sawReal], timeout: 1.0)

        await poller.stop()
    }

    // fix-13 D5 SECURITY PIN: the self-write race. `endSelfWrite` alone (the old `skipChangeCount`)
    // registers AFTER the write; a tick that lands in the actor-hop gap between the synchronous
    // pasteboard write and that registration re-captures our own re-place. `beginSelfWrite()` must
    // make the poll loop refuse to tick AT ALL while a self-write is in flight, closing the gap
    // pre-registration instead of only cleaning up post-registration. This models the write
    // landing (changeCount bumps to 5) BEFORE `endSelfWrite` runs -- the exact actor-hop gap D5
    // closes -- and asserts no tick for 5 either during the window or once it's later confirmed;
    // only a genuine change afterward (6) ticks.
    func testNoTickWhileSelfWriteInFlight() async {
        let snapshot = MutableSnapshot(changeCount: 0)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawFive = expectation(description: "ticked for 5, the in-flight self-write (must not happen)")
        sawFive.isInverted = true
        let sawSix = expectation(description: "ticked for 6, the following genuine change")

        await poller.beginSelfWrite()
        await poller.start { snap in
            switch snap.changeCount {
            case 5: sawFive.fulfill()
            case 6: sawSix.fulfill()
            default: break
            }
        }

        // The write lands while the loop is awake but `endSelfWrite` has not run yet (no
        // matching skipChangeCounts entry exists): the in-flight counter alone must block the tick.
        snapshot.set(5)
        await fulfillment(of: [sawFive], timeout: 0.4)

        // Confirm: closes the in-flight window and marks 5 as CopyNest's own write.
        await poller.endSelfWrite(5)

        snapshot.set(6) // a genuine copy after the self-write window closed
        await fulfillment(of: [sawSix], timeout: 1.0)

        await poller.stop()
    }

    // fix-13 D5.3: `selfWritesInFlight` is a COUNTER, not a Bool -- two overlapping self-writes (two
    // pastes racing) must keep the poll loop from ticking until BOTH close. After only the first
    // `endSelfWrite`, a new changeCount that is NOT yet registered as a self-write must still be
    // suppressed, because one write is still in flight. A Bool would reopen the window after the
    // first close and re-capture the second paste's re-place.
    func testNestedSelfWritesBlockTicksUntilAllClosed() async {
        let snapshot = MutableSnapshot(changeCount: 0)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawFive = expectation(description: "ticked for 5, the first in-flight self-write (must not happen)")
        sawFive.isInverted = true
        let sawSix = expectation(description: "ticked for 6 while one self-write is still in flight (must not happen)")
        sawSix.isInverted = true
        let sawSeven = expectation(description: "ticked for 7 after both self-writes closed")

        await poller.beginSelfWrite()
        await poller.beginSelfWrite()
        await poller.start { snap in
            switch snap.changeCount {
            case 5: sawFive.fulfill()
            case 6: sawSix.fulfill()
            case 7: sawSeven.fulfill()
            default: break
            }
        }

        snapshot.set(5)              // first write lands; counter == 2 blocks
        await poller.endSelfWrite(5) // counter 2 -> 1: one write still in flight
        // 6 is NOT registered as a self-write (endSelfWrite(6) comes later); only the counter == 1
        // can suppress it here, so this window is the discriminator between a counter and a Bool.
        snapshot.set(6)
        await fulfillment(of: [sawFive, sawSix], timeout: 0.4)

        await poller.endSelfWrite(6) // counter 1 -> 0: the window finally closes
        snapshot.set(7)              // a genuine copy after both closed
        await fulfillment(of: [sawSeven], timeout: 1.0)

        await poller.stop()
    }

    // fix-13 D5.1: `endSelfWrite` floors the counter at zero, so a bare confirm with no matching
    // `beginSelfWrite` (the existing poller test relies on that being valid) cannot drive it
    // negative. If it could, a later single `beginSelfWrite` would land at 0 and fail to block --
    // reopening the very race D5 closes. This pins that a subsequent lone begin still suppresses.
    func testBareEndSelfWriteDoesNotUnderflowSoLaterBeginStillBlocks() async {
        let snapshot = MutableSnapshot(changeCount: 0)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawFour = expectation(description: "ticked for 4, the in-flight self-write (must not happen)")
        sawFour.isInverted = true
        let sawFive = expectation(description: "ticked for 5, a genuine change after the window closed")

        await poller.endSelfWrite(3)  // bare confirm, no begin: counter must stay floored at 0, not go to -1
        await poller.beginSelfWrite() // a single begin: counter must reach 1 and block
        await poller.start { snap in
            switch snap.changeCount {
            case 4: sawFour.fulfill()
            case 5: sawFive.fulfill()
            default: break
            }
        }

        snapshot.set(4)               // our write, in flight: suppressed only if the counter is 1 (not 0)
        await fulfillment(of: [sawFour], timeout: 0.4)

        await poller.endSelfWrite(4)
        snapshot.set(5)
        await fulfillment(of: [sawFive], timeout: 1.0)

        await poller.stop()
    }

    // fix-13 D5.5: a genuine EXTERNAL copy that lands WHILE our self-write is in flight must NOT be
    // lost. The in-flight window suppresses ticks without advancing `lastChangeCount`, and the
    // confirm registers only OUR write's count. So once the window closes, the external copy's
    // (higher) changeCount is still unseen and ticks on the next poll: our re-place (5) is skipped,
    // the real copy (6) is captured, nothing is dropped.
    func testExternalCopyDuringSelfWriteWindowIsNotLost() async {
        let snapshot = MutableSnapshot(changeCount: 0)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawFive = expectation(description: "ticked for 5, our own re-place (must not happen)")
        sawFive.isInverted = true
        let sawSix = expectation(description: "ticked for 6, the external copy that raced our paste")

        await poller.beginSelfWrite()
        await poller.start { snap in
            switch snap.changeCount {
            case 5: sawFive.fulfill()
            case 6: sawSix.fulfill()
            default: break
            }
        }

        snapshot.set(5)              // our paste write lands (in flight)
        snapshot.set(6)              // a real external copy lands before we confirm
        await poller.endSelfWrite(5) // we confirm only OUR write's changeCount (5)

        await fulfillment(of: [sawFive, sawSix], timeout: 1.0)

        await poller.stop()
    }
}

/// Test snapshot with a thread-safe, settable changeCount (the poller reads it off its own
/// task while the test writes it).
private final class MutableSnapshot: PasteboardSnapshotting, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount: Int

    init(changeCount: Int) { self._changeCount = changeCount }

    func set(_ value: Int) {
        lock.lock(); defer { lock.unlock() }
        _changeCount = value
    }

    var changeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _changeCount
    }

    func types() -> [String] { [] }
    func data(forType type: String) -> Data? { nil }
    func string(forType type: String) -> String? { nil }
}
#endif
