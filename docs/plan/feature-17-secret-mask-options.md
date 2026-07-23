# Feature 17 · Secret mask options (length, real size, partial styles)

**Track:** Feature  **Order:** 40.5 (after fix-10, before fix-11 so the memory-hygiene
sweep covers the new fragment strings)  **Status:** Done* (2026-07-05, user live
pass pending; see Status detail below)  **Depends on:** fix-09
(mask render seam), fix-10 (PopoverLockPolicy, zero-decrypt-locked), feature-01
(no-decrypt preview), feature-05 (lock/reveal gates); relates fix-11

**Status detail:** Done* (2026-07-05). Implemented, then revised the same day on the
owner's call to the "fragments as stored metadata" architecture (see the Detail
revision section): capture-time guarded fragments in v5 `mask_head`/`mask_tail`,
zero display decrypt, panel/strip/popover parity, recording constant 16, glyph cap
= `previewCharBudget` (140). Fable review returned FIX-FIRST; all four findings
fixed (recording/lock hide the detail count line, style-switch purge sequenced +
capture re-checks style after suspension, popover re-feeds on mask-settings
changes, purge failures logged distinctly). 935 tests green. User live pass
pending: Settings ▸ Secret display picker + real-size toggle, partial styles across
panel/quick-strip/popover, count line hidden while recording or locked.

## Why

User request (2026-07-05, "secret fixes" items 6-9 in `docs/prompts/prompts.md`).
Today every masked secret renders the same way: `maskedDisplay`
(`HistoryPanelViewModel.swift:958-974`) emits `.masked(count: min(28, max(8,
row.preview.count)))`, and a credential's preview is empty by design (feature-01
never decrypts it), so credentials always show exactly 8 bullets. The user wants:

1. **Default hidden length 16, not 8.** Eight bullets reads as a short password;
   sixteen matches the neutral "there is a secret here" look.
2. **Opt-in real-size mask.** `123456` renders 6 bullets, `123` renders 3, so the
   user can tell secrets apart by length.
3. **Opt-in partial-identification styles.** A mask-style selector: hide all
   (default), show tail (`••••567`), show head (`1234••••`), show both ends
   (`1234••••6789`), so a specific token can be identified without a full reveal.
4. **Conservative defaults.** Hide-all style, real-size off. Both are deliberate
   disclosures the user must choose.

## Steps

1. **Default length.** Introduce a named default (16) for the hidden-mask length of
   secret-shaped rows and use it wherever the effective count is unknown or hidden
   (credentials with empty previews today hit `max(8, 0)`). Keep the 28 cap. Pure
   change in the `maskedDisplay`/`detailDisplay` layer, unit-tested.
2. **Settings.** `AppSettings` gains `secretMaskStyle` (enum: `hideAll` default,
   `showTail`, `showHead`, `showEnds`) and `showRealSecretSize` (bool, default
   false). Older settings blobs must decode to the defaults (existing tolerant
   decode pattern + tests). Settings UI: a "Secret display" group in the Security
   section with a style picker (rendered previews as static samples, never a real
   clip) and the real-size toggle.
3. **Real-size mask.** When `showRealSecretSize` is on, the bullet count equals the
   secret's character count (still capped at 28). The count source for credentials
   is a detail-phase decision (see Needs): a stored character-count column written
   at capture is the recommendation; a NULL count (older rows) falls back to the
   default length.
4. **Partial styles.** Extend the display type so `.masked` can carry head/tail
   fragments plus a bullet count; `MaskedBlocks` (`RowAppearance.swift:58-72`)
   renders fragment + bullets + fragment in one monospaced run. Length rule: with
   real-size OFF the total rendered length is always the default 16, fragments
   included (e.g. `1234` + 8 bullets + `6789`); with real-size ON the bullet count
   is the real count minus the visible characters. Short-secret guard: fragments
   render only when at least 4 characters stay masked AND no more than half the
   secret becomes visible; otherwise the row falls back to hide-all. Never render
   all characters of a secret outside the sanctioned reveal path.
5. **Gating.** Fragments are plaintext and follow the existing mask precedence:
   recording mask beats everything, locked (VM or PopoverLockPolicy) means plain
   bullets only, and the popover keeps full-mask rendering in v1 (fragments are a
   panel/detail surface; the popover's zero-decrypt-when-locked posture from fix-10
   stays untouched). Fragment strings are computed on demand, never cached, and
   are covered by the fix-11 wipe audit.
6. **Tests first** for: the 16 default, real-size counts (6 -> 6, 3 -> 3, cap 28),
   each style x real-size combination, the short-secret fallback, the
   locked/recording precedence, and settings decode defaults.

## Needs

- No new permissions. Security-sensitive: this feature deliberately discloses
  secret length and/or fragments, so every disclosure is opt-in and defaults off
  (CLAUDE.md §6 concealed-by-default).
