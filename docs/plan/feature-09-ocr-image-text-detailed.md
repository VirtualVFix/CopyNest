# Feature 09 · OCR image text (Vision): detailed implementation plan

**Track:** Feature  **Order:** 10  **Status:** Done (2026-06-13)  **Depends on:** feature-03 (SearchIndex + `indexableEntries`, shipped), fix-02 (`notExpiredCondition`), ui-05 (`shouldMaskPreview` predicate family), feature-01 (mask-before-decrypt)
**Companion to:** `docs/plan/feature-09-ocr-image-text.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (788abd5). It names the exact files,
the storage shape of the recognized text, the post-insert async pipeline, the populate
extension, the opt-in setting, and the credential policy. One sentence frames the
design: **after a successful image capture, an opt-in background task recognizes the
text in the already-in-memory image bytes, re-runs the classifier over it, seals it as
a second encrypted `payloads` row under a private UTI, and feeds the index through the
SAME gated `add` and `indexableEntries` paths feature-03 built; nothing new renders,
nothing new pastes, and a credential-shaped recognition is dropped on the floor.**

## Overview

An image clip today is content-invisible:

- Capture stores the image payloads but `text` is nil, so the feature-03 capture-time
  `indexer.add` never fires (`CaptureCoordinator.swift:189`, the `let text` guard).
- `indexableEntries` decrypts only the `public.utf8-plain-text` payload
  (`HistoryQuery.swift:272`, via `decryptPreviewText`), so an image row contributes
  nothing to the index on rebuild either.
- The row renders `"(empty)"` (`maskedDisplay`, `HistoryPanelViewModel.swift:481`,
  empty preview branch) and is findable only by source app through the VM's metadata
  predicate.

feature-09 makes the text *inside* the image searchable while changing none of the
display or paste behavior. The binding PROGRESS invariant (feature-03 ledger): **OCR
text joins the index through `indexableEntries` and the capture-side `add`; it must
not invent a second populate path.** The index stays a cache of gated reads; FTS ids
still only narrow the rows the gated `recent(now:)` already returned.

### What OCR actually delivers (the honest story)

| Asked (light plan) | Delivered | How |
|---|---|---|
| Run Vision on image clips, incl. screenshot relays | **Yes** | `RecognizeTextRequest` (the macOS 15 Swift Vision API; the light plan's `VNRecognizeTextRequest` is its pre-Swift-6 spelling, see decision 7) on the capture-time in-memory bytes. Relays already funnel through `CaptureCoordinator.handle` (`ScreenshotWatcher.ingest`, `ScreenshotWatcher.swift:143`), so one hook covers both |
| Store recognized text encrypted like any payload | **Yes** | a second `payloads` row under `ai.copynest.ocr-text`, sealed with the standard AAD (`id + uti`), FK-cascaded on delete |
| Feed it into the FTS5 index | **Yes** | capture side: `indexer.add` after the attach succeeds; rebuild side: `indexableEntries` falls back to the OCR payload when a row has no plain text |
| Opt-in setting | **Yes** | `AppSettings.ocrImageText`, default false, Capture tab toggle |
| OCR text visible in the row/preview/detail | **No (v1)** | search-only; the image row keeps rendering exactly as today (decision 2) |
| Backfill existing images when the toggle flips on | **No (v1)** | capture-time only; stated in the toggle's help text (decision 6) |

### The ten decisions, locked

1. **Storage shape: a second `payloads` row under a private UTI.** New constant
   `PasteboardUTI.ocrText = "ai.copynest.ocr-text"` (matching the `ai.copynest.*`
   namespace of the log subsystem and settings key). The recognized text is sealed
   with `CryptoBox.seal` under the standard AAD `Data(id.uuidString.utf8) +
   Data(uti.utf8)`, byte-identical to `ClipStore.insert`'s discipline, and inserted
   into the existing `payloads` table (PK `(item_id, uti)` makes one OCR row per item
   structural; FK `onDelete: .cascade` destroys the ciphertext with the item, same as
   every other payload). Rejected: a new `items` column (schema migration, a second
   encryption path, and every metadata SELECT would need auditing for the new content
   column); a new table (same costs, zero benefit over a payload row); any plaintext
   column (forbidden outright). The attach is `INSERT OR REPLACE` on the PK so a
   retried attach is idempotent, never a constraint crash.
2. **OCR text is search-only in v1; preview, detail, and paste are untouched by
   construction.** `previewText`/`fullText` read only `previewUTI`, so the row keeps
   showing `"(empty)"` and the detail pane keeps its empty body, with no code change.
   Two reads DO see all payload rows and get an explicit exclusion: `pasteRequest`
   must not place an `ai.copynest.ocr-text` string on the pasteboard (paste reproduces
   the original clip, not our derivative), and `fullPreview`'s format list must not
   advertise the internal payload (it is not a pasteboard format the user copied).
   Rendering OCR text in the preview is rejected for v1: it would be a new
   content-display surface needing its own mask-family routing, and it would
   misrepresent the clip (clicking it pastes an image, not text). Honest limit: a row
   found via its OCR text renders with no highlight, the same accepted gap as a
   feature-03 match beyond the 140-char preview window; the row appearing is the
   feedback.
3. **`indexableEntries` prefers plain text and falls back to the OCR payload; it
   never concatenates.** A clip that carries both a text payload and an image payload
   is searchable by its text half exactly as today; only an image clip with NO
   `utf8-plain-text` payload reads the OCR row. This mirrors the capture-side
   eligibility (decision 4) exactly, so the two populate paths can never disagree
   about which text represents a row, and the per-id delete-then-insert upsert in
   `SearchIndex` never has two writers for one id.
4. **OCR eligibility, one pure predicate:** the setting is on AND an extractor is
   wired AND `primaryType == .image` AND the item has no `utf8-plain-text` content
   ref AND `shouldMaskPreview` says not masked. The mask check runs BEFORE any
   recognition: CopyNest does not extract text from a secret-shaped capture, period.
   (Today an image-only capture cannot actually be masked, because the classifier
   only fires on text and denied-source apps are skipped earlier; the gate is cheap,
   future-proofs the `storeMasked` rule, and is locked by a test on the pure
   function.) Mixed text+image clips are never OCR'd (decision 3's mirror).
5. **Recognized text is content and gets re-classified; a credential-shaped hit is
   dropped entirely.** The OCR task runs `classifier.classify(text: recognized,
   types: [])`, the same classifier instance the typed path uses (one predicate
   family, no fork). If any resulting label `isCredentialShape` (a token visible in a
   screenshot of a terminal, a password manager, an `.env` file), the text is
   discarded: no payload row, no index entry, a content-free one-line log. The row
   itself is NOT mutated (no type/label upgrade, no `redacted` flip): retroactively
   re-typing a stored row would change its rendering, TTL, and paste-conceal behavior
   from a background task, and tightening image masking policy is feature-08's call.
   Non-credential PII labels (email, SSN, phone) index like they do for typed text
   today (feature-01 ledger: that masking policy is feature-08's, not a v1 bug).
6. **The setting: `AppSettings.ocrImageText`, default false, consent-first.** Exact
   field-addition pattern from the feature-02/infra-01 ledger: appended to the
   memberwise init with a default, `decodeIfPresent ?? fallback` in `init(from:)`,
   explicit in `.default`. Toggle lives in the Settings **Capture** tab (it is a
   capture-pipeline behavior, next to the Screenshots section that feeds it), with
   help text stating the two non-obvious facts: applies to new captures only (no
   backfill), and credential-looking text is discarded. Flipping it OFF stops new
   extraction; already-stored OCR payloads remain (encrypted, inert, searchable until
   the clip expires or is deleted): a settings toggle must not silently destroy
   stored data. Flipping it ON later OCRs only subsequent captures.
7. **Vision API: the macOS 15 `RecognizeTextRequest` struct, not the legacy
   `VNRecognizeTextRequest` class.** The project floor is exactly macOS 15, so the
   new Swift-only Vision API is unconditionally available, no `#if available`. It is
   a `Sendable` struct with an async `perform(on:)` that accepts in-memory `Data`
   directly: no `VNImageRequestHandler`, no `CheckedContinuation` shim, no
   `@unchecked Sendable` wrapper under Swift 6 strict concurrency, and no temp file
   ever (the bytes go framework-internal from our heap). Configuration, pinned
   explicitly so OS default drift cannot change behavior: `recognitionLevel =
   .accurate` (this runs on a background task; quality wins over speed),
   `automaticallyDetectsLanguage = true` (screenshots carry arbitrary languages; this
   also resolves design.md §11 open question 3 for v1 as "automatic"),
   `usesLanguageCorrection = true`. Output: line strings from `topCandidates(1)`,
   joined with `\n` (stored verbatim, like a text payload; the index normalizes via
   the existing `normalizedEntryText` collapse). No permission, no entitlement, no
   network: Vision text recognition is on-device.
