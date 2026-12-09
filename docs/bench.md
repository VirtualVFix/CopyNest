<!-- SPDX-License-Identifier: Apache-2.0 -->

# CopyNest verification plan

Discovery for the manager at rewrite base `61bb023`. The current tree has no Cargo manifest, Swift package or app target. The Linux run below qualifies tools for developing the first slice. Product acceptance begins when the slice has its own entry points. All examples here are original. The Swift reference stays under its existing license.

## Linux baseline and reproduction

Run the following Bash block from the bench worktree. It requires a local Rust toolchain with the standard library, Cargo, a C compiler/linker, Python 3 with sqlite3, and a writable, executable worktree filesystem. It creates a private temporary directory there. No package download, clipboard, key service or existing database is involved. The integer fixtures represent test states only.

```bash
set -eu
umask 077
export PATH="/usr/local/cargo/bin:$PATH"
bench_dir=$(mktemp -d .bench.XXXXXXXX)
trap 'rm -rf -- "$bench_dir"' EXIT
(
  cd "$bench_dir"
  mkdir src
  cat > Cargo.toml <<'TOML'
[package]
name = "bench_probe"
version = "0.0.0"
edition = "2021"
[lib]
crate-type = ["rlib", "staticlib"]
TOML
  cat > src/lib.rs <<'RUST'
#[no_mangle]
pub extern "C" fn bench_current(ticket: u64, current: u64) -> u8 {
    u8::from(ticket == current)
}

#[test]
fn transition_invalidates_ticket() {
    assert_eq!(bench_current(1, 1), 1);
    assert_eq!(bench_current(1, 2), 0);
}
RUST
  cargo generate-lockfile --offline
  cargo test --offline --locked --quiet
  cargo build --release --offline --locked --quiet
  cat > caller.c <<'C'
#include <stdint.h>
extern uint8_t bench_current(uint64_t, uint64_t);
int main(void) {
    return !(bench_current(0, 0) == 1 && bench_current(UINT64_MAX, 0) == 0);
}
C
  cc -Wall -Wextra -Werror caller.c target/release/libbench_probe.a -o caller
  ./caller
  echo 'C calling release Rust static library: PASS'
  python3 - <<'PY'
import sqlite3

writer = sqlite3.connect("bench.db")
assert writer.execute("PRAGMA journal_mode=WAL").fetchone() == ("wal",)
writer.execute("CREATE TABLE state (id INTEGER PRIMARY KEY)")
reader = sqlite3.connect("bench.db")
writer.execute("INSERT INTO state VALUES (1)")
assert reader.execute("SELECT COUNT(*) FROM state").fetchone() == (0,)
writer.rollback()
assert writer.execute("SELECT COUNT(*) FROM state").fetchone() == (0,)
writer.execute("INSERT INTO state VALUES (2)")
writer.commit()
reader.close()
writer.close()
with sqlite3.connect("bench.db") as reopened:
    assert reopened.execute("SELECT id FROM state").fetchall() == [(2,)]
print("WAL isolation, rollback and committed reopen: PASS")
PY
)
```

| Observed in the bench worktree | Result |
|---|---|
| Environment | Linux aarch64, rustc and Cargo 1.90.0, GCC 12.2.0, Python 3.11.2 with SQLite 3.40.1 |
| Locked, offline Rust test | 1 passed, 0 failed |
| Release static library called by C | Built, linked and exited 0 for current and stale tickets |
| Synthetic SQLite transaction | Second connection saw zero uncommitted rows. Rollback removed the insert. Only the committed row survived reopen. |
| Native and container tooling | Swift, xcodebuild and Docker CLI absent from PATH. Commands above ran directly in the assigned Linux environment. |

The probe exercises a scalar C ABI and normal database closure. Swift ownership, crash recovery, encryption, Rust storage-crate behavior and app cancellation each need their own tests.

## What motivates the tests

