// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

/// feature-17: the head/tail substrings a partial-identification mask style reveals for one
/// secret. Both nil for `.hideAll`, for a style whose guard fails, or when the row carries no
/// stored fragment on that side; never both non-nil unless the style is `.showEnds`. The real
/// character count is NOT carried here (revision 2026-07-05): it lives in the `char_count`
/// column and is threaded separately, since fragments are now stored row metadata, not a
/// decrypt result.
public struct MaskFragments: Equatable, Sendable {
    public let head: String?
    public let tail: String?

    public init(head: String?, tail: String?) {
        self.head = head
        self.tail = tail
    }
}

/// feature-17 revision (2026-07-05): fragments as stored metadata. `storedFragments` is the
/// CAPTURE-time write policy (what `mask_head`/`mask_tail` hold on disk); `renderFragments` is
/// the DISPLAY-time derive (what a given style shows from those stored columns). Both are pure
/// and stateless: the plaintext only ever touches `storedFragments`, at capture, when it is
/// already in hand; nothing here decrypts. Widths are the user's exact examples (tail 3, head 4,
/// ends 4+4, `docs/prompts/prompts.md` items 6-9).
public enum SecretMaskPolicy {
    /// `showHead`'s visible width, and the stored head width (the superset serves every style).
    static let headWidth = 4
    /// The STORED tail width: wide enough to serve `showEnds` (4) and to let `showTail` slice its
    /// narrower 3-char suffix out of it, so a later style switch is retroactive with no backfill.
    static let storedTailWidth = 4
    /// `showTail`'s RENDERED width: the last 3 characters of the stored tail.
    static let tailRenderWidth = 3

    /// The combined short-secret guard: fragments render only when at least 4 characters stay
    /// masked (`n - v >= 4`) AND no more than half the secret becomes visible (`v <= n / 2`,
    /// integer division), where `v` is the TOTAL visible width across both sides. Checked on the
    /// combined width (never per-side) so a stored pair can never leave fewer than 4 characters
    /// masked or show more than half, even for the styles that only use one side.
    static func combinedGuardPasses(count n: Int, headWidth: Int, tailWidth: Int) -> Bool {
        let v = headWidth + tailWidth
        return n - v >= 4 && v <= n / 2
    }

    /// CAPTURE-time write policy: what to store in `mask_head`/`mask_tail` for one secret-shaped
    /// clip, given the ACTIVE style. `text` is the full plaintext, already in hand at capture;
    /// never logged, never cached beyond this call. Returns nil for "write NULL/NULL".
    ///
    /// Shape (b), guarded superset, corrected to the COMBINED guard (not each side
    /// independently): when the superset (head4 + tail4) itself passes the combined guard
    /// (n >= 16), store it regardless of which specific partial style is active -- this makes a
    /// later style switch retroactive for the common long-token case with no backfill decrypt.
    /// Below that (n < 16), the superset would breach the guard, so storage narrows to exactly
    /// the ACTIVE style's own guard-legal render width: `showHead` needs n >= 8 (head4 alone),
    /// `showTail` needs n >= 7 (tail3, not tail4: showTail never renders more than 3), `showEnds`
    /// has no narrower fallback (its width IS the superset, already tried above).
    public static func storedFragments(text: String, style: SecretMaskStyle) -> MaskFragments? {
        guard style != .hideAll else { return nil }
        let n = text.count
        if combinedGuardPasses(count: n, headWidth: headWidth, tailWidth: storedTailWidth) {
            return MaskFragments(head: String(text.prefix(headWidth)), tail: String(text.suffix(storedTailWidth)))
        }
        switch style {
        case .hideAll:
            return nil // unreachable (guarded above)
        case .showHead:
            guard combinedGuardPasses(count: n, headWidth: headWidth, tailWidth: 0) else { return nil }
            return MaskFragments(head: String(text.prefix(headWidth)), tail: nil)
        case .showTail:
            guard combinedGuardPasses(count: n, headWidth: 0, tailWidth: tailRenderWidth) else { return nil }
            return MaskFragments(head: nil, tail: String(text.suffix(tailRenderWidth)))
        case .showEnds:
            // Its own width (head4 + tail4) is the superset already tried above; failing there
            // means showEnds itself is not guard-legal at this length. No narrower fallback.
            return nil
        }
    }