8. **Async shape: post-insert, inside the coordinator, attach-then-add.** Capture
   completes synchronously exactly as today; at the end of the success branch (after
   the purge/capacity forwarding, so a same-tick eviction of the brand-new row
   already happened) the coordinator schedules one `Task` held in an internal
   awaitable `ocrTask` handle (the fix-03 determinism seam: tests await it, zero
   sleeps). The task: recognize (reusing the in-memory image bytes the capture loop
   already holds, so capture-time OCR needs NO decrypt, the same reuse trick as the
   feature-03 text add) → classify (decision 5) → `store.attachOCRText` →
   `indexer.add`. The attach returns `Bool` and is the liveness check: it refuses
   when the row is gone (purged, evicted, deleted) or expired-unpinned, and a refusal
   skips the index add. Every failure (Vision throw, store throw) degrades to "no OCR
   text" with a type-only log on the `capture` category; the capture itself already
   succeeded and can never be failed, skipped, or delayed by OCR.
9. **`attachOCRText` is the fifth `notExpiredCondition` carrier.** OCR finishes after
   capture, so the row may have expired meanwhile; attaching text to a dead row would
   store ciphertext the purge already tried to remove and invite a stale index entry.
   `HistoryQuery.notExpiredCondition` is promoted from `private static` to `static`
   (internal), exactly like `shouldMaskPreview` was for feature-03, so ClipStore
   reuses the ONE predicate instead of forking it. Carriers after this plan:
   `recent`, `pasteRequest`, `fullPreview`, `indexableEntries`, `attachOCRText`.
