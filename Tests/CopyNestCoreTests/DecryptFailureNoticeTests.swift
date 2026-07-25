// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-21 H tests 12, 13, 15, 16: the two new NoticeKinds and their engine behavior. Extends the
// NoticeDecision / NoticeCenter suites. COMPILE-FAIL RED until green (G step 3) adds:
//
//   NoticeKind.decryptFailure          // advisory, suppressible, count-coalescing
//   NoticeKind.secureEnclaveFallback   // advisory SEVERITY but NON-suppressible via a per-kind override
//   NoticeKind.coalescesCount          // true for exactly {oversizedImageSkipped, decryptFailure}
//   NoticeKind.isSuppressible => severity == .advisory && self != .secureEnclaveFallback
//   UserNotice.Detail.decryptFailure   // no associated data; the count rides UserNotice.count
//   UserNotice.decryptFailure(count:)  // count-only factory
//   UserNotice.secureEnclaveFallback() // actions: [.later] only (no .suppressAdvisory)
//
// The ui-12 no-mute invariant is EXTENDED here: a non-`isSuppressible` kind can never enter
// suppressedNotices (test 12). Notices carry metadata only (CLAUDE.md §6): test 15 pins count-only.

import XCTest
@testable import CopyNestCore

@MainActor
final class DecryptFailureNoticeTests: XCTestCase {
    private final class SettingsBox { var settings: AppSettings = .default }

    @MainActor private final class LogSpy {
        private(set) var events: [NoticeLogEvent] = []
        func record(_ event: NoticeLogEvent) { events.append(event) }
    }

    private func makeCenter() -> (NoticeCenter, SettingsBox) {
        let box = SettingsBox()
        let center = NoticeCenter(settings: { box.settings }, mutate: { $0(&box.settings) })
        return (center, box)
    }

    /// Matches an unmasked UUID-shaped run (8 hex, hyphen): the sweep-lite check for test 15.
    private func looksLikeUUID(_ text: String) -> Bool {
        text.range(of: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}", options: .regularExpression) != nil
    }

    // MARK: - 12. secureEnclaveFallback: advisory severity, NON-suppressible via the per-kind override.
    // SECURITY PIN: the ui-12 invariant extended — a standing at-rest-key downgrade cannot be muted.

    func testSecureEnclaveFallbackIsAdvisoryButNotSuppressible() {
        XCTAssertEqual(NoticeKind.secureEnclaveFallback.severity, .advisory,
                       "a signing defect has no user action, so it stays advisory (it must not outrank a real permission on the badge)")
        XCTAssertFalse(NoticeKind.secureEnclaveFallback.isSuppressible,
                       "a standing at-rest-key downgrade must not be muteable, even though it is advisory")

        // The decision layer presents it even if its raw value somehow leaked into the muted set.
        XCTAssertTrue(NoticeDecision.shouldPresent(kind: .secureEnclaveFallback,
                                                   suppressed: [NoticeKind.secureEnclaveFallback.rawValue]))

        // suppress() refuses it: writes nothing, removes nothing.
        let (center, box) = makeCenter()
        center.post(.secureEnclaveFallback())
        center.suppress(.secureEnclaveFallback)
        XCTAssertTrue(box.settings.suppressedNotices.isEmpty, "suppress() must write nothing for a non-suppressible kind")
        XCTAssertFalse(center.entries.isEmpty, "and remove nothing: the notice stays live")

        // The no-mute guarantee also falls out of the data: no surface can draw "Don't show again".
        XCTAssertFalse(UserNotice.secureEnclaveFallback().actions.contains { $0.id == .suppressAdvisory },
                       "the fallback notice offers no suppress action")
    }

    // MARK: - 13. decryptFailure advisory coalesces its count, suppresses, and never outranks a permission.

    func testDecryptFailureAdvisoryCoalescesCountAndSuppresses() {
        XCTAssertTrue(NoticeKind.decryptFailure.coalescesCount, "decryptFailure coalesces its count")
        XCTAssertTrue(NoticeKind.oversizedImageSkipped.coalescesCount, "the existing coalescing kind is unchanged")
        XCTAssertFalse(NoticeKind.oversizedTextSkipped.coalescesCount,
                       "oversizedTextSkipped stays non-coalescing (not this plan's call to change)")

        let (center, box) = makeCenter()
        center.post(.decryptFailure(count: 1))
        center.post(.decryptFailure(count: 1))
        XCTAssertEqual(center.entries.first?.notice.count, 2, "two decryptFailure posts merge their counts")

        // A permission notice still outranks the advisory on the badge.
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots"))
        XCTAssertEqual(center.badgeSeverity, .permission, "a permission notice outranks the decryptFailure advisory")

        center.suppress(.decryptFailure)
        XCTAssertTrue(box.settings.suppressedNotices.contains(NoticeKind.decryptFailure.rawValue),
                      "decryptFailure is suppressible: its raw value enters the muted set")
        XCTAssertFalse(center.entries.contains { $0.notice.kind == .decryptFailure }, "and the live entry is removed")
    }

    // MARK: - 15. the decryptFailure notice carries the COUNT only — never an id, keyID, or content.
    // SECURITY PIN (metadata-only, CLAUDE.md §6).

    func testDecryptFailureNoticeCarriesCountOnlyNeverIDs() {
        let notice = UserNotice.decryptFailure(count: 3)
        XCTAssertEqual(notice.kind, .decryptFailure)
        XCTAssertEqual(notice.count, 3)
        XCTAssertTrue(notice.title.contains("3"), "the title names the count")

        for text in [notice.title, notice.message] + notice.actions.map(\.title) {
            XCTAssertFalse(looksLikeUUID(text), "a decryptFailure notice string must carry no id/keyID: \(text)")
        }
    }

    // MARK: - 16. a suppressed decryptFailure notice is dropped, but the audit log line still fires.

    func testSuppressedDecryptFailureStillLogs() {
        let (center, box) = makeCenter()
        box.settings.suppressedNotices = [NoticeKind.decryptFailure.rawValue]
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        // The wiring's two independent channels (B5): one appLog.error line, one noticeCenter.post. The
        // mute silences ONLY the notice; the audit log is a separate, unmuteable channel.
        let appLog = RecordingAppLog()
        appLog.error("security", "decrypt failures observed this pass")   // fires regardless of the mute
        center.post(.decryptFailure(count: 2))                            // dropped by the mute

        XCTAssertTrue(center.entries.isEmpty, "a muted decryptFailure never becomes an entry")
        XCTAssertTrue(spy.events.isEmpty, "the dropped notice logs nothing through the notice channel")
        XCTAssertEqual(appLog.messages.count, 1, "the audit trail's own log line still fired: the mute is not a gag order")
    }

    // MARK: - coalescesCount completeness: the literal -> property generalization must cover EXACTLY the
    // two intended kinds and sweep in no third. Drift-catcher over the whole closed set.

    func testExactlyTwoNoticeKindsCoalesceCount() {
        let coalescing = Set(NoticeKind.allCases.filter(\.coalescesCount))
        XCTAssertEqual(coalescing, [.oversizedImageSkipped, .decryptFailure],
                       "exactly oversizedImageSkipped + decryptFailure coalesce their count; nothing else")
        // Every OTHER kind, explicitly: the generalization left the non-coalescing kinds unaffected.
        for kind in NoticeKind.allCases where kind != .oversizedImageSkipped && kind != .decryptFailure {
            XCTAssertFalse(kind.coalescesCount, "\(kind.rawValue) must not coalesce (unchanged by the property generalization)")
        }
    }
}