- **Detail-phase decisions:**
  - Character-count source for credentials: a `char_count` metadata column written
    at capture (recommended: AES-GCM ciphertext length already reveals plaintext
    byte length, so a count column adds little; still record the trade-off and
    confirm against the feature-10 metadata-encryption follow-up), versus
    decrypt-to-count at query time (violates the feature-01 no-decrypt preview
    invariant, not recommended).
  - Fragment source: decrypt-on-render behind the existing unlocked-panel gates
    (recommended; never store fragments as plaintext at rest), including exactly
    where the decrypt happens so `HistoryQuery`'s no-decrypt shape survives.
  - Exact fragment widths per style (user examples: tail 3, head 4, ends 4+4).
- Invariants to hold: no fragment or count in logs/notices; a locked surface never
  shows fragments or real counts; the reveal auth gate is unchanged (partial
  display is identification, not reveal); popover stays zero-decrypt when locked.

## Find the detail

- `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift:958-1001`
  (`maskedDisplay`, `detailDisplay`, `RowDisplayText`)
- `Sources/CopyNestUI/Panel/RowAppearance.swift:58-72` (`MaskedBlocks`)
- `Sources/CopyNestCore/` capture path for the char-count column (detail phase);
  `AppSettings` decode pattern and its tests
- fix-10's `PopoverLockPolicy`; `docs/plan/fix-11-plaintext-memory-hygiene.md`
- User examples: `docs/prompts/prompts.md` items 6-9 (lines 455-458)

## Done when

- Hidden masks render 16 bullets by default; real-size and partial styles work
  exactly per the length rules above, each opt-in, defaults hide-all + off.
- A locked or recording surface never shows a fragment or a real count; the
  short-secret guard is unit-pinned; older settings blobs decode to defaults.
- `swift build` + `swift test` green.

## Detail (2026-07-05)

Verified at HEAD 9cdfde1 (fix-10 landed). All plan anchors hold; exact lines below.

### Decision 1: character count comes from a `char_count` column

