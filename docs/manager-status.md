<!-- SPDX-License-Identifier: Apache-2.0 -->
# Manager handoff · discovery

## Manager’s question for the owner, relayed by the host monitor

**Approve a text-only first release with manual copy-back?** The proposed journey is Enable Capture → copy text in an allowed app → Option-Command-V → search → Copy to Clipboard. A single history panel supports keyboard and VoiceOver, pin, delete and retention. The menu shows state, permission recovery, Pause and Lock. A user can complete the journey with Accessibility denied.

Two additions can be selected independently. **Clipboard images** add decode limits, protected previews and cache invalidation. **Paste into Previous App** adds an optional Accessibility grant and signed focus/target checks. Recommend deferring both until the text round trip works. Also defer OCR, watched folders, PII tagging, transforms, rich previews, secondary panels, log export and launch at login. The [scope matrix](https://github.com/VirtualVFix/CopyNest/blob/c4d2ab8ad194c889612ada7436155f041596c93f/docs/scope.md) retains the full inventory. Sync and its UI, network and cloud entitlements are excluded by owner direction.

Please return the cut and any changes to these proposed defaults.

- **Capture.** One item with a supported plain-text representation. Classify only the bounded text retained. Drop rich formatting, skip file/image-only and multi-item copies. Check markers across the item and both source signals before reading content. Skip denied, conflicting or changing attribution. Accept an absent declaration only with a continuously observed allowed foreground app. This admits some background writes with ambiguous authorship. Choose strict rejection of undeclared origins instead if the loss of coverage is preferable.
- **Protection.** Skip marked items. For inferred sensitive text, use a fixed visual and spoken mask, omit it from search, and require fresh authentication plus verified device-local, same-item marked publication for restore. Lock closes the store, drops keys and blocks capture through restart. Pause invalidates pending work while allowing a fresh manual restore of existing unlocked history.
- **Retention.** Proposed starting limits are 25 rows, seven days for ordinary text and 60 seconds for high-confidence credentials, drawing on the Swift defaults in `Sources/CopyNestCore/Models/Settings.swift` at `52f7f1f`. An uncertain match gets a mask and ordinary retention. A pin protects ordinary text from pruning; the credential deadline wins over a pin. Recopy preserves the stricter protection and cannot extend the credential deadline. If every slot is pinned, decline the new row with a content-free status. Clear Unpinned History affects every stored unpinned row across all filters.
- **Platform.** Propose macOS 15.4 as the initial floor because the per-app clipboard permission observation is gated there. The reference targets 15.0. Confirm the floor, intended distribution channel and hardware fallback before selecting production key policy and entitlements. Distribution and codec selection can wait for packaging evidence. A failed existing-key read always enters recovery.

## Integration and verification

[UX journeys](https://github.com/VirtualVFix/CopyNest/blob/e4e280f16f5e130ef6ac336eb159cff20885f8a1/docs/flows.md) specify enable, denial, search, restore, pause, lock and recovery. [Trust design](https://github.com/VirtualVFix/CopyNest/blob/7bb534e78267932a73c69e256228e51742238e5e/docs/trust.md) assigns views, OS permissions, native security and pasteboard events to Swift. Rust owns policy, storage, search and cancellation through a versioned C interface. Select the storage implementation after checking licenses, offline packaging, crash behavior and the metadata threat model. [Verification plan](https://github.com/VirtualVFix/CopyNest/blob/6812d795956f9e8e00f2e7abd417349ee58dcf54/docs/bench.md) gives the Linux probe and native acceptance cases.

The manager matched 230 tracked files under Sources, Tests, Package.swift and project.yml against Swift dev `52f7f1f`. The untracked reference document `docs/prompts/audit-comparison.md` supplied leads. Its signed Keychain concern remains a hypothesis. The original Swift history, pins, preferences and keys remain in their namespace. No product implementation or vendor imports occurred.

| Lane | Actual result |
|---|---|
| Linux arm64 | Bench ran the reproducible offline Rust test (1 passed), release Rust static library called from C (exit 0), and SQLite WAL visibility, rollback and reopen (passed). The manager independently repeated the probe. Monitor separately reported fmt, offline tests and Clippy passing in a disposable crate. No missing system package for discovery. |
| Swift baseline, monitor run | At `52f7f1f`, swift build succeeded. XCTest ran 1,295 tests, zero failures, zero reported skips. macOS 15.7.9 (24G830), arm64, Xcode 26.3, Apple Swift 6.2.4, existing account and build cache. No diffs in Sources, Tests, Package.swift or project.yml. |
| Signed native | One valid signing identity reported. New bundle provisioning and signed behavior unverified. Schedule when a native slice exists, using separate identities and synthetic data for permission transitions, marker observation, three-launch key continuity, entitlement inspection and preservation of the old namespace. |

## Sessions and publication

Manager thread `01a25ade-5e20-76c3-ad52-1280d823069e`, Herdr `w1:t2`, worktree sandbox root, topic `design/manager`. The existing manager session displayed Astra/medium. All four requested curators ran gpt-6.2-astra/medium on the same Codex app-server. Worktrees are relative to the sandbox. Before host publication, open docs/<role>.md in the corresponding local worktree. The four peer reviewers confirmed the exact tips below after fixes.

| Topic branch | Thread ID | Tab | Worktree | Peer reviewer | Reviewed publication SHA |
|---|---|---|---|---|---|
| design/scope | `01a25adf-4035-7b20-b596-0668021c699f` | w1:t3 | .git/discovery/scope | flows | `c4d2ab8ad194c889612ada7436155f041596c93f` |
| design/flows | `01a25adf-4091-7b43-a67a-84003ec15d64` | w1:t4 | .git/discovery/flows | scope | `e4e280f16f5e130ef6ac336eb159cff20885f8a1` |
| design/trust | `01a25adf-40e7-7d20-af7a-e6fb519bafd5` | w1:t5 | .git/discovery/trust | bench | `7bb534e78267932a73c69e256228e51742238e5e` |
| design/bench | `01a25adf-4156-7250-8266-d4dfbeb6284f` | w1:t6 | .git/discovery/bench | trust | `6812d795956f9e8e00f2e7abd417349ee58dcf54` |

Host monitor action: push each listed SHA to its matching branch of `VirtualVFix/CopyNest` and open one PR per branch against `main` (review base `61bb023b90894f0b7c9ec82498b4988c079b91b4`). Each changes a single independent document. Publish the manager checkpoint separately on `design/manager` against the same base; its SHA travels in the manager thread. The guest has no authenticated GitHub session. No PR URL or remote merge has been verified.

The manager retains integration ownership. The four curator assignments end at reviewed discovery. The next dependency for any product work is the owner's response through the host monitor. Once the cut is recorded, write the portable admission, invalidation and storage acceptance tests first, then assign the Swift adapter and signed host journey against those contracts.
