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

    // fix-15 (resume backlog) SECURITY PIN: the pre-fix-15 pause path had `togglePause` stop the poll
    // task on pause and start a fresh one on resume, but `lastChangeCount` was only set in `init` and
    // inside the loop -- never when a new loop started. So the first tick after resume saw the
    // changeCount that advanced WHILE paused and captured the last thing copied during the pause,
    // which is exactly what the user paused to keep off the record (CLAUDE.md §6: pause is a user
    // consent boundary). Launch already avoids this by syncing `lastChangeCount` to the current
    // changeCount at init, so pre-launch content is ignored (PasteboardPoller.swift:90). Restarting
    // the poller must mirror that: re-sync the baseline before the first tick so the clip sitting on
    // the pasteboard at resume time is NOT captured; only the next genuine copy ticks.
    func testResumeDoesNotCaptureClipCopiedWhilePaused() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        // Run briefly, then pause: the pre-fix-15 togglePause cancelled the poll task via stop().
        await poller.start { _ in }
        await poller.stop()

        // While paused the user copies a secret -> the pasteboard changeCount advances.
        snapshot.set(10)

        let sawPausedClip = expectation(description: "ticked for the clip copied while paused (must not happen)")
        sawPausedClip.isInverted = true
        let sawNextCopy = expectation(description: "ticked for the next genuine copy after resume")

        // Resume: start a fresh loop, as the pre-fix-15 togglePause did on unpause.
        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawPausedClip.fulfill()
            case 11: sawNextCopy.fulfill()
            default: break
            }
        }

        await fulfillment(of: [sawPausedClip], timeout: 0.4)

        snapshot.set(11) // a genuine copy made after resume
        await fulfillment(of: [sawNextCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15: pins the `setPaused(_:)` seam itself (replaces AppDelegate's old stop/start Task
    // pair, which had a window where a resume start() could land before a pending pause stop(),
    // silently no-op, then be killed by the late stop() -- "pause can't be resumed"). The loop
    // keeps running throughout; setPaused(true) suspends ticking, setPaused(false) re-syncs the
    // baseline to the current changeCount before ticking resumes, exactly like start()/stop(). A
    // clip copied during the pause must never tick; the next real copy after resume must.
    func testResumeAfterPauseResumesCapturing() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawPausedClip = expectation(description: "ticked for the clip copied while paused (must not happen)")
        sawPausedClip.isInverted = true
        let sawNextCopy = expectation(description: "ticked for the next genuine copy after resume")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawPausedClip.fulfill()
            case 11: sawNextCopy.fulfill()
            default: break
            }
        }

        await poller.setPaused(true)
        snapshot.set(10) // copied while paused -- must never tick, even though the loop is alive
        try? await Task.sleep(nanoseconds: 100_000_000) // give the still-running loop a chance to (wrongly) tick

        await poller.setPaused(false) // resume: re-syncs the baseline before ticking resumes
        await fulfillment(of: [sawPausedClip], timeout: 0.4)

        snapshot.set(11) // a genuine copy made after resume
        await fulfillment(of: [sawNextCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15 idempotency: `setPaused(true)` twice is the same state as once (the loop is already
    // gated). The second call must not re-sync `lastChangeCount` (only resume does), so a clip
    // copied after either pause is still dropped on resume. AppDelegate.togglePause only flips a
    // Bool, but the seam must be idempotent regardless of how many times the state is asserted.
    func testDoublePauseThenResumeDropsPausedClip() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawPausedClip = expectation(description: "ticked for a clip copied while paused (must not happen)")
        sawPausedClip.isInverted = true
        let sawNextCopy = expectation(description: "ticked for the next genuine copy after resume")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawPausedClip.fulfill()
            case 11: sawNextCopy.fulfill()
            default: break
            }
        }

        await poller.setPaused(true)
        await poller.setPaused(true) // idempotent: still paused, still no re-sync
        snapshot.set(10)             // copied while paused -- must never tick
        try? await Task.sleep(nanoseconds: 100_000_000)

        await poller.setPaused(false) // resume re-syncs the baseline past the paused clip
        await fulfillment(of: [sawPausedClip], timeout: 0.4)

        snapshot.set(11)
        await fulfillment(of: [sawNextCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15 idempotency: `setPaused(false)` twice with no copy in between must stay capturing and
    // must still have dropped the paused-era clip. Each resume re-syncs `lastChangeCount` to the
    // current changeCount; with nothing copied between the two calls the second is a no-op re-sync,
    // so the loop keeps ticking normally afterwards.
    func testDoubleResumeStaysCapturingAndDropsPausedClip() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawPausedClip = expectation(description: "ticked for a clip copied while paused (must not happen)")
        sawPausedClip.isInverted = true
        let sawNextCopy = expectation(description: "ticked for the next genuine copy after resume")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawPausedClip.fulfill()
            case 11: sawNextCopy.fulfill()
            default: break
            }
        }

        await poller.setPaused(true)
        snapshot.set(10) // paused-era clip
        try? await Task.sleep(nanoseconds: 100_000_000)

        await poller.setPaused(false) // resume once (re-sync past the paused clip)
        await poller.setPaused(false) // resume again, no copy in between: idempotent no-op re-sync
        await fulfillment(of: [sawPausedClip], timeout: 0.4)

        snapshot.set(11)
        await fulfillment(of: [sawNextCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15: a pause -> resume -> pause sequence must leave the poller PAUSED (the final state
    // wins), and a clip copied during that final pause must not tick. The intermediate resume must
    // not "stick" the loop unpaused. Then a real resume drops the final paused clip and captures
    // the next genuine copy.
    func testPauseResumePauseKeepsFinalPauseAndDropsThatClip() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawPausedClip = expectation(description: "ticked for the clip copied during the final pause (must not happen)")
        sawPausedClip.isInverted = true
        let sawNextCopy = expectation(description: "ticked for the next genuine copy after the real resume")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawPausedClip.fulfill()
            case 11: sawNextCopy.fulfill()
            default: break
            }
        }

        await poller.setPaused(true)
        await poller.setPaused(false)
        await poller.setPaused(true) // final state: paused

        snapshot.set(10) // copied during the final pause -- must never tick
        try? await Task.sleep(nanoseconds: 100_000_000)
        await fulfillment(of: [sawPausedClip], timeout: 0.4)

        await poller.setPaused(false) // now really resume: re-sync drops the paused clip
        snapshot.set(11)
        await fulfillment(of: [sawNextCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15: after a pause with one clip copied during it, resume, then MULTIPLE genuine copies.
    // The paused-era clip (10) must never tick, and each post-resume copy (11, 12, 13) must tick
    // exactly once -- the resume re-sync of `lastChangeCount` must not interact with the loop's own
    // per-tick `lastChangeCount` advance to double-tick or skip a copy. Each expectation defaults to
    // one fulfillment with over-fulfill assertion on, so a double-tick of any value fails the test.
    func testMultiplePostResumeCopiesEachTickExactlyOnce() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawPausedClip = expectation(description: "ticked for the clip copied while paused (must not happen)")
        sawPausedClip.isInverted = true
        let sawEleven = expectation(description: "ticked once for the first post-resume copy")
        let sawTwelve = expectation(description: "ticked once for the second post-resume copy")
        let sawThirteen = expectation(description: "ticked once for the third post-resume copy")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawPausedClip.fulfill()
            case 11: sawEleven.fulfill()
            case 12: sawTwelve.fulfill()
            case 13: sawThirteen.fulfill()
            default: break
            }
        }

        await poller.setPaused(true)
        snapshot.set(10) // paused-era clip
        try? await Task.sleep(nanoseconds: 100_000_000)
        await poller.setPaused(false) // resume: re-sync past 10

        // Await each copy before making the next so the loop observes each changeCount once (the
        // fake exposes only the latest value; setting too fast would let the loop skip an int).
        snapshot.set(11)
        await fulfillment(of: [sawEleven], timeout: 1.0)
        snapshot.set(12)
        await fulfillment(of: [sawTwelve], timeout: 1.0)
        snapshot.set(13)
        await fulfillment(of: [sawThirteen], timeout: 1.0)

        // The paused clip must never have ticked across all of that.
        await fulfillment(of: [sawPausedClip], timeout: 0.1)

        await poller.stop()
    }

    // fix-15 x fix-13 D5: a self-write registered ACROSS a pause/resume boundary must still be
    // skipped, and the next real copy must not be swallowed. `beginSelfWrite` lands while paused;
    // resume re-syncs the baseline to the CURRENT count (before the write), so the self-write's
    // later changeCount is not masked by the re-sync and must be dropped via the in-flight gate +
    // `skipChangeCounts` path -- exactly as it would with no pause. The subsequent genuine copy ticks.
    func testSelfWriteAcrossPauseResumeStillSkippedNextCopyKept() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawSelfWrite = expectation(description: "ticked for our own re-place across the boundary (must not happen)")
        sawSelfWrite.isInverted = true
        let sawRealCopy = expectation(description: "ticked for the genuine copy after the self-write closed")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawSelfWrite.fulfill()
            case 11: sawRealCopy.fulfill()
            default: break
            }
        }

        await poller.setPaused(true)
        await poller.beginSelfWrite()  // intent registered while paused
        await poller.setPaused(false)  // resume re-syncs lastChangeCount to 1 (write hasn't landed)

        snapshot.set(10)               // our paste write lands, still in flight (endSelfWrite pending)
        try? await Task.sleep(nanoseconds: 60_000_000) // loop is awake but the in-flight gate blocks 10
        await poller.endSelfWrite(10)  // confirm: 10 is marked as CopyNest's own write
        try? await Task.sleep(nanoseconds: 60_000_000) // loop advances past 10 via the skip path

        snapshot.set(11)               // a genuine external copy after the window closed
        await fulfillment(of: [sawSelfWrite, sawRealCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15: `stop()` cancels the loop for shutdown -- a copy after stop() must not tick.
    func testStoppedPollerDoesNotTick() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawTick = expectation(description: "ticked after stop() (must not happen)")
        sawTick.isInverted = true

        await poller.start { _ in sawTick.fulfill() }
        await poller.stop()

        snapshot.set(10) // a copy after the loop was stopped
        await fulfillment(of: [sawTick], timeout: 0.4)
    }

    // fix-15: a plain stop() then start() (no pause involved) must resume capturing -- stop() must
    // not wedge a later start(). start() re-syncs the baseline, so a copy after the restart ticks.
    func testStopThenStartResumesCapturing() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        await poller.start { _ in }
        await poller.stop()

        let sawCopy = expectation(description: "ticked for a copy after the poller restarted")
        await poller.start { snap in
            if snap.changeCount == 5 { sawCopy.fulfill() }
        }

        snapshot.set(5)
        await fulfillment(of: [sawCopy], timeout: 1.0)

        await poller.stop()
    }

    // fix-15: stop() while PAUSED does not wedge a later start(). stop() leaves `isPaused` set (it
    // only cancels the task), so a restart is born still-paused -- which is the SECURE default: a
    // clip copied during that window is treated as paused-era and dropped when `setPaused(false)`
    // re-syncs the baseline. The poller is never permanently stuck: setPaused(false) cleanly
    // resumes ticking and the next genuine copy is captured.
    func testStopWhilePausedThenStartStaysPausedUntilResume() async {
        let snapshot = MutableSnapshot(changeCount: 1)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        await poller.start { _ in }
        await poller.setPaused(true)
        await poller.stop() // stop while paused: isPaused stays true

        let sawBornPaused = expectation(description: "ticked while the restarted loop is still paused (must not happen)")
        sawBornPaused.isInverted = true
        let sawAfterResume = expectation(description: "ticked for the genuine copy after setPaused(false)")

        await poller.start { snap in
            switch snap.changeCount {
            case 10: sawBornPaused.fulfill()
            case 11: sawAfterResume.fulfill()
            default: break
            }
        }

        snapshot.set(10) // copied while the restarted loop is still paused -- must not tick
        await fulfillment(of: [sawBornPaused], timeout: 0.4)

        await poller.setPaused(false) // resume: re-sync drops the paused clip, ticking resumes
        snapshot.set(11)
        await fulfillment(of: [sawAfterResume], timeout: 1.0)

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
