# Feature 17 · Secret mask options (length, real size, partial styles)

**Track:** Feature  **Order:** 40.5 (after fix-10, before fix-11 so the memory-hygiene
sweep covers the new fragment strings)  **Status:** Planned  **Depends on:** fix-09
(mask render seam), fix-10 (PopoverLockPolicy, zero-decrypt-locked), feature-01
(no-decrypt preview), feature-05 (lock/reveal gates); relates fix-11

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
