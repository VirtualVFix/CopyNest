# Implementation progress ledger

Orchestrator-maintained record of the plan loop from `docs/prompts/prompts.md`.
One plan at a time, in dependency order, on `dev`. Each plan: detail → implement →
test → review → fix → (UI review) → summarize → commit.

Verification bar: `swift build` and `swift test` green before a plan is marked done.

## Execution order

Derived from `README.md` (both tracks) and `feature-implementation.md` §12,
honoring every cross-track dependency.

| # | Plan | Track | Depends on | Status |
|---|---|---|---|---|
| 1 | feature-01 Decrypted row preview | F | none | done |
| 2 | feature-02 Global hotkey + LaunchAgent | F | none | next |
| 3 | ui-01 View settings foundation | U | none | todo |
| 4 | ui-02 Quick numbers | U | none | todo |
| 5 | ui-04 Row density + type indicator | U | U1 | todo |
| 6 | ui-03 Inline actions + paste-on-select | U | U1 | todo |
| 7 | ui-06 Quick-strip mode | U | U1 | todo |
| 8 | ui-05 Preview pane + Space peek | U | U1, F1 | todo |
| 9 | feature-03 FTS5 search | F | F1 | todo |
| 10 | feature-09 OCR image text | F | F3 | todo |
| 11 | feature-04 Masked-while-recording | F | none | todo |
| 12 | feature-05 Lock, Touch ID & panic | F | none | todo |
| 13 | ui-07 Row action context menu | U | none | todo |
| 14 | feature-06 Paste transform engine | F | none | todo |
| 15 | ui-08 Menu-bar icon + rich popover | U | none | todo |
| 16 | ui-09 Settings sidebar nav | U | U1 | todo |
| 17 | ui-10 Update notes | U | U8 | todo |
| 18 | ui-11 Custom About + Acknowledgements | U | U8, U10 | todo |
| 19 | feature-07 macOS 26 detect APIs | F | none | todo |
| 20 | feature-08 NaturalLanguage PII tagging | F | none | todo |
| 21 | feature-10 SQLCipher whole-DB encryption | F | none | todo |
| 22 | feature-11 Secure Enclave key wrap | F | none | todo |
| 23 | feature-12 CloudKit E2EE sync | F | provisioning | blocked |
| 24 | feature-13 iOS companion | F | F12 | blocked |

Status values: `todo` / `next` / `in progress` / `done` / `blocked`.

`feature-12` and `feature-13` are blocked on external provisioning (a real
`DEVELOPMENT_TEAM` and a CloudKit container). Skipped per the prompt's Loop rule;
revisit if provisioning lands.

## Per-plan log

Entries appended as plans complete: what changed, key decisions, and anything a
later plan needs to know.

### feature-01 Decrypted row preview — done (2026-06-09)

**What changed.** `HistoryQuery.recent(...)` now fills `HistoryRow.preview` with a
short decrypted snippet instead of `""`. New `private static` helpers in
`Sources/CopyNestCore/Storage/HistoryQuery.swift`: `shouldMaskPreview(...)` (the
skip gate) and `previewText(...)` (fetch + decrypt + normalize). Detail in
`feature-01-decrypted-row-preview-detailed.md`. Tests:
`Tests/CopyNestCoreTests/HistoryQueryPreviewTests.swift` (12 cases). Suite 36 → 48,
all green. No source change beyond `HistoryQuery.swift`; no UI change needed
(`HistoryRowView` already renders `row.preview` and masks credentials).

**Key decisions / invariants later plans must respect.**
- **Mask-before-decrypt is the central invariant.** Credential rows still have a
  fully decryptable text payload, so the gate (`primaryType == .credential` OR
  `redacted` OR any `isCredentialShape` label) runs before any SELECT/decrypt.
  Any future code that reads payloads for display must keep this ordering.
- **Preview text is in-memory only.** No cleartext column, no logging of content.
  FTS5 (feature-03) must follow the same rule: index in memory, never persist
  decrypted text.
- **Text UTI is `public.utf8-plain-text`.** Payload `uti` column = the raw
  pasteboard type. The preview reads only the plain-text payload; rtf/html/image
  payloads are never opened for preview (locked in by `testMultiUtiItemPreviewsOnlyPlainText`).
- **AAD on decrypt = `Data(id.uuidString.utf8) + Data(uti.utf8)`**, must byte-match
  `ClipStore.insert`'s seal AAD.
- **For feature-03 (FTS5):** the decrypt + single-line normalization logic in
  `previewText` is the model for building the in-memory index. Search content
  matching currently happens in the view-model over `preview`; FTS5 replaces it.
- **For feature-08 (NL/PII classifier):** SSN/IBAN/email currently preview as
  plaintext because the classifier tags them `Tag`/visible (`isCredentialShape ==
  false`). Tightening that masking policy is feature-08's call, not a preview bug.

**UI review:** deferred to ui-05 (preview pane), the first plan that puts this
preview text on a new visual surface. No new UI here; data-layer behavior is unit-tested.