- **Column:** `char_count`, nullable INTEGER on `items`. Migration `"v4"`, same
  shape as v2's `file_name` (`ClipStore.swift:69-73`): `db.alter(table: "items")
  { t.add(column: "char_count", .integer) }`. The `registered` list at
  `ClipStore.swift:98` gains `"v4"` (it feeds the "Database migrated" log line).
- **Written at capture, not at insert.** `CaptureCoordinator.handle()` computes it
  next to `hasPlainText` (`CaptureCoordinator.swift:262`): decode the
  `PasteboardUTI.utf8PlainText` ref's data to String and take `.count` (characters,
  not bytes; nil when the clip has no plain-text rep, e.g. image-only). It rides a
  new `ClipItem.charCount: Int?` field (next to `fileName`, `ClipItem.swift:28`,
  default nil) and `ClipStore.insert` (`ClipStore.swift:112-134`) adds the column to
  the INSERT. `HistoryRow` gains `charCount: Int?` and `recent()`'s SELECT
  (`HistoryQuery.swift:156-157`) adds `char_count`; that is a metadata read, the
  no-decrypt shape of `recent()` is untouched.
- **NULL semantics:** nil or <= 0 renders the default hidden 16, even with
  real-size on. No backfill migration for old rows.
- **Reclassify backfills.** `reclassifyAsCredential` (`ClipStore.swift:329-344`)
  computes `char_count` inside its write transaction when it is NULL, by decrypting
  the plain-text payload once and taking `.count` (promote `HistoryQuery.
  decryptPreviewText` to internal, the `decodeLabels` precedent at
  `HistoryQuery.swift:121-123`). The row's `preview` is NOT a valid source: it is
  capped at 140 chars and whitespace-collapsed (`previewCharBudget`,
  `HistoryQuery.swift:118, 461-479`), so its count lies for long or multiline text.
  The decrypt is legitimate here: at entry the row is still non-secret (its
  plaintext was previewable a moment earlier), it is one transient count inside the
  transaction, and it is a write-side metadata fix, not a render path, so the
  feature-01 "never decrypt to render a masked row" invariant holds.
- **feature-10 confirmed:** `char_count` is plaintext at rest until SQLCipher,
  deliberately, same posture as `byte_size`. The incremental leak is near zero:
  `items.byte_size` and `payloads.byte_size` already sit unencrypted, and AES-GCM
  ciphertext length equals plaintext length, so a disk attacker already reads exact
  byte length; `char_count` only adds bytes-vs-characters resolution for non-ASCII.

### Decision 2: fragments are computed in Core, held briefly in the VM

- **Core computes, plaintext never leaves the actor.** New
  `HistoryQuery.maskFragments(for: UUID, style: SecretMaskStyle, now: Date) async
  throws -> MaskFragments?`: expiry gate (`notExpiredCondition`, same as
  `revealContentBypassingMask` at `HistoryQuery.swift:344-353`), then
  `decryptPreviewText`, then the pure `SecretMaskPolicy.fragments(text:style:)`
  slices head/tail and applies the guard. Only the fragment substrings (and the
  real count for the bullet math) cross the actor boundary; the full string is a
  local discarded at return.
- **Call path:** after `reload()` lands rows, the VM kicks one task when
  `settings.secretMaskStyle != .hideAll && !isLocked && !isMaskedForRecording`,
  fetching fragments for the visible secret-shaped rows into a new
  `@Published private(set) var maskFragments: [UUID: MaskFragments]`. Not
  recomputed per render: SwiftUI's render is synchronous, so a per-render decrypt
  is impossible anyway, and a map keeps it one decrypt per row per load.
- **Lifecycle (fix-11 handoff):** wiped everywhere `revealedContent` is wiped:
  `wipeInMemoryPlaintext()` (`HistoryPanelViewModel.swift:367-380`),
  `panelDidHide()` (`:826-828`), the reload orphan filter (`:772-774`),
  `moveToSecure` (`:515`), plus two new triggers: the recording mask flipping on
  and the style setting returning to `hideAll`. fix-11's audit covers this map as
  a named member of the wipe list.
- **Popover stays fragment-free:** `MenuBarPopoverContent.swift:156` calls
  `maskedDisplay(for:isMasked:)` with no fragment argument and keeps doing so; the
  popover also ignores real-size and always renders the default-16 mask for masked
  rows. Its locked posture (PopoverLockPolicy LIMIT 0, zero decrypts) is untouched.

### Decision 3: widths, guard, and length rules

- **Widths (user's exact examples):** tail = 3, head = 4, ends = 4 + 4.
- **Guard formula**, on real count n and visible v: fragments render only when
  `n - v >= 4` AND `v <= n / 2` (integer division). Effective minimum lengths:
  tail n >= 7, head n >= 8, ends n >= 16. A failed guard falls back to hide-all
  RENDERING only; the real-size count rule still applies (a 3-char secret with
  real-size on and tail style renders 3 plain bullets).
- **Real-size off:** total rendered length is always exactly 16, fragments
  included (user item 8's parenthetical): hideAll = 16 bullets, tail = 13 bullets
  + 3 chars, head = 4 chars + 12 bullets, ends = 4 + 8 bullets + 4.
- **Real-size on:** total rendered = `min(n, 28)`, bullets = total - v; hideAll
  renders `min(n, 28)` bullets. n = 0 or nil falls back to the default 16.
- The guard runs on the decrypted text's real count inside `SecretMaskPolicy`
  (authoritative even when `char_count` is NULL). Real-size WITHOUT fragments
  never decrypts; it reads only the column.

### Decision 4: settings and RowDisplayText shape

- **Enum:** `public enum SecretMaskStyle: String, Codable, CaseIterable, Sendable
  { case hideAll, showTail, showHead, showEnds }` in `Settings.swift`, plus
  `AppSettings.secretMaskStyle` (default `.hideAll`) and
  `AppSettings.showRealSecretSize` (default false).
- **Decode:** the existing `decodeIfPresent ?? fallback` pattern
  (`Settings.swift:88-114`), with one deliberate deviation for the enum key: use
  `(try? c.decode(SecretMaskStyle.self, forKey:)) ?? .hideAll` so an unknown raw
  value from a future blob degrades to the conservative default instead of
  throwing the WHOLE settings decode away (which would reset every security
  setting). Pin with a test; note the deviation from `rowDensity`'s stricter line.
- **RowDisplayText:** `.masked(count:)` becomes `.masked(MaskSpec)` where
  `public struct MaskSpec: Equatable, Sendable { var bulletCount: Int; var head:
  String?; var tail: String? }`, plus a `static func masked(count: Int) ->
  RowDisplayText` factory so existing construction sites and test expectations
  (`.masked(count: 8)`) keep compiling. Pattern-match sites break on purpose, a
  compiler-forced sweep of every surface: `HistoryRowView.swift:231-232`,
  `QuickStripView.swift:131-132`, `DetailPaneView.swift:64-65`,
  `MenuBarPopoverContent.swift:156-157` (popover and strip pass no fragments, so
  their spec always has nil head/tail).
- **Shim signatures:** `maskedDisplay(for:isMasked:revealedText:realSize:fragments:)`
  with defaults preserving every current caller; `charCount` comes off the row.
  `detailDisplay` gains the same plus `realCount: Int?` (ItemDetail carries no
  count; the VM passes the selected row's `charCount`). The detail's masked
  constant moves 12 -> 16, one shared `SecretMaskDefaults.hiddenCount = 16` named
  constant for both shims.
- **MaskedBlocks** (`RowAppearance.swift:58-72`) renders `head + bullets + tail`
  as one monospaced Text run, keeping the `glyph` constant.
- **Settings UI:** a "Secret display" group in the Security section: a style
  picker rendering four static sample strings built from a hard-coded literal
  (never a real clip), and the "Show real secret length" toggle.

### Decision 5: interaction matrix

- **Recording** (`isMasked == true`): the first branch returns plain bullets only
  and never consumes fragments or `charCount`. The clamp floor rises with the
  default: both `.masked` branches in `maskedDisplay` become
  `min(28, max(16, preview.count))` (non-secret rows keep the preview-derived
  clamp; secrets' empty previews land on 16).
- **Locked:** three layers. The panel lock screen renders no rows; the fragment
  fetch is gated on `!isLocked`; `wipeInMemoryPlaintext()` empties the map. The
  popover under `PopoverLockPolicy` fetches zero rows, so there is nothing to
  fragment.
- **Revealed (fix-09 single reveal):** precedence order is unchanged: recording
  beats revealed beats masked-with-fragments. A revealed row shows full text; on
  re-mask its fragments render again (strictly less disclosure than the reveal
  that just ended).
- **Redacted non-credential rows:** the "preview is available in plaintext"
  premise is false at HEAD: `shouldMaskPreview` (`HistoryQuery.swift:447-456`)
  returns true for `redacted`, so `previewText` yields `""` for them exactly as
  for credentials. Decision: partial styles apply uniformly to every masked-shape
  row (`isSecretShaped` is the one gate), and fragments always come from the gated
  `maskFragments` decrypt, never from `row.preview`. One rule, one gate, no drift.
- **PII rows** (`.personalInfo`, `isCredentialShape == false`): not masked, plain
  preview renders as today; mask styles never touch them.
- **Search/FTS:** untouched. `indexableEntries` (`HistoryQuery.swift:392-418`)
  still skips every masked-shape row; fragments exist only in the VM map and the
  render layer; `highlightedPreview` only ever receives the `.text` branch.
  `char_count` is SELECTed in `recent()` only and never written to any index.
- **Logs/notices:** never log a fragment or a count; the reveal log precedent
  (`HistoryPanelViewModel.swift:462-464`, fact only) is the ceiling. Amended by
  fix-27: the original "or a style value" clause here contradicted the shipped
  code. The style VALUE is logged, because feature-16 logs every settings-field
  change and a style name is configuration metadata, not content. Fragments and
  counts stay unloggable (see `Settings.changeMessages`).

### Verified anchors (HEAD 9cdfde1)

- `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`: `RowDisplayText` 940-947,
  `maskedDisplay` 958-974, `isSecretShaped` 989-992, `detailDisplay` 1001-1009;
  reveal path (`toggleReveal` -> `revealContentBypassingMask`) 435-466; wipe sites
  367-380, 772-774, 826-828; `moveToSecure` 510-519.
- `Sources/CopyNestUI/Panel/RowAppearance.swift:58-72` (`MaskedBlocks`).
- `Sources/CopyNestCore/Storage/ClipStore.swift`: migrations 34-98 (v2 `file_name`
  pattern 69-73, registered list 98), `insert` 105-168, `reclassifyAsCredential`
  329-344.
- `Sources/CopyNestCore/Storage/HistoryQuery.swift`: `recent` SELECT 156-157,
  `revealContentBypassingMask` 344-353, `indexableEntries` 392-418,
  `shouldMaskPreview` 447-456, `previewText`/budget 118, 461-479.
- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift`: `hasPlainText` 262,
  `ClipItem` build 305-318.
