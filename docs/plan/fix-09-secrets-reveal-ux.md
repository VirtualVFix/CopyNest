# Fix 09 · Secrets reveal/protect UX

**Track:** Fix  **Order:** 09  **Status:** Done (committed 1c05479, follow-ups af1c460; live pass confirmed 2026-07-05: prompt every time, panel stays open, `makeKey()` not needed. Live testing surfaced two follow-ups, implemented in-thread: focus follows the eye press, and the paste flow hides the panel before posting the synthesized Cmd-V so the keystroke reaches the target app; see `docs/components/paste-delivery-arch.md`)  **Depends on:** feature-05 (lock/Touch ID), feature-14 (move-to-secure), ui-17 (inline move-to-secure)

## Goal
Make the secret reveal/protect flow behave the way the design intends. Five
defects, all on the credential/secret path:

1. **Mask glyph is ugly.** The mask draws heavy `▓` blocks. Use a native macOS
   secure-field look (a row of `•` bullets).
2. **Reveal and Protect buttons sit in different slots.** The reveal **eye** is the
   leading inline action on a secret row, but the **Move to Secure** (`lock.shield`)
   button on a non-secret row sits third (after Paste and Pin). The control jumps
   position as a row changes shape. They should occupy the same slot.
3. **Reveal auth closes the history and the secret never appears.** Clicking the
   eye triggers a Touch ID / password prompt. The prompt takes key away from the
   floating panel, the panel auto-hides on `resignKey`, and `panelDidHide()` cancels
   the in-flight reveal. So the user authenticates, the window closes, and nothing
   is shown. The panel must stay open while auth is on screen.
4. **Revealing one secret leaves others revealed.** `revealedContent` is a
   `[UUID: String]` map that holds many rows at once. Revealing a second secret
   should re-mask the first (one secret visible at a time).
5. **Protecting a record resets its expiry to 1 minute.** Move to Secure recomputes
   the expiry as `now + credential TTL` (the credential category defaults to 60s),
   discarding the record's original expiry. A protected record should keep the
   original record's expiry.

## Root cause (confirmed)
- **(1)** `MaskedBlocks` renders `String(repeating: "▓", count:)` —
  `Sources/CopyNestUI/Panel/RowAppearance.swift:63`. Every masked surface (panel
  row, detail pane, menu-bar popover) routes through this one view, so a single
  glyph change covers all of them.
- **(2)** `inlineActionCluster` in `Sources/CopyNestUI/Panel/HistoryRowView.swift:82-116`:
  the `eye` is emitted first under `if isSecretShaped(row)`, but `lock.shield` is
  emitted under `if !isSecretShaped(row)` *after* the Paste and Pin buttons.
- **(3)** `LAContext.evaluatePolicy` (via `SystemAuthGate`) presents a system sheet
  that becomes `NSApp.keyWindow`. `PanelWindow.resignKey()`
  (`Sources/CopyNestUI/Panel/PanelWindow.swift:86-94`) defers a check and, because
  the auth sheet is not a panel child, calls `hide()` → `panelDidHide()`
  (`HistoryPanelViewModel.swift:789-800`) which runs `revealedContent = [:]` and
  `revealTask?.cancel()`. The reveal Task then sees `Task.isCancelled` and returns
  before storing the plaintext (`HistoryPanelViewModel.swift:413-428`).
- **(4)** `HistoryPanelViewModel.swift:424` does `self.revealedContent[id] = text`
  (additive), never clearing other entries.
- **(5)** `AppDelegate.moveToSecure` (`Sources/CopyNestApp/AppDelegate.swift:961`)
  passes `credentialExpiresAt = now + categoryTTLs[.credential].ttl()`, and
  `ClipStore.reclassifyAsCredential` (`Sources/CopyNestCore/Storage/ClipStore.swift:328-346`)
  overwrites `expires_at` for unpinned rows with it. The credential default is
  `.seconds(60)` (`Sources/CopyNestCore/Models/Settings.swift:213`).

## Steps
1. **Mask glyph.** Change `MaskedBlocks` to render `•` (U+2022) instead of `▓`.
   Keep the monospaced font and the existing count clamps. One-line change, covers
   every surface.