Source paths below are relative to Swift commit `52f7f1f` (origin/dev). Direct comparison with the read-only checkout matched `Package.swift`, `Sources/CopyNestCore/Capture/PasteboardAccess.swift` and `Sources/CopyNestCore/Security/PasteCoordinator.swift`. The checkout's `docs/prompts/audit-comparison.md` is a secondary account. Its 1,295 passing tests and probe observations are historical reports from another host.

| Reference evidence read | Consequence for verification |
|---|---|
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` checks access, markers and denied sources before the advertised UTF-8 read. `Capture/PasteboardAccess.swift` under the same module gates the access-behavior mapping at macOS 15.4. | Count payload requests and control when permission changes. Exercise both sides of availability on macOS. |
| `Sources/CopyNestCore/Security/PasteCoordinator.swift` clears before its plain-text check, writes the concealed marker after representations, and suspends before posting the key event. | Validate unsupported requests before disturbing the board. Observe marker publication from a second process. Exercise focus loss and lock during delivery. |
| `Sources/CopyNestCore/Storage/SearchIndex.swift` publishes a queue before awaiting the rebuild batch. `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` has asynchronous reload and thumbnail paths. | The audit reports stale rows and late previews. Recreate these schedules with barriers and verify every consumer after invalidation. |
| `Sources/CopyNestCore/Security/KeychainItemEngine.swift` attempts legacy cleanup after a valid data-protection read. `Tests/CopyNestCoreTests/SecureEnclaveKeyWrapTests.swift` exercises raw SecKey calls on transient keys. | Whether a signed query can reach the wrong domain is an audit hypothesis. Permanent production-key persistence and domain isolation require a signed test. No key loss was established here. |
| `Package.swift`, `project.yml` and `Sources/CopyNestApp/Resources/CopyNest.entitlements` define SwiftPM tests, the app scheme and the reference capabilities. | Use SwiftPM for the reference suite, the signed app for system behavior, and an independently approved entitlement allowlist for the rewrite. |

## Portable acceptance after scope approval

Run the future core suite with `cargo test --workspace --locked --offline` using an agreed toolchain, committed dependency lock and staged, license-reviewed dependencies. Run a release build as well. Use deterministic clocks, synthetic IDs, instrumented adapters and barriers at each await/commit boundary. Run each case in a fresh namespace. Both storage choice and feature cut remain open.

| Case | Stimulus and passing observation |
|---|---|
| Capture gate | Start disabled, denied, pending consent, locked, paused, denied by observed or declared source, or marked sensitive for exclusion. A counting payload provider must see zero reads for a blocked event. Revoke after admission but before persistence. Also replace the board with a concealed item between type inspection and retrieval. Both stale operations must yield zero commits, index updates and UI publications. |
| Lock and pause | Hold capture, search rebuild, preview, thumbnail or restore at a barrier. Lock or pause, then resume/unlock and release old work. Old work must never repopulate UI, cache or index, commit a clip, publish a board item or post a keystroke. A fresh request in the new session can succeed. |
| Local history | Capture allowed synthetic items, close and reopen, query beyond the first page, pin and delete. Use a fake clock through expiry and restart. Search, counts, rows and previews must agree with the accepted pin/TTL rules. Delete or expire during rebuild and verify the row stays absent. |
| Storage and keys | Kill a child process before and after the commit boundary and reopen. Check all-or-nothing row and metadata state. Inject unavailable, corrupt and wrong-key responses for an existing store. Require an actionable error, zero key creation/replacement and preservation of seeded rows after recovery. Tamper with policy metadata and require safe rejection before display or delivery. |
| Disclosure | Generate synthetic canaries in memory. Assert in-process that logs, errors, the primary database, database sidecars, persisted index and thumbnail caches contain no disallowed data. Repeat the primary database scan after WAL checkpoint and reopen, including forbidden metadata and fragments. Vary secret length and compare visible masking and log fields. Report only case IDs and pass/fail. Check test failure formatting with a forced mismatch. |
| ABI and restore | Exercise version negotiation, invalid handles, nullable buffers, bounds, lifetime, ownership and single release through the accepted C interface. With a fake writer, assert one validated item contains the required representations and secure markers together. Unsupported conversion leaves the previous board intact. |
| Release hygiene | Build with production features and exercise the real startup path. Diagnostic flags must never enable capture or weaken gates. Check licenses and notices against the locked graph before packaging. |

## Native and signed-host requests for the manager

Schedule after the manager assigns a distinct bundle/container ID, database directory, settings suite and Keychain service/access group for the run. Use a disposable macOS test account with synthetic source/target apps and a dedicated board where supported. Reserve the general pasteboard and permission prompts for that account. Leave original history, pins, preferences and keys untouched. Serialize signed builds. Return revision, OS/toolchain, signing mode, case ID and pass/fail/skip reason only.

1. **Reference baseline, returned by host monitor.** At `52f7f1f`, `swift build` succeeded and `swift test` executed 1,295 XCTest tests with zero failures and zero reported skips. The host used macOS 15.7.9 (24G830), arm64, Xcode 26.3 and Apple Swift 6.2.4 in the existing account and build cache. Sources, Tests, Package.swift and project.yml were unchanged. One valid signing identity is installed. Provisioning and signed behavior for the new bundle are pending a native slice. No additional macOS account is needed for discovery.
2. **Signed first-use journey.** Run the rewrite release build with diagnostic bypasses absent, on the minimum supported macOS and on macOS 26. If the floor remains 15.0, include a pre-15.4 host and one with the 15.4 API. Verify first launch remains idle, opt-in and allow capture one synthetic item, and denial/revocation before read and before save prevent access or persistence as applicable. Exercise allowed and denied source switches. Confirm restart, panel search and copy-back. With Accessibility denied, copy-back works and no event posts. If auto-paste ships, grant permission, switch targets or lock mid-delivery, and verify only an authorized, still-current target can receive a paste.
3. **Pasteboard observation.** Have a separate synthetic observer inspect item types at each observed change. Verify the writer submits representations and concealed marker on the same item in one publication, verify the reader receives them together, and verify the rewrite skips self-capture. Repeat under contention. Pair this observation with the portable single-write assertion since polling can miss intermediate changes. Reject an unsupported plain-text restore without clearing the previous item.
4. **Key continuity.** On hardware supporting the selected key strategy, sign with the intended sandbox profile. Seed through the production adapter on launch one, reopen and read on launches two and three. If permanent Secure Enclave wrapping ships, use that class with its permanent key. Deny access to the existing test key, verify a visible recoverable error and zero replacement, restore access and read the seeded history. Use sacrificial coordinates for domain-isolation tests and assert a separately seeded control survives every operation. Seed synthetic legacy preferences, database and sidecars, pins and keys. Verify all survive first launch, relaunch and failed access untouched. Portable adapter spies must also detect attempted reads of the legacy namespace. Validate unavailable-hardware behavior against the approved fallback.
5. **Release inspection and UI.** Inspect the signature and effective entitlements of the built artifact with codesign, compare to the agreed allowlist, and inspect linked symbols for private APIs. Require sandbox isolation and absence of cloud and outgoing network entitlements. In the signed UI exercise lock/pause during delayed loads, keyboard navigation, VoiceOver labels, permission recovery and fixed secret masking. If screen-sharing protection is selected, observe synthetic masked content through an actual recording session and record only the verdict. Property assertions alone cannot establish what an observer sees.

## Decisions and handoff

The manager owns cross-review, host scheduling, publication and owner questions. The first release feature cut determines the image, OCR, multi-item, auto-paste and extra-surface cases. The owner should settle retention for pinned secrets, handling of uninspectable formats and the lock/privacy promise before freezing expected results. The deployment floor, distribution/signing route and key fallback determine the host and entitlement matrix. Recommended first gate is opt-in local text capture through search and copy-back, including denial, lock, unavailable keys and restart. No sync lane is in scope. The monitor also reported fmt, offline tests and Clippy passing for a separate disposable Linux crate. Linux and native rewrite product acceptance remain pending implementation and host runs.