    /// DISPLAY-time derive: what a given ACTIVE style renders from the STORED `head`/`tail`
    /// columns (never a decrypt). `charCount` gates and re-checks the combined guard
    /// defensively against the column (protects a legacy or tampered row): nil/`<= 0` renders
    /// no fragment. `""` is treated as absent, matching the "never write empty string" rule.
    public static func renderFragments(
        style: SecretMaskStyle,
        head: String?,
        tail: String?,
        charCount: Int?
    ) -> MaskFragments? {
        guard let charCount, charCount > 0 else { return nil }
        let head = (head?.isEmpty == false) ? head : nil
        let tail = (tail?.isEmpty == false) ? tail : nil
        switch style {
        case .hideAll:
            return nil
        case .showHead:
            guard let head, combinedGuardPasses(count: charCount, headWidth: head.count, tailWidth: 0)
            else { return nil }
            return MaskFragments(head: head, tail: nil)
        case .showTail:
            guard let tail else { return nil }
            let rendered = String(tail.suffix(tailRenderWidth))
            guard combinedGuardPasses(count: charCount, headWidth: 0, tailWidth: rendered.count) else { return nil }
            return MaskFragments(head: nil, tail: rendered)
        case .showEnds:
            guard let head, let tail,
                  combinedGuardPasses(count: charCount, headWidth: head.count, tailWidth: tail.count)
            else { return nil }
            return MaskFragments(head: head, tail: tail)
        }
    }

    /// R4: whether a mask-style setting change should purge every stored `mask_head`/`mask_tail`
    /// pair. True exactly for a partial-style -> `.hideAll` transition: default users get zero
    /// at-rest exposure the moment they opt back out. A partial-to-partial switch never purges
    /// (every stored pair was guard-legal at write; render just derives the new style's slice).
    public static func purgesStoredFragments(old: SecretMaskStyle, new: SecretMaskStyle) -> Bool {
        old != .hideAll && new == .hideAll
    }

    /// Outcome of `applyStyleChange`, so a caller can log success/failure distinctly (F4)
    /// without this orchestration function owning any logging itself.
    public enum StyleChangePurgeOutcome: Equatable, Sendable {
        /// The transition didn't cross partial -> hideAll; nothing was purged.
        case notApplicable
        /// The purge predicate held and `clearStoredFragments` completed.
        case purged
        /// The purge predicate held but `clearStoredFragments` threw.
        case purgeFailed
    }

    /// F2a: sequences a secret-mask-style settings change into ONE ordered flow, replacing the
    /// two independent (unordered) fire-and-forget tasks AppDelegate used to run. `updateCoordinator`
    /// is awaited to completion BEFORE any purge is attempted, so a purge can never race ahead of
    /// the coordinator actually taking the new style. (The other half of the original race -- a
    /// capture landing DURING `updateCoordinator`'s own suspension, inside
    /// `CaptureCoordinator.handle` -- is closed separately: `handle()` re-reads its live settings
    /// right before it builds the stored item, rather than trusting a value computed earlier.)
    /// Pure orchestration over injected async closures: testable with spies, no ClipStore,
    /// CaptureCoordinator, or AppDelegate required.
    public static func applyStyleChange(
        old: SecretMaskStyle,
        new: SecretMaskStyle,
        updateCoordinator: @Sendable () async -> Void,
        clearStoredFragments: @Sendable () async throws -> Void
    ) async -> StyleChangePurgeOutcome {
        await updateCoordinator()
        guard purgesStoredFragments(old: old, new: new) else { return .notApplicable }
        do {
            try await clearStoredFragments()
            return .purged
        } catch {
            return .purgeFailed
        }
    }

    /// Outcome of `reconcileStoredFragmentsAtLaunch`. Carries only a `Bool`, never the row count
    /// `clearStoredFragments` returns, so a count cannot structurally reach a log line (fix-26).
    public enum LaunchFragmentSweepOutcome: Equatable, Sendable {
        /// The active style isn't `.hideAll`: stored fragments are still guard-legal there, so no
        /// sweep was attempted.
        case notApplicable
        /// The active style is `.hideAll` and the sweep ran; `changed` is whether any row had a
        /// fragment to clear.
        case swept(changed: Bool)
        /// The active style is `.hideAll` but `clearStoredFragments` threw.
        case sweepFailed
    }

    /// fix-26: self-healing counterpart to `applyStyleChange`'s one-shot purge. That purge only fires
    /// on a partial -> hideAll settings WRITE; if it throws, or the app quits before its
    /// fire-and-forget Task runs, stored fragments sit at rest under hide-all forever, because every
    /// later write compares old == new style and never fires the purge again. This runs at every
    /// launch, regardless of any past purge outcome, instead of only on a transition, so it
    /// self-heals no matter how the fragments got left behind. Idempotent and cheap: a clean table is
    /// a single no-op UPDATE. Pure orchestration over an injected closure, same shape as
    /// `applyStyleChange`, so the store never has to be constructed to test the decision.
    public static func reconcileStoredFragmentsAtLaunch(
        style: SecretMaskStyle,
        clearStoredFragments: @Sendable () async throws -> Int
    ) async -> LaunchFragmentSweepOutcome {
        guard style == .hideAll else { return .notApplicable }
        do {
            let changed = try await clearStoredFragments()
            return .swept(changed: changed > 0)
        } catch {
            return .sweepFailed
        }
    }
}