- `Sources/CopyNestCore/Models/ClipItem.swift:28` (`fileName`, the new field's
  neighbor); `Sources/CopyNestCore/Models/Settings.swift:88-114` (tolerant decode).
- `Sources/CopyNestCore/Security/PopoverLockPolicy.swift:14-24`.
- Switch sites: `HistoryRowView.swift:231-232`, `QuickStripView.swift:131-132`,
  `DetailPaneView.swift:64-65`, `MenuBarPopoverContent.swift:156-157`.

### Test seams

- Pure functions: `maskedDisplay`/`detailDisplay`, `SecretMaskPolicy.fragments`
  (guard table), MaskSpec totals per style x real-size.
- Existing tests to update: `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift`
  618-660 (`testMaskedDisplayCountClamped` pins `min(28, max(8, ...))`, becomes 16)
  and 840-855 (detail constant 12 -> 16);
  `Tests/CopyNestUITests/HistoryPanelLockTests.swift` 660-710 (`.masked(count: 8)`
  expectations).
- Store: `Tests/CopyNestCoreTests/ClipStoreTestCase.swift` harness for the v4
  migration, charCount insert -> `recent()` round-trip, reclassify backfill.
- Capture: `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift` FakePasteboard/
  FakeStore (1330-1478) pin `ClipItem.charCount` set for text, nil for image.
- Settings: new `AppSettingsSecretMaskTests` mirroring
  `Tests/CopyNestCoreTests/AppSettingsMenuRecentTests.swift` (older blob ->
  defaults, round-trip, unknown enum raw -> `.hideAll`).
- Popover: `Tests/CopyNestUITests/MenuBarPopoverModelTests.swift` `display(for:)`
  helper (58-67) pins "popover masked rows stay plain default bullets".
- VM lifecycle: `HistoryPanelLockTests.makeVM` (163) + `insertCredentialItem`
  (222) pin the fragment-map wipe on lock/hide/recording.

### Plan-step changes

- Step 1: the floor raise 8 -> 16 applies to BOTH `.masked` branches (recording
  clamp included) and the detail constant moves 12 -> 16 via one shared named
  default.
- Step 2: the enum key decodes per-key tolerantly (`try?` + fallback), a noted
  deviation from the throwing `decodeIfPresent` line, so a future style value
  cannot reset the whole settings blob.
- Step 3 gains the concrete plumb: v4 migration + `ClipItem.charCount` +
  `HistoryRow.charCount` + insert/SELECT columns + the reclassify backfill;
  real-size alone never decrypts.
- Step 4: `.masked` payload becomes `MaskSpec` with a `masked(count:)` factory;
  four view switch sites update under compiler force.
- Step 5: the fragment map on the VM plus `HistoryQuery.maskFragments` in Core;
  extending the wipe list (including the two new triggers) is an explicit fix-11
  handoff item.