10. **Concurrency and the test seam: `OCRExtracting`.** A new protocol in Core
    (`Sendable`, one async throwing method) with the Vision-backed
    `VisionOCRExtractor` as the production conformer and fakes in tests. Vision does
    not run reliably headless and its output is nondeterministic, so unit tests NEVER
    invoke it: every test injects a fake returning canned text (or throwing). The
    coordinator takes `ocr: OCRExtracting? = nil` as a defaulted init param (after
    `indexer:`, the established pattern; every existing call site compiles
    unchanged). nil seam = OCR off regardless of the setting. The real-Vision proof
    is a manual checklist item, not a unit test.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Models/PasteboardMarkers.swift` | `PasteboardUTI.ocrText = "ai.copynest.ocr-text"` with a doc comment (internal derivative payload: never pasted, never listed as a format, read only by `indexableEntries`). |
| `Sources/CopyNestCore/Models/Settings.swift` | `ocrImageText: Bool` via the three-touch-point field pattern (memberwise init default `false`, `decodeIfPresent ?? fallback`, `.default` entry with the consent-first comment). |
| `Sources/CopyNestCore/Capture/OCRExtractor.swift` **(new)** | `OCRExtracting` protocol (unguarded, Foundation only) + `VisionOCRExtractor` (`#if canImport(Vision)`), the decision-7 configuration. |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | `ClipStoring` gains `attachOCRText(itemID:text:now:) -> Bool`. New stored `ocr: OCRExtracting?` + defaulted init param. `isImageUTI`/`derivePrimaryType` become `static` (pure already; the eligibility predicate needs them). New pure `static ocrCandidate(item:hasPlainText:ocrEnabled:) -> Data?` and `scheduleOCR(...)`; internal awaitable `ocrTask`. Hook at the end of the insert success branch. |
| `Sources/CopyNestCore/Storage/ClipStore.swift` | `attachOCRText(itemID:text:now:)`: existence + `notExpiredCondition` guard, seal with the standard AAD, `INSERT OR REPLACE` into `payloads`, returns whether it stored. |
| `Sources/CopyNestCore/Storage/HistoryQuery.swift` | `notExpiredCondition` promoted to internal `static`. `decryptPreviewText` generalized into `decryptPayloadText(db:itemID:uti:crypto:)` with `decryptPreviewText` as its previewUTI wrapper (drop the `previewUTIBytes` micro-cache; build the AAD from the uti param). `indexableEntries` falls back to the OCR payload. `pasteRequest` payload SELECT and `fullPreview` formats SELECT add `AND uti <> ?` excluding `PasteboardUTI.ocrText`. |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Capture tab: new "Image text" section with the toggle + help text. |
| `Sources/CopyNestApp/AppDelegate.swift` | Pass `ocr: VisionOCRExtractor()` into the `CaptureCoordinator` init. One line. |
| `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift` | `FakeStore`/`ThrowingStore`/`ReportingStore` gain the new `ClipStoring` requirement; new `FakeOCRExtractor`; attach-recording on `FakeStore`; +10 cases (table below). |
| `Tests/CopyNestCoreTests/ClipStoreOCRTests.swift` **(new)** | The attach contract over `ClipStoreTestCase` (6 cases incl. ciphertext-at-rest proof). |
| `Tests/CopyNestCoreTests/HistoryQueryIndexableEntriesTests.swift` | +4: OCR fallback, plain-text preference, masked-row exclusion, the end-to-end screenshot-word-through-real-index proof. |
| `Tests/CopyNestCoreTests/HistoryQueryPasteRequestTests.swift` | +1: paste excludes the OCR payload. |
| `Tests/CopyNestCoreTests/HistoryQueryFullPreviewTests.swift` | +1: detail formats exclude the OCR payload. |
| `Tests/CopyNestCoreTests/ScreenshotWatcherTests.swift` | `FakeStore` ripple; +1: a relayed screenshot file runs OCR through the same capture path. |
| `Tests/CopyNestCoreTests/SettingsStoreTests.swift` | +1: `ocrImageText` round-trip + absent-key back-compat (loads false). |

No `Package.swift` change (Vision is a system framework, auto-linked by the import).
No `project.yml` / entitlement / Info.plist change.

## Implementation steps

### Step 1: the UTI constant and the settings field

`PasteboardMarkers.swift`:

```swift
public enum PasteboardUTI {
    // ... existing constants unchanged ...
    /// CopyNest-internal derivative payload: the OCR'd text of an image clip
    /// (feature-09). Encrypted like any payload, but never placed on the
    /// pasteboard, never listed in a detail's formats, and read only by
    /// indexableEntries. Not a real pasteboard type.
    public static let ocrText = "ai.copynest.ocr-text"
}
```

`Settings.swift`, the locked three-touch-point pattern (feature-02 ledger):

```swift
// stored property, after pasteOnSelect:
public var ocrImageText: Bool

// init(from:):
self.ocrImageText = try c.decodeIfPresent(Bool.self, forKey: .ocrImageText) ?? fallback.ocrImageText

// memberwise init, appended with a default (source-compatible):
ocrImageText: Bool = false,

// .default, with the why:
// Consent-first and cost-aware: recognizing text in every image is extra work
// and extra derived content; the user opts in (CLAUDE.md §6 concealed-by-default).
ocrImageText: false
```

### Step 2: `OCRExtractor.swift` (the new Core type)

`Sources/CopyNestCore/Capture/OCRExtractor.swift`, GPL header as usual.

```swift
import Foundation

/// The seam between the capture pipeline and Vision. Unit tests inject a fake
/// (Vision is not reliably runnable headless and its output is nondeterministic);
/// production wires VisionOCRExtractor. nil = the image contains no recognizable
/// text (distinct from a throw, which is a recognition failure).
public protocol OCRExtracting: Sendable {
    func recognizeText(in imageData: Data) async throws -> String?
}

#if canImport(Vision)
import Vision

/// Vision-backed extractor over the macOS 15 Swift API. RecognizeTextRequest is a
/// Sendable struct with an async perform(on: Data): no request-handler class, no
/// continuation shim under strict concurrency, and the bytes stay in memory (no
/// temp file). On-device; no permission or entitlement involved.
public struct VisionOCRExtractor: OCRExtracting {
    public init() {}

    public func recognizeText(in imageData: Data) async throws -> String? {
        var request = RecognizeTextRequest()
        // Pinned explicitly so an OS default change can't silently alter behavior.
        request.recognitionLevel = .accurate        // background task: quality over speed
        request.automaticallyDetectsLanguage = true // screenshots carry arbitrary languages
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: imageData)
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        let joined = lines.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }
}
#endif
```

The stored payload keeps the raw `\n`-joined lines (symmetric with how text payloads
store verbatim text); only the index entry is collapsed, by the existing
`SearchIndex.normalizedEntryText`.

### Step 3: `ClipStore.attachOCRText` and the predicate promotion

