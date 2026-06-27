# Feature 14 · Move to Secure (reclassify a clip as a secret)

**Track:** Feature  **Order:** 14  **Status:** Done (2026-06-28; `ClipStore.reclassifyAsCredential` one atomic metadata UPDATE, no re-encryption, one-way, credential-TTL-from-now, search-index drop; `HistoryPanelViewModel.moveToSecure` seam for ui-17; 731 tests green, reviewed with the OCR-re-index and detail-staleness leaks fixed)  **Depends on:** none (relates F8 classifier)

## Goal

Let the user reclassify any stored clip to the Secrets category
(`PrimaryType.credential`) after capture, for the secret the automatic classifier
missed (an internal URL, a passphrase the entropy layer let through). A one-way
escalation: it masks the row and applies the credential TTL, in place. This is the
engine behind the (currently hidden) "Move to Secure" row-menu item.

## Steps

1. **Store mutation.** Add `ClipStore.setPrimaryType(_ type: PrimaryType, id: UUID)` —
   `UPDATE items SET primary_type = ? WHERE id = ?`. It touches the `primary_type`
   metadata column only; the ciphertext, nonce, `content_hash` HMAC, and `key_id`
   stay byte-identical (reclassifying is not re-encrypting).
2. **Recompute expiry.** On reclassify to `.credential`, recompute `expires_at` from
   the credential category TTL counted from now (the ui-07 Set-TTL "from now" rule),
   so a secret can't outlive the credential retention. Pinned rows keep their override.
3. **VM intent.** Add `moveToSecure(rowID:)` on `HistoryPanelViewModel` that forwards
   to an `onMoveToSecure` closure (the `onPin` / `onDelete` pattern); the app layer
   owns the store write and the reload.
4. **Reload, don't reorder.** After the write, reload like delete does. Rows order by
   `captured_at` desc, so the item keeps its position, and the reloaded credential row
   comes back with an empty preview (feature-01 never decrypts credentials), matching a
   capture-time secret instead of holding a stale decrypted snippet in memory.
5. Guard: no-op when locked, when the row is already `.credential`, or when the id is gone.

## Needs

No permission, on-device. Reuses `ClipStore`, `PrimaryType`, and the category-TTL map
(`AppSettings.categoryTTLs`). Logs no content (metadata only).

## Find the detail

- `docs/design.md` §6.3 (the "Move to Secure" user-override note), §6.1 retention
- `docs/ui-design.md` §6.4; `docs/ui/ux-design.html` #2 and #6
- code: `Storage/ClipStore.swift` (new `setPrimaryType` + expiry recompute),
  `Panel/HistoryPanelViewModel.swift` (`moveToSecure` intent), and the app-layer
  wiring that owns `onPin` / `onDelete`

## Logging (feature-16)

- Reclassifying a clip to Secret is a security action, so emit one metadata-only
  line through the injected `AppLog` shim (`source: .app`, category `security`,
  `.info`), e.g. `Reclassified a clip to Secret` / `Moved a clip to Secure`.
  feature-16 forward-declared this line; this plan owns wiring it.
- Metadata only: never a preview, decrypted text, or payload, and not even the
  row id (a bare id buys nothing and could correlate to a known secret).
- This is the one app-action line this plan adds; the store mutation and TTL
  recompute log nothing further.

## Done when

- A reclassified row persists as `.credential`, masks in the list and detail, and keeps
  its position (never jumps to the top).
- Its `expires_at` reflects the credential TTL from the reclassify moment (unless pinned).
- Only `primary_type` (and `expires_at`) change; the encrypted payload and content HMAC
  are byte-identical — pinned by a store-level test.
- Reclassifying emits exactly one `security` `AppLog` line (`Reclassified a clip
  to Secret`) that carries no content and no row id, pinned by a test.
- Un-marking is out of scope (deliberate v1 follow-up).