2. **Button alignment.** Reorder `inlineActionCluster` so the leading slot is the
   mutually-exclusive pair: `if isSecretShaped(row) { eye } else { lock.shield }`,
   then Paste · Pin · Delete. Both controls now share slot 1; no position jump.
3. **Keep the panel open during auth.**
   - Add `@Published private(set) var isAuthenticating` to `HistoryPanelViewModel`,
     set true immediately before each `authGate.authenticate(...)` call and cleared
     in a `defer`. Centralize through one private helper so reveal, paste-gate, and
     unlock all set it (all three share the close-on-auth bug).
   - Add `var suppressAutoHide: () -> Bool = { false }` to `PanelWindow`; in the
     deferred `resignKey` block, `return` early (skip `hide()`) when it's true.
   - Wire it in `buildPanelIfNeeded`: `panel.suppressAutoHide = { [weak vm] in vm?.isAuthenticating ?? false }`.
   - After auth completes with the panel still visible, restore key to the panel if
     macOS doesn't (verify live; `makeKey()` if needed).
4. **Single reveal at a time.** On reveal success, replace the additive write with
   `self.revealedContent = [id: text]` so any previously revealed row re-masks.
5. **Preserve the original expiry on Protect.** Stop recomputing the expiry on
   escalation: make `reclassifyAsCredential` keep the row's existing `expires_at`
   (both pinned and unpinned), and drop the `now + credential TTL` computation in
   `moveToSecure`. Update the `ClipStore.swift:343-344` comment to match the new
   intent. Fresh-credential capture still uses the 60s default; only manual
   escalation keeps the original lifetime.

## Needs
- No new permissions or entitlements.
- Security-sensitive (`CLAUDE.md` §6):
  - **(3)** touches the auth gate and the panel-dismiss path. Invariants to hold:
    auth still fails closed; a cancelled/failed reveal stores nothing; reveals still
    wipe on a real hide/lock/idle. `suppressAutoHide` must reset reliably (defer), or
    the panel could stop auto-hiding (annoyance, not a leak).
  - **(5) relaxes a deliberate retention guard.** Today a secured clip "can't
    outlive credential retention" (60s). After this, a long-lived record keeps its
    long expiry when protected. This is the user's explicit request; flagged as a
    conscious trade-off against concealed-by-default conservative retention.
- Reuses: `MaskedBlocks`, `keyWindowBelongsToPanel`/`resignKey` pattern,
  `SystemAuthGate`, `reclassifyAsCredential`.

## Find the detail
- `Sources/CopyNestUI/Panel/RowAppearance.swift:54-68` (MaskedBlocks)
- `Sources/CopyNestUI/Panel/HistoryRowView.swift:81-133` (inline action cluster)
- `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift:33,398-429,786-800` (reveal, panelDidHide)
- `Sources/CopyNestUI/Panel/PanelWindow.swift:76-102` (hide, resignKey, keyWindowBelongsToPanel)
- `Sources/CopyNestApp/AppDelegate.swift:746-790,959-969` (panel wiring, moveToSecure)
- `Sources/CopyNestCore/Storage/ClipStore.swift:328-350` (reclassifyAsCredential)
- `Sources/CopyNestCore/Models/Settings.swift:208-213` (credential TTL default)
- Tests: `HistoryPanelLockTests.swift` (reveal/auth), `HistoryPanelViewModelTests.swift`
  (masking), feature-14 / ClipStore tests (reclassify TTL).

## Done when
- The mask renders as `•` bullets on the panel row, detail pane, and menu-bar popover.
- The reveal eye and the Move-to-Secure button occupy the same leading slot; the
  control doesn't shift when a row's secret shape changes.
- Authenticating to reveal a secret keeps the history panel open and shows the
  decrypted value after a successful auth; a cancelled auth leaves it masked and the
  panel still open.
- Revealing a second secret re-masks the first.
- Move to Secure keeps the record's original `expires_at` (or none) instead of
  shrinking it to 60s.
- `swift build` and `swift test` green; the auth/dismiss and TTL changes are
  test-driven (red first), and the live reveal-without-close is verified in the
  signed app.