`HistoryQuery.swift`: change `private static let notExpiredCondition` to
`static let notExpiredCondition` and extend its comment:

```swift
/// Expiry visibility gate, shared by every content query and by
/// ClipStore.attachOCRText (the post-capture OCR attach must not write to a row
/// that died while recognition ran). Internal so ClipStore reuses the ONE
/// predicate; forking it is how filter and purge drift. Pinned rows are exempt
/// (pinning means "keep past TTL", ui-03). `>= now` mirrors purgeExpired's `< now`.
/// Binds one argument: `now.timeIntervalSince1970`.
static let notExpiredCondition = "(pinned = 1 OR expires_at IS NULL OR expires_at >= ?)"
```

`ClipStoring` (in `CaptureCoordinator.swift`) gains:

```swift
/// Seals and stores the recognized text of an image clip as a second payload row.
/// Returns false (storing nothing) when the row is gone or expired-unpinned, so
/// the caller skips the index add. Never called for masked rows (the capture-side
/// gate runs before OCR); the read-side gates are the disclosure boundary.
func attachOCRText(itemID: UUID, text: String, now: Date) async throws -> Bool
```

`ClipStore`:

```swift
public func attachOCRText(itemID: UUID, text: String, now: Date = Date()) async throws -> Bool {
    try await dbQueue.write { db in
        // Fifth notExpiredCondition carrier: OCR completes after capture, so the row
        // may have been purged, evicted, deleted, or expired meanwhile. A dead row
        // gets no new ciphertext.
        let alive = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM items WHERE id = ? AND \(HistoryQuery.notExpiredCondition))",
            arguments: [itemID.uuidString, now.timeIntervalSince1970]
        ) ?? false
        guard alive else { return false }

        let plaintext = Data(text.utf8)
        // Same AAD discipline as insert(): id + uti, byte-for-byte, or open() throws.
        let aad = Data(itemID.uuidString.utf8) + Data(PasteboardUTI.ocrText.utf8)
        let sealed = try self.crypto.seal(plaintext, aad: aad)
        // OR REPLACE on the (item_id, uti) PK: a re-attach (shouldn't happen in v1,
        // but the task is fire-and-forget) replaces rather than crashing on a
        // constraint violation.
        try db.execute(sql: """
            INSERT OR REPLACE INTO payloads (item_id, uti, byte_size, ciphertext, blob_path, nonce, tag)
            VALUES (?, ?, ?, ?, NULL, ?, ?)
            """, arguments: [
                itemID.uuidString,
                PasteboardUTI.ocrText,
                plaintext.count,
                sealed.ciphertext,
                sealed.nonce,
                sealed.tag
            ])
        return true
    }
}
```

`items.byte_size` is deliberately NOT updated: it records what the user copied; the
OCR row carries its own `byte_size` in `payloads`.

### Step 4: the capture hook in `CaptureCoordinator`

New stored property and init param (after `indexer:`, before `onSkip:`; all existing
call sites compile unchanged):

```swift
private let ocr: OCRExtracting?
/// The in-flight post-insert OCR task, if any. Internal so tests can await it for
/// determinism (fix-03 rule: no sleeps). Production is fire-and-forget; the handle
/// tracks only the most recent capture's task, which is all the tests drive.
private(set) var ocrTask: Task<Void, Never>?
```

`isImageUTI` and `derivePrimaryType` become `static` (they touch no state; the change
is mechanical, call sites gain `Self.`). The eligibility predicate, pure and directly
unit-tested:

```swift
/// The OCR gate, decided on capture-time facts only. Returns the image bytes to
/// recognize, or nil when OCR must not run: opt-in off, not an image clip, the
/// clip carries its own plain text (the text half is already indexed; OCRing the
/// image half would collide with it in the per-id index upsert), or the row is
/// masked (never extract text from a secret-shaped capture). The mask inputs are
/// the item's final fields, so this matches the DB row byte-for-byte.
static func ocrCandidate(item: ClipItem, hasPlainText: Bool, ocrEnabled: Bool) -> Data? {
    guard ocrEnabled, item.primaryType == .image, !hasPlainText,
          !HistoryQuery.shouldMaskPreview(
              primaryType: item.primaryType,
              redacted: item.redacted,
              labels: item.classifierLabels
          )
    else { return nil }
    for ref in item.contentRefs {
        if Self.isImageUTI(ref.uti), case .inline(let data) = ref.storage { return data }
    }
    return nil
}
```

`hasPlainText` is computed from the stored refs, not from the snapshot string, so it
matches exactly what `indexableEntries` will later find decryptable:

```swift
// in handle(), after the refs loop:
let hasPlainText = refs.contains { $0.uti == PasteboardUTI.utf8PlainText }
```