- New sub-step under step 3: update the `registered` migration list at
  `ClipStore.swift:98`.

## Detail revision (2026-07-05): fragments as stored metadata

Three owner decisions revise the Detail section above: (1) partial-style fragments are
computed at CAPTURE time (plaintext already in hand) and stored as plaintext metadata
columns next to `char_count`; display reads metadata only, no display-time decrypt; the
at-rest trade-off is accepted until SQLCipher (feature-10). (2) The menu popover follows
the SAME mask rules as the panel (fragments + real size), compatible with its
zero-decrypt posture because fragments are metadata. (3) The hardcoded 28-glyph cap
dies; with real size on, long runs are cut by the same mechanism that truncates any long
row text. The decisions below are BINDING and describe the TARGET state. The working
tree already contains the first (decrypt-on-render) implementation plus partial
follow-up edits; anything in R5's delete list must go even if half-built. Line anchors
are to the current uncommitted tree on top of HEAD f458980.

### Supersession map

- Detail Decision 1 (`char_count`, migration v4): stands unchanged.
- Detail Decision 2 (Core decrypt-on-render, VM fragment map): replaced by R2/R3/R5/R6.
- Detail Decision 3 (widths tail 3 / head 4 / ends 4+4, guard formula): stands; the
  length rules are amended by R6 (cap removed, recording renders a constant).
- Detail Decision 4 (settings enum, `MaskSpec`, shims, `MaskedBlocks`, settings UI):
  stands, minus `maxTotalCount`; `MaskedBlocks` gains the R6 lineLimit rule.
- Detail Decision 5 (interaction matrix): stands, except the popover AND the strip now
  render fragments (R7), the recording branch renders the constant 16 (R6), and every
  wipe-trigger row about the map is void (the map no longer exists).

### R1: schema, migration v5

1. Two nullable TEXT columns on `items`: `mask_head` and `mask_tail`. Migration `"v5"`,
   same alter shape as v4 (`ClipStore.swift:98-103`); the `registered` list at
   `ClipStore.swift:108` becomes `["v1", "v2", "v3", "v4", "v5"]`.
2. NULL semantics: NULL = no stored fragment on that side; both NULL = every partial
   style renders hide-all for that row. Never write `""`; the write policy emits nil,
   and render treats an empty string as nil defensively.
3. `ClipItem` gains `maskHead: String?` / `maskTail: String?` (default nil, next to
   `charCount`); `ClipStore.insert` (`ClipStore.swift:114`) adds both columns.
   `HistoryRow` gains the same two fields (default nil) and `recent()`'s SELECT
   (`HistoryQuery.swift:162`) adds them. Still a metadata read; `recent()` stays
   no-decrypt.
4. `char_count` and the mask columns are always written by the same statement (insert,
   bump, reclassify), so they cannot drift. Render treats fragments with a NULL
   `char_count` as absent (defensive; unreachable through the write path).

### R2: write policy at capture, shape (b) bounded by the combined guard

1. Chosen shape: (b) guarded superset, with one binding correction that designs out the
   short-string head+tail overlap: the stored PAIR must itself pass the short-secret
   guard on COMBINED width (`n - (head + tail) >= 4` AND `head + tail <= n / 2`), never
   each side independently. Justification: the owner repeatedly pushed cross-surface and
   cross-setting consistency, and (b) makes style switches retroactive for the common
   long-token case without a backfill decrypt. Uncorrected (b) would store head4+tail3
   on an 8-char secret, leaving 1 character masked with the ends recoverable by overlap;
   the combined guard keeps every stored row inside the same disclosure bound a single
   legal style could reach.
2. One pure function is the whole policy:
   `SecretMaskPolicy.storedFragments(text: String, style: SecretMaskStyle) -> MaskFragments?`.
   Write table (n = character count):
   - `hideAll`: nil (NULL/NULL). Default users get zero at-rest exposure.
   - any partial style, n >= 16: head4 + tail4 (the superset; serves all three partial
     styles retroactively; combined guard holds: 8 visible <= n/2, >= 8 masked).
   - 8 <= n < 16: the superset breaches the combined guard, so storage narrows to the
     ACTIVE style's own post-guard output: `showHead` stores head4; `showTail` stores
     tail3; `showEnds` stores nothing (its own guard fails below 16).
   - n == 7: `showTail` stores tail3; the other styles store nothing.
   - n < 7: nothing (guard).
3. Fragments are written ONLY for secret-shaped rows: `committedType == .credential ||
   outcome.rule == .storeMasked` (the same predicate as `maskedDisplay`'s
   `row.redacted || .credential` branch). A previewable row never gets fragments:
   previews are decrypted per query, not stored, so fragment columns on non-secret rows
   would be NEW at-rest plaintext. PII rows are not secret-shaped and never qualify.
4. Computed in `CaptureCoordinator.handle()` next to `charCount`
   (`CaptureCoordinator.swift:266`) from the already-decoded `text` local, using the
   live `settings.secretMaskStyle`. Image-only clips have no text: NULL/NULL.

### R3: dedupe-bump refresh and backfill channels

1. `touchLastSeen` becomes
   `touchLastSeen(hash: Data, charCount: Int?, maskHead: String?, maskTail: String?)`
   on `ClipStoring`, `ClipStore` (`ClipStore.swift:231`), and the test FakeStore: one
   UPDATE setting `last_seen_at`, `char_count`, `mask_head`, `mask_tail`, values from
   the SAME `storedFragments` call the insert path uses. A bump under `hideAll` writes
   NULLs (purge-by-bump); under a partial style it backfills or refreshes. This is the
   mandatory refresh channel: the re-copy has plaintext in hand, so an old row catches
   up with the current style for free.
2. Manual-escalation edge, accepted: a row the user moved to Secure while its content
   classifies non-secret gets NULLed mask columns on a later bump of identical content
   (the incoming copy computes non-secret-shaped, R2.3). Failure direction is less
   disclosure (hide-all render); pin with one comment at the UPDATE, no special case.
3. `reclassifyAsCredential` gains `style: SecretMaskStyle = .hideAll`
   (`ClipStore.swift:339`; the one caller at `AppDelegate.swift:1033` passes
   `settings.secretMaskStyle`). Inside the existing write transaction it decrypts once
   when `char_count` IS NULL OR (style is partial AND both mask columns are NULL), then
   writes `char_count` + `storedFragments` output together with `primary_type`. Fill
   only when NULL, never refresh non-NULL columns (same posture as the char_count
   backfill; the legitimacy argument in the existing comment carries over verbatim).
4. Reveal / paste opportunistic backfill: DEFERRED. Those decrypts run in `HistoryQuery`
   read paths; writing from a read path breaks the read/write split for a marginal
   gain the bump channel already covers.
5. No mass backfill on `hideAll` -> partial: old rows render hide-all until a bump,
   reclassify, or fresh capture touches them.

### R4: style-change purge

1. New `ClipStore.clearMaskFragments()` (NOT on `ClipStoring`; same reasoning as
   `reclassifyAsCredential`): `UPDATE items SET mask_head = NULL, mask_tail = NULL
   WHERE mask_head IS NOT NULL OR mask_tail IS NOT NULL`.