The success branch of `handle(...)` gains one statement at the END of the `do` block
(after `indexer?.remove(ids: purged + evicted)`, so a same-tick eviction of the new
row has already landed and the attach's liveness check sees the truth):

```swift
if let ocr, let imageData = Self.ocrCandidate(item: item, hasPlainText: hasPlainText, ocrEnabled: settings.ocrImageText) {
    scheduleOCR(ocr: ocr, item: item, imageData: imageData)
}
```

And the worker:

```swift
/// Post-insert, off the capture hot path: recognize -> re-classify -> attach ->
/// index. Reuses the in-memory image bytes from the capture (no decrypt). Every
/// failure degrades to "no OCR text" with a type-only log; the capture already
/// succeeded and is never affected. Dependencies are hoisted into locals so the
/// task body does not touch actor state.
private func scheduleOCR(ocr: OCRExtracting, item: ClipItem, imageData: Data) {
    let classifier = self.classifier
    let store = self.store
    let indexer = self.indexer
    ocrTask = Task {
        let recognized: String?
        do {
            recognized = try await ocr.recognizeText(in: imageData)
        } catch {
            Self.log.error("ocr failed: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        guard let recognized else { return } // no text in the image: nothing to store

        // Recognized text is content like any other: the SAME classifier the typed
        // path uses re-runs over it. A credential-shaped hit (a token visible in a
        // screenshot) drops the text entirely: no payload, no index entry. The row
        // itself is not re-typed (feature-08 owns image masking policy).
        let outcome = classifier.classify(text: recognized, types: [])
        guard !outcome.labels.contains(where: { $0.isCredentialShape }) else {
            Self.log.info("ocr text dropped: credential-shaped")
            return
        }

        do {
            guard try await store.attachOCRText(itemID: item.id, text: recognized, now: Date()) else {
                return // row expired/purged/deleted while OCR ran: store and index nothing
            }
        } catch {
            Self.log.error("ocr attach failed: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        if let indexer, let normalized = SearchIndex.normalizedEntryText(recognized) {
            await indexer.add(id: item.id, text: normalized)
        }
    }
}
```

Notes the implementer should not second-guess:

- **No mask re-check before the index add.** `ocrCandidate` ran `shouldMaskPreview`
  before recognition, on the same item fields the DB row carries, and decision 5
  filtered credential-shaped output. The add is for a row both gates passed.
- **Attach before add, always.** The attach's `false` is the only liveness signal; an
  add-then-attach order could index a row whose attach then fails. The residual race
  (row evicted between attach and add) leaves a stale index entry that
  narrows-never-adds renders harmless and the next remove/rebuild/wipe clears.
- **The log lines carry no content, no labels, no text length.** `capture` stays the
  coordinator's category (fix-03 ledger).
- **Rapid image copies spawn independent tasks**; `ocrTask` keeps the latest handle
  only. That is a test-affordance limitation, not a correctness one (each task is
  self-contained).

### Step 5: the read-side changes in `HistoryQuery`

(a) Generalize the decrypt helper. `decryptPreviewText` keeps its name, contract
comment, and every call site; its body moves to a parameterized sibling. The
`previewUTIBytes` cached constant is dropped (the generalized helper builds the AAD
from its `uti` parameter; the cache was a micro-optimization not worth a second code
path). The feature-01 preview tests are the regression net.

```swift
/// Fetch and decrypt one payload row's bytes to a String, in memory only.
/// nil on a missing payload or any decrypt/decode failure; callers degrade.
/// Caller MUST run shouldMaskPreview first: this does NO mask gate of its own.
private static func decryptPayloadText(db: Database, itemID: UUID, uti: String, crypto: CryptoBox) -> String? {
    let payloadRow = try? Row.fetchOne(
        db,
        sql: "SELECT ciphertext, nonce, tag FROM payloads WHERE item_id = ? AND uti = ? LIMIT 1",
        arguments: [itemID.uuidString, uti]
    )
    guard
        let payloadRow,
        let ciphertext = payloadRow["ciphertext"] as Data?,
        let nonce = payloadRow["nonce"] as Data?,
        let tag = payloadRow["tag"] as Data?
    else { return nil }
    let aad = Data(itemID.uuidString.utf8) + Data(uti.utf8)
    let sealed = SealedPayload(ciphertext: ciphertext, nonce: nonce, tag: tag, keyID: crypto.keyID)
    guard let plaintext = try? crypto.open(sealed, aad: aad) else { return nil }
    return String(data: plaintext, encoding: .utf8)
}

private static func decryptPreviewText(db: Database, itemID: UUID, crypto: CryptoBox) -> String? {
    decryptPayloadText(db: db, itemID: itemID, uti: previewUTI, crypto: crypto)
}
```

(b) The `indexableEntries` row mapper gains the fallback (the mask gate above it is
untouched and still runs before EITHER payload read):

```swift
// Plain text speaks for the row when present; an image row falls back to its
// recognized-text payload (feature-09). Never both: the capture-side eligibility
// only OCRs clips with no plain text, and this preference mirrors it.
guard let text = Self.decryptPreviewText(db: db, itemID: id, crypto: crypto)
    ?? Self.decryptPayloadText(db: db, itemID: id, uti: PasteboardUTI.ocrText, crypto: crypto)
else { return nil }
```

(c) `pasteRequest`: the payload SELECT becomes

```swift
sql: "SELECT uti, ciphertext, nonce, tag FROM payloads WHERE item_id = ? AND uti <> ?",
arguments: [id.uuidString, PasteboardUTI.ocrText]
```

with a one-line comment: pasting reproduces the original clip; the OCR derivative
never reaches the pasteboard.

(d) `fullPreview`: the formats SELECT becomes

```swift
sql: "SELECT uti, byte_size FROM payloads WHERE item_id = ? AND uti <> ?",
arguments: [id.uuidString, PasteboardUTI.ocrText]
```

(the detail's format list shows pasteboard formats the user copied; an internal
derivative is not one).

### Step 6: the Settings toggle

`SettingsView.swift`, Capture tab, a new section between "Screenshots" and "Never
capture from these apps":

```swift
Section("Image text") {
    Toggle("Make image text searchable (OCR)", isOn: $settings.ocrImageText)
    Text("Recognizes text inside newly captured images, on this Mac only, so search can find them. Applies to new captures; text that looks like a credential is discarded.")
        .font(.callout)
        .foregroundStyle(.secondary)
}
```

No popover change (this is not a view setting). The coordinator already receives
settings updates via `update(settings:)` → `coordinator.updateSettings(_:)`, so the
toggle takes effect on the next capture with no new plumbing.

### Step 7: `AppDelegate` wiring

One line in `bootstrap()`'s coordinator construction:

```swift
let coordinator = CaptureCoordinator(
    settings: settings,
    store: store,
    classifier: classifier,
    crypto: crypto,
    indexer: searchIndex,
    ocr: VisionOCRExtractor()
)
```

The setting (default false) keeps it inert until the user opts in; the seam being
always wired in production means a toggle flip needs no rebuild of the coordinator.

## Security invariants

- **OCR text is content and is treated like content everywhere.** Sealed AES-256-GCM
  under the standard `id + uti` AAD before it touches disk; never logged (the two new
  log lines carry an error type and a fixed string); never placed on the pasteboard
  (`pasteRequest` exclusion); never rendered (no UI surface change); in tests, proven
  encrypted at rest by reading the raw `payloads` row.
- **OCR can never bypass `shouldMaskPreview`.** It has no read path of its own: index
  population goes through `indexableEntries` (mask gate before any payload read,
  unchanged ordering) and the capture-side add (gated by the same predicate inside
  `ocrCandidate` BEFORE recognition even runs). A masked row contributes nothing, and
  recognition is never attempted on it in the first place.
- **Credential-shaped recognitions are dropped, not stored-and-masked.** The same
  classifier, the same `isCredentialShape` family. A screenshot of a token yields no
  payload and no index entry. The conservative failure mode is "an image is not
  searchable", never "a secret is".
- **`notExpiredCondition` stays the one expiry predicate**, now internal with five
  carriers; `attachOCRText` refuses dead and expired-unpinned rows so post-capture
  asynchrony cannot resurrect ciphertext or feed the index a dead row.
- **No second populate path** (the binding feature-03 ledger rule): the only index
  writers remain `CaptureCoordinator`'s gated `add` calls and
  `SearchIndex.rebuildIfNeeded(entries: indexableEntries)`. The narrows-never-adds
  invariant, the in-memory-only index, `wipe()` on lock: all untouched.
- **Capture is insulated.** The OCR seam is optional, the task is post-insert, every
  failure is absorbed and type-only logged; no skip reason, no thrown error, no
  latency on the capture path.
- **Dedupe is unaffected by construction.** The fingerprint (`crypto.mac(hashInput)`)
  is computed from the original payload bytes before OCR exists, and a duplicate
  capture returns before the OCR hook; recognized text never enters the hash.
  Locked by the dedupe-without-second-OCR test.
- **Opt-in, default off, no backfill, on-device only.** No new entitlement, no
  network, nothing leaves the device (CLAUDE.md §6: the only bytes that may ever
  leave are the future opt-in E2EE sync ciphertext).

## Non-goals

- **Backfill / re-OCR.** Flipping the toggle on OCRs new captures only; existing
  image rows stay content-unsearchable. No re-run on rebuild, panel open, or any
  other cadence. The toggle help text says so.
- **Any preview/detail/strip surface change.** The image row keeps `"(empty)"`; the
  detail body stays empty; no OCR-text rendering, no highlighting for OCR matches.
  Surfacing recognized text is a future plan that must route through the
  `maskedDisplay`/`detailDisplay` family.
- **Per-language settings, recognition-region settings, confidence tuning.**
  Automatic language detection, whole image, top candidate. design.md §11 question 3
  is resolved as "automatic" for v1.
- **OCR of mixed text+image clips** (decision 4) and of file-reference clips (only
  inline image payloads are candidates).
- **Row re-typing from OCR output** (upgrading a screenshot to `.credential`):
  feature-08's masking-policy territory.
- **Deleting stored OCR payloads when the toggle flips off** (decision 6).
- **A second populate path, a new expiry predicate, a new log category:** none.

## Test plan

XCTest, zero sleeps. Coordinator tests await `ocrTask` (`let task = await
coordinator.ocrTask; await task?.value`); store/query tests ride `ClipStoreTestCase`
with a fixed injected `now`. The `ClipStoring` ripple: `FakeStore`, `ThrowingStore`,
`ReportingStore` (CaptureCoordinatorTests) and `FakeStore` (ScreenshotWatcherTests)
gain `attachOCRText` (recording + settable return on the main `FakeStore`, `true`
elsewhere; the compiler finds any conformer this list misses). New
`FakeOCRExtractor`: an actor recording `calls: [Data]` with a settable
`result: String?` / `error: Error?`.

### `CaptureCoordinatorTests.swift` (+10)

| # | Test | Locks in |
|---|---|---|
| 1 | `testImageCaptureRunsOCRAttachesAndIndexes` | OCR on + image capture: extractor called once with the image bytes; `attachOCRText` called with the item id and the recognized text; `indexer.add` called with the collapsed text. The full happy path. |
| 2 | `testOCROffByDefaultNeverInvokesExtractor` | `.default` settings (the opt-out proof, headless half of the done-criterion): zero extractor calls, zero attaches, zero adds. |
| 3 | `testTextCaptureNeverRunsOCR` | a plain-text capture with OCR on: extractor never called. |
| 4 | `testMixedTextImageCapturePrefersTextAndSkipsOCR` | text+png snapshot: extractor never called; the text half is indexed exactly as feature-03 does today (one `add`, collapsed text). Decision 3/4's mirror. |
| 5 | `testCredentialShapedOCRTextIsDroppedEntirely` | extractor returns a real `ghp_` token: insert succeeded, but NO attach and NO index add. The decision-5 security case. |
| 6 | `testOCRFailureNeverAffectsCapture` | throwing extractor: insert count 1, no skip fired, no attach, no add, no crash. |
| 7 | `testEmptyRecognitionStoresNothing` | extractor returns nil: no attach, no add (no junk payloads for text-free images). |
| 8 | `testAttachRefusalSkipsIndexAdd` | `FakeStore.attachOCRText` returns false (row died mid-OCR): `indexer.add` never fires. The attach-is-the-liveness-check contract. |
| 9 | `testOCRCandidateNilForMaskedItem` | the pure static: a `redacted: true` image item yields nil (and a control non-redacted one yields its bytes). Locks "never extract text from a secret-shaped capture" without needing an impossible-today capture. |
| 10 | `testDuplicateImageDedupesWithoutSecondOCR` | the same image captured twice: one insert, `.duplicate` skip, exactly one extractor call. Proves the fingerprint path is untouched by OCR. |

### `ClipStoreOCRTests.swift` (new, Core, 6 cases on `ClipStoreTestCase`)

| # | Test | Locks in |
|---|---|---|
| 1 | `testAttachStoresEncryptedPayloadUnderOCRUTI` | attach to a live image row, then read the raw `payloads` row via `store.dbQueue`: uti is `ai.copynest.ocr-text`, ciphertext does NOT contain the plaintext bytes, nonce/tag present, and `crypto.open` with the `id + uti` AAD round-trips the exact text. The encrypted-at-rest proof. |
| 2 | `testAttachReturnsFalseForMissingRow` | a random UUID: false, and the payloads table stays empty. |
| 3 | `testAttachReturnsFalseForExpiredUnpinnedRow` | `expiresAt: now - 60`, fixed `now` passed in: false, nothing stored. The fifth-carrier proof. |
| 4 | `testAttachSucceedsForExpiredPinnedRow` | pin is the explicit keep, everywhere; the attach honors it like every other carrier. |
| 5 | `testAttachTwiceReplacesNotDuplicates` | second attach with new text: one payload row, the new text decrypts. The OR REPLACE contract. |
| 6 | `testDeleteCascadesOCRPayloadCiphertext` | delete the item: the OCR payload row (ciphertext included) is gone via the FK cascade. |

### `HistoryQueryIndexableEntriesTests.swift` (+4)

| # | Test | Locks in |
|---|---|---|
| 10 | `testImageRowWithOCRPayloadYieldsEntry` | insert an image row, attach OCR text "receipt total 42\nline two": one entry with the collapsed text "receipt total 42 line two". The rebuild path picks OCR up with no new populate code. |
| 11 | `testPlainTextPreferredOverOCRPayload` | a row carrying BOTH a plain-text payload and a directly-attached OCR payload: the entry text is the plain text. Decision 3 locked. |
| 12 | `testMaskedRowWithOCRPayloadYieldsNoEntry` | a `.credential` row with an OCR payload attached directly at the store level: zero entries (the mask gate runs before either payload read). Defense in depth against any future writer that bypasses the capture gate. |
| 13 | `testScreenshotWordMatchesThroughRealIndex` | end to end, the done-criterion headless: image row + attached OCR text containing "wombat invoice", build a REAL `SearchIndex` from `indexableEntries`, `matchingIDs("wombat")` returns exactly that row's id (and a control query for an absent word returns the empty set). |

### `HistoryQueryPasteRequestTests.swift` (+1)

| # | Test | Locks in |
|---|---|---|
| 1 | `testPasteRequestExcludesOCRPayload` | an image row with OCR text attached: `pasteRequest` formats contain the image UTI only; no `ai.copynest.ocr-text` format, and no format's data decodes to the recognized text. Paste fidelity. |

### `HistoryQueryFullPreviewTests.swift` (+1)

| # | Test | Locks in |
|---|---|---|
| 1 | `testDetailFormatsExcludeOCRPayload` | same setup: `fullPreview.formats` lists only the real pasteboard formats. No internal-payload disclosure in the detail pane. |

### `ScreenshotWatcherTests.swift` (+1, plus the `FakeStore` ripple)

| # | Test | Locks in |
|---|---|---|
| 1 | `testRelayedScreenshotRunsOCRThroughCaptureGates` | the existing `directURL` temp-folder harness with an OCR-on coordinator + `FakeOCRExtractor`: write a PNG, `pumpForTesting`, await `ocrTask`; the extractor was called and the attach recorded. Proves relays need no second hook (light-plan step 1's "including screenshot-relay items"). |

### `SettingsStoreTests.swift` (+1)

| # | Test | Locks in |
|---|---|---|
| 1 | `testOCRSettingRoundTripAndBackCompat` | round-trip `ocrImageText = true`; a pre-feature-09 partial JSON blob loads `false` (the `decodeIfPresent ?? fallback` pattern, and the consent-first default). |

Suite count: 226 → **≈250** (10 + 6 + 4 + 1 + 1 + 1 + 1 = 24 new). The exact figure
may shift by a case during implementation; green is the bar.

### Verified by review / manual check, not unit test

- **Real Vision recognition quality** (nondeterministic, needs a GUI session): with
  the toggle on, take a screenshot of visible text (⌘⇧⌃4 lands it on the clipboard),
  open the panel, search a word from the screenshot, confirm the image row surfaces.
  Then toggle off, copy another screenshot, confirm it does NOT surface by content.
  Per the standing preference, ask the user before any `copynest-ui-automation` live
  pass; this checklist is user-runnable.
- **The AppDelegate one-liner and the Settings section render**: review-verified,
  matching the feature-03 wiring precedent.
- **`RecognizeTextRequest` availability at the floor**: macOS 15 is the deployment
  target and the API is macOS 15.0+, so the build itself is the availability proof
  (no `#if available` to get wrong).

## Done-criteria checklist

Restated from `feature-09-ocr-image-text.md` "Done when", plus the steps it names:

- [ ] **Searching a word visible in a screenshot finds that clip.** *Verify:*
      IndexableEntries test 13 (real index, end to end) + CaptureCoordinator test 1
      (the live-capture path) + the manual real-Vision checklist item.
- [ ] **OCR is off unless the user enables it.** *Verify:* CaptureCoordinator test 2
      (default settings never invoke the extractor), SettingsStore test (+1, default
      false survives decode), review of the `.default` entry.
- [ ] **Vision runs on image clips including screenshot-relay items** (step 1).
      *Verify:* ScreenshotWatcher test (+1); the relay funnels through the same
      `handle`, no second hook.
- [ ] **Recognized text stored encrypted like any payload** (step 2). *Verify:*
      ClipStoreOCR test 1 (ciphertext at rest, AAD round-trip), test 6 (cascade).
- [ ] **OCR text feeds the FTS5 index through the existing gated paths** (step 3,
      plus the PROGRESS no-second-populate-path rule). *Verify:* IndexableEntries
      tests 10-13, CaptureCoordinator tests 1/5/8; review: the only `indexer.add`
      call sites are the two that existed plus the one inside `scheduleOCR`.
- [ ] **Masked rows: no recognition, no entry.** *Verify:* CaptureCoordinator test 9
      (pure gate), IndexableEntries test 12 (read-side gate).
- [ ] **Credential-shaped OCR text is never stored or indexed.** *Verify:*
      CaptureCoordinator test 5.
- [ ] **Paste and detail are unchanged by the new payload.** *Verify:* PasteRequest
      +1, FullPreview +1.
- [ ] **Capture never fails, skips, or slows because of OCR.** *Verify:*
      CaptureCoordinator tests 6-8 + review of the post-insert task shape.
- [ ] **`swift build` and `swift test` green (≈250).**

## Risks / open questions

1. **Vision output quality and the language-correction trade-off.** Correction
   improves prose but can "fix" identifiers (`kubectl` style tokens) into dictionary
   words, making an exact trigram search miss. v1 pins `usesLanguageCorrection =
   true` (screenshots are mostly UI prose); the knob is one line in
   `VisionOCRExtractor` if real-world feedback says otherwise. Contained.
2. **First-recognition latency and memory.** The first `perform` after launch loads
   the recognition model (hundreds of ms) and each in-flight task holds its image
   `Data` (≤ 10 MB by the capture cap). All off the capture path, bounded by copy
   rate; accept. Rapid-fire image copies run concurrent recognitions; Vision
   serializes internally as needed.
3. **The light plan names `VNRecognizeTextRequest`; this plan ships
   `RecognizeTextRequest`.** Same engine, the macOS 15 Swift surface (Sendable
   struct, async, takes `Data`). If the struct API misbehaves on early 15.x point
   releases, the contained fallback is the legacy class behind the same
   `OCRExtracting` seam with a continuation shim; nothing else changes.
4. **Stale index entry in the attach-to-add window.** A row evicted between a
   successful attach and the `indexer.add` leaves an entry for a dead row.
   Narrows-never-adds makes it unrenderable; the next remove forwarding, rebuild, or
   wipe clears it. Accepted residual, same class as feature-03's documented races.
5. **Stored OCR text outlives the toggle.** Turning OCR off stops extraction but
   keeps existing recognized text (encrypted) until the clip expires or is deleted.
   Deliberate (decision 6); revisit only if users expect toggle-off to be a purge,
   in which case it becomes an explicit "also delete recognized text" action, not a
   silent side effect.
6. **`ocrTask` tracks only the latest task.** Fine for tests (one capture at a time)
   and harmless in production (fire-and-forget). If a future plan needs to await all
   in-flight OCR (e.g. a clean shutdown flush), upgrade to a task set then.
7. **Recognized text of non-credential PII** (an email address visible in a
   screenshot) indexes and is findable, matching today's typed-text policy.
   feature-08 owns tightening that, for both paths at once.

---
*Generated: 2026-06-13*
*Based: docs/plan/feature-09-ocr-image-text.md, docs/plan/feature-03-fts5-search-detailed.md (format model + the no-second-populate-path / narrows-never-adds invariants), docs/plan/PROGRESS.md (feature-01 mask-before-decrypt, fix-02 notExpiredCondition carriers, fix-03 determinism seams, ui-05 predicate family, feature-02/infra-01 AppSettings field pattern, feature-03 ledger), docs/feature-implementation.md §5, docs/design.md §5.3/§5.4/§7.1/§11, CLAUDE.md §5/§6/§7, source at HEAD 788abd5: Sources/CopyNestCore/Capture/{CaptureCoordinator.swift,ScreenshotWatcher.swift}, Sources/CopyNestCore/Storage/{ClipStore.swift,HistoryQuery.swift,SearchIndex.swift}, Sources/CopyNestCore/Models/{Settings.swift,ClipItem.swift,ClassifierLabel.swift,PasteboardMarkers.swift}, Sources/CopyNestCore/Classifier/Classifier.swift, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/{CaptureCoordinatorTests.swift,ScreenshotWatcherTests.swift,HistoryQueryIndexableEntriesTests.swift,ClipStoreTestCase.swift,SettingsStoreTests.swift}; Vision RecognizeTextRequest API (macOS 15 Swift Vision: async perform(on: Data), automaticallyDetectsLanguage, usesLanguageCorrection, recognitionLevel) confirmed via web docs (createwithswift.com, danielsaidi.com Vision articles)*
*Prompt: Expand the feature-09 light plan into an implementation-ready plan: opt-in (AppSettings.ocrImageText, default false) post-insert OCR of image-only captures via a new OCRExtracting seam (VisionOCRExtractor over macOS 15 RecognizeTextRequest, accurate + automatic language), reusing the capture-time in-memory bytes (no decrypt), re-classifying the recognized text and dropping credential-shaped output, sealing the survivor as a second payloads row under ai.copynest.ocr-text with the standard AAD via ClipStore.attachOCRText (fifth notExpiredCondition carrier, returns liveness), feeding the index only through the existing gated indexer.add + an indexableEntries prefer-plain-else-OCR fallback (decryptPayloadText generalization), excluding the OCR UTI from pasteRequest and fullPreview formats, a Capture-tab toggle with no-backfill help text, and a 24-case test plan growing the suite from 226 to ≈250.*