2. Trigger: `AppDelegate.update(settings:)` (the single persist choke point,
   `AppDelegate.swift:101`), gated by the pure predicate
   `SecretMaskPolicy.purgesStoredFragments(old:new:)` which is true exactly when
   `old != .hideAll && new == .hideAll`. Fire-and-forget Task; log fact-only ("Mask
   fragments cleared"), never a count or content.
3. Partial-to-partial switches do NOT purge: every stored pair was guard-legal at write,
   render derives only the new style's slice (R6), and keeping columns makes
   switch-back lossless. New captures follow the new style.
4. `hideAll` -> partial changes nothing at rest (R3.5).

### R5: deletions (the display-time decrypt path dies)

Delete, even where the tree only half-built the replacement:

1. `HistoryQuery.maskFragments(for:style:now:)` (`HistoryQuery.swift:368-378`), whole
   method, and `Tests/CopyNestCoreTests/HistoryQueryMaskFragmentsTests.swift` with it
   (coverage moves to the capture/store side, R9).
2. In `HistoryPanelViewModel.swift`: the `@Published maskFragments` map (:45),
   `fragmentsTask` (:157-159), `refreshMaskFragments()` (:835-859) and its `reload()`
   call (:826), the reload orphan filter for the map (:816-818), the `panelDidHide`
   map wipe and task cancel (:905, :909), the `wipeInMemoryPlaintext` entries (:397,
   :402), the `isMaskedForRecording` didSet trigger (:67-75, revert to a plain
   property), settings didSet trigger 2 (:121-126), and the `moveToSecure` per-row nil
   (:542). Fragments are now ordinary row metadata: the existing `allRows`/`rows` clear
   on lock already drops them with everything else.
3. `MaskFragments.realCount` and `secretMaskSpec`'s "fragments.realCount wins" branch
   (:1054-1056): the column is the only count source now; capture writes both in one
   statement so there is nothing more authoritative at render.
4. `SecretMaskDefaults.maxTotalCount` (:1021) and every `min(..., 28)` use (:1060,
   :1101); the tests pinning 28 in `SecretMaskSpecTests.swift` and the map-lifecycle
   pins in `HistoryPanelLockTests.swift` / `HistoryPanelViewModelTests.swift`.
5. The popover "stays fragment-free" carve-out (comment + behavior,
   `MenuBarPopoverContent.swift:173-177`) and the strip's "never fragments" carve-out
   (`QuickStripView.swift:133-134`): one rule on every surface now.
6. KEEP, repurposed: `MaskFragments` (head/tail pair only) and `SecretMaskPolicy`
   (still pure, still decrypt-free, still unit-tested; `fragments(text:style:)` is
   absorbed into `storedFragments`, and R6 adds `renderFragments`). KEEP `charCount(
   for:)` / `detailRealCount` (:796-804): the detail pane still needs the count.
7. fix-11 scope change: fix-11 no longer covers a VM fragment map, its wipe sites, or
   any fragment fetch task (none exist). It still covers the capture-side transient
   `text` local (which now also feeds `storedFragments`), reclassify's transient
   decrypt, `revealedContent`, detail bodies, the search needle, and thumbnails.
   Fragments AT REST move to feature-10 (SQLCipher) scope.

### R6: render path and the cap removal

1. One derive, pure, in Core:
   `SecretMaskPolicy.renderFragments(style:head:tail:charCount:) -> MaskFragments?`.
   Table: `hideAll` -> nil; `showHead` -> the stored head; `showTail` -> the LAST 3
   characters of the stored tail (tail3 is a suffix of tail4, so both stored widths
   serve it); `showEnds` -> head and tail only when BOTH are present (true only for
   rows stored at n >= 16). Treats `""` as nil, returns nil when `charCount` is nil,
   and re-checks the combined guard against `charCount` before returning (defensive
   against legacy or tampered columns).
2. VM helper `rowMaskFragments(_ row: HistoryRow) -> MaskFragments?` wraps
   `renderFragments` with the row's columns and `settings.secretMaskStyle`, returning
   nil when `isLocked || isMaskedForRecording` (defense in depth; the shim's recording
   branch ignores fragments anyway). The panel list, the strip, and the detail pane all
   feed from it; `HistoryPanelView` passes it where it passed the map lookup.
3. Shim signatures unchanged: `maskedDisplay(for:isMasked:revealedText:realSize:
   fragments:)` and `detailDisplay(...)` keep their parameters; only the SOURCE of
   `fragments` changes from the map to row columns. `secretMaskSpec(realSize:charCount:
   fragments:)` keeps its signature; internally `realCount = charCount ?? 0`.
4. Cap replacement, binding: delete `maxTotalCount`; promote `HistoryQuery.
   previewCharBudget` (140, `HistoryQuery.swift:123`) to `public static let` and use it
   as the glyph-run bound: real-size ON total = `min(charCount, HistoryQuery.
   previewCharBudget)`, bullets = total - visible. The same budget that caps every text
   preview; no new constant. Real-size OFF stays exactly `hiddenCount` 16 total,
   fragments included.
5. Ellipsis: native truncation only, never an appended "…" character. `MaskedBlocks`
   (`RowAppearance.swift:60-77`) already carries `lineLimit` + `truncationMode(.tail)`;
   keep that (the mid-flight edit is blessed as target). Each call site passes the same
   lineLimit as its own `.text` branch: list row `metrics.previewLineLimit`, strip 2,
   popover 2, detail pane nil (its run is bounded at 140 by R6.4 anyway). SwiftUI draws
   the trailing ellipsis exactly when the run overflows, matching long text rows.
6. Recording branch: `maskedDisplay`'s `isMasked` branch (:1101) becomes the CONSTANT
   `.masked(count: SecretMaskDefaults.hiddenCount)` for every row, dropping
   `min(28, max(16, preview.count))`: zero on-air length signal, harmonized with
   `detailDisplay`'s recording branch, and it kills the last 28 use.
7. Detail pane count line: YES, bind it. A "N characters" line in the masked-body
   metadata area, rendered only when `settings.showRealSecretSize && charCount != nil`;
   pure helper `secretCharCountLine(charCount:realSize:) -> String?` next to
   `secretMaskSpec`. It compensates for the truncated glyph run on long secrets.

### R7: popover parity

1. `MenuBarPopoverModel` gains `secretMaskStyle: SecretMaskStyle = .hideAll` and
   `showRealSecretSize: Bool = false`. `MenuBarController.updateState`
   (`MenuBarController.swift:80`) gains both parameters, fed from `self.settings` in
   `AppDelegate.refreshMenuBarCount` (`AppDelegate.swift:459-485`), same as
   `screenshotCaptureEnabled`.
2. `clipPreview` (`MenuBarPopoverContent.swift:173`) routes through the same shim:
   `maskedDisplay(for: row, isMasked: model.isMaskedForRecording, realSize:
   model.showRealSecretSize, fragments: SecretMaskPolicy.renderFragments(style:
   model.secretMaskStyle, head: row.maskHead, tail: row.maskTail, charCount:
   row.charCount))`; its `MaskedBlocks` gains `head`/`tail` and `lineLimit: 2` (R6.5).
3. Lock and recording gating, no new gates: the locked feed stays `PopoverLockPolicy`
   LIMIT 0, so a locked popover never holds a row, columns included; the recording
   gate is the shim's first branch (`isMasked` wins and never consumes fragments), so
   while recording the popover renders the constant hide-all exactly like the panel.
   Both are pinned by tests (R9.6) rather than a popover-local gate. The popover window
   is already capture-excluded through `ScreenCapturePolicy`
   (`MenuBarController.swift:198-205`); nothing to add.

### R8: security posture (input for the docs pass)

1. At-rest exposure: with a partial style active, `items.mask_head` (<= 4 chars) and
   `items.mask_tail` (<= 4 chars) hold plaintext characters of secret-shaped clips.
   Worst case 8 characters for a secret of >= 16 chars; 4 for 8..15 (head style); 3 for
   tail style at >= 7; nothing below 7, nothing under `hideAll` (the default), nothing
   for previewable or PII rows. Invariant, enforced at write and re-checked at render:
   at least 4 characters always stay masked AND at most half the secret is ever stored
   or shown.
2. feature-10 note: `mask_head`/`mask_tail` join `char_count`/`byte_size` in the
   metadata set SQLCipher will cover; until then they are the only secret-derived
   plaintext at rest, and they exist only under an explicit opt-in style.
3. Panic wipe: verified. Fragments live on `items`, so `deleteAll`
   (`ClipStore.swift:287`), `delete(id:)`, `purgeExpired`, and `enforceCapacity`
   destroy them with the row; `clearMaskFragments` (R4) covers style downgrade without
   deletion.
4. "Plaintext never leaves the device": unaffected; the columns are on-device SQLite
   metadata. Binding constraint on the future sync plan (feature-12): `mask_head`,
   `mask_tail`, and `char_count` are device-local and MUST be excluded from any sync
   payload; a syncing device re-derives them locally if it wants them.
5. Never index, log, or notice a fragment: the mask columns stay out of
   `indexableEntries`, FTS, and every log line; the R4 purge log is fact-only.

### R9: tests to require

1. `Tests/CopyNestCoreTests/SecretMaskPolicyTests.swift` (rewrite): the
   `storedFragments` write table per style at n = 6, 7, 8, 15, 16; `hideAll` always
   nil; the combined-guard pin (no stored pair ever leaves fewer than 4 masked or shows
   more than half, the short-secret near-whole failure mode); the `renderFragments`
   derive table (tail3-from-tail4, missing-side nil, guard re-check, `""` as nil, nil
   charCount); `purgesStoredFragments`.
2. `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift`: insert carries mask columns
   only for secret-shaped rows under a partial style; `hideAll` stores NULLs; a
   previewable text row stores NULLs even under a partial style; image-only stores
   NULLs; dedupe bump refresh (second copy after a style change backfills; second copy
   under `hideAll` NULLs them), via the FakeStore recording the new `touchLastSeen`
   arguments.
3. `Tests/CopyNestCoreTests/ClipStoreMaskFragmentsTests.swift` (new): v5 applies;
   insert -> `recent()` round-trips `maskHead`/`maskTail`; `touchLastSeen` writes and
   NULLs the columns; `clearMaskFragments` purges every row; `deleteAll` destroys rows
   carrying fragments (the panic-wipe pin).
4. `Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift`: reclassify with a partial
   style backfills fragments + char_count in one transaction; with `hideAll` leaves
   them NULL; non-NULL columns are not refreshed.
5. `Tests/CopyNestUITests/SecretMaskSpecTests.swift`: cap removal (real-size on,
   charCount 200 -> total 140 = `previewCharBudget`, bullets = 140 - visible);
   real-size off exact 16; nil charCount -> 16; the recording constant;
   `secretCharCountLine` gating.
6. `Tests/CopyNestUITests/MenuBarPopoverModelTests.swift`: popover parity (partial
   style + real size renders the same `MaskSpec` as the panel shim for the same row);
   recording -> constant 16, no fragments; locked -> placeholder (existing pins stand).
7. `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` /
   `HistoryPanelLockTests.swift`: drop the map-lifecycle pins (R5.4); add
   `rowMaskFragments` returns nil when locked or recording.
8. `Tests/CopyNestCoreTests/AppSettingsSecretMaskTests.swift`: unchanged (decode
   defaults already pinned).

## Withdrawal amendment (fix-25, 2026-07-22)

Everything above describes what this feature actually shipped, unchanged. This
section records a later reversal, not a correction of the history above.

The "opt-in real-size mask" (Why item 2, Steps 1-6's real-size branches, R6.7's
detail-pane count line, `AppSettings.showRealSecretSize`, and every other render
path that turned a secret's length into a visible bullet count or a "N
characters" caption) was withdrawn by `docs/plan/fix-25-remove-real-size-disclosure.md`
on the owner's 2026-07-22 call: a secret's length is metadata the app may store
and use internally, but it must never be disclosed on any surface, gated or not.
`showRealSecretSize` is gone from `AppSettings` (the field-count tripwire drops
33 to 32; an old settings blob with the stale key still decodes, Codable ignores
it), `HistoryQuery.previewCharBudget` is private again, and masked rendering is
now unconditionally the constant `SecretMaskDefaults.hiddenCount` (16) minus the
visible fragment width, on every surface and every style.

The partial-identification styles (Why item 3, R1-R5's stored-metadata
architecture, R6.1-R6.6's render path, R7's popover parity) are NOT affected:
`mask_head`/`mask_tail`, the guarded write/render split, and the style picker
all stand exactly as this file describes them. `char_count` also stands
unchanged as a stored column (Decision 1, R1.4): fix-25 only cut its display
path, not its storage or its use as `SecretMaskPolicy.renderFragments`'
defensive short-secret-guard input.

## Launch reconciliation addendum (fix-26, 2026-07-22)

`docs/plan/fix-26-fragment-purge-launch-reconcile.md` added a self-healing
backstop for R4's style-change purge: on every bootstrap, if the active style
is hide-all, `SecretMaskPolicy.reconcileStoredFragmentsAtLaunch` re-runs
`clearMaskFragments()` unconditionally, so a purge that threw or never ran
before the app quit no longer leaves fragments at rest indefinitely.
