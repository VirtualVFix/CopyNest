# UI 18 · Notice rendering across surfaces

**Track:** UI  **Order:** 18  **Status:** Done* (2026-06-27; data-driven buttons + per-notice dispatch + slice routing, 607 tests green, reviewed SHIP; live UI pass pending)  **Depends on:** F15 (the action-as-data engine + active/snoozed/closed/resolved lifecycle), U8 (menu-bar badge + popover seam)

## Goal

Render notice actions generically on every surface from the F15 data, with label
truncation where space is tight, and wire the rebuild's click-to-popover (req 1,
refined), same-actions-in-compact-surfaces (req 3), and the **Later vs ✕** behaviour
(req 4): "Later" clears the menu-bar icon badge but keeps the notice in the menu and
history, ✕ removes it from those lists, and both re-flag on the next trigger.
Replaces the per-kind `NoticeActionButtons` switch with a single data-driven view.

## Steps

1. **Generic action buttons + "Later" (req 2/3).** Replace `NoticeActionButtons`'
   per-kind branch with a loop over `notice.actions`, styled by `role`. Add the new
   `.later` action (F15) to the row so every notice can be snoozed; the ✕ chrome
   button stays the close. The popover shows full labels; menu rows and history rows
   truncate (`Disable Screen...`) with the full label in a tooltip/`help` and on
   hover. Never drop a button or wrap — only truncate. The Settings ▸ Logs view
   (ui-19) reuses this same `notice.actions` loop for a logged notice, additionally
   disabling the action the user already took and dimming actions that no longer
   apply. (HTML touch: add the "Later" button to the notice mock in
   `gallery.html#notifications` and `ux-design.html` §16; it follows the existing
   action-button pattern, no new visual language.)
2. **Click → popover, no auto-dismiss (req 1, refined).** Clicking a notice in the
   menu row or the history banner opens the main popover focused on that notice
   (anchored/scrolled to it), reusing the U8 popover-open seam. Opening DOES NOT
   change the notice's lifecycle state: it stays Active, the icon badge stays lit,
   and it stays in the menu and history. Only the explicit Later / ✕ / suppress /
   resolve gestures move it. (This revises the earlier "remove on open".)
3. **Surfaces consume the right slice (F15).** The menu-bar badge
   (`MenuBarIconState`) subscribes to the **badge** slice (Active only). The
   right-click fallback notice row (`MenuBarController.showFallbackMenu`) and the
   panel `NoticeBanner` subscribe to the **listed** slice (Active ∪ Snoozed): a
   snoozed notice stays in the menu and history with no icon badge, a closed notice
   leaves them. The popover subscribes to the **inbox** slice.
4. **Later vs ✕ vs Don't-show-again (req 4).** Three distinct gestures:
   - **"Later"** → `NoticeCenter.snooze`: clears the icon badge but keeps the notice
     in the menu and history (and popover). It re-flags when its trigger fires again.
   - **✕** (the close button on a menu/history/popover row) → `NoticeCenter.dismiss`:
     removes it from the menu and history; it reappears when its trigger re-fires;
     it stays in the popover inbox this session.
   - **"Don't show again"** → `NoticeCenter.suppress`: the advisory-only permanent
     mute (guard unchanged), styled as a visually distinct, heavier action.
5. **Popover inbox.** The popover renders the F15 inbox slice (Active ∪ Snoozed ∪
   closed-this-session), each entry with its full actions — the home a clicked,
   snoozed, or closed notice persists in for the session.

## Needs

No permission. Reuses `UserNoticeView` / `NoticeActionButtons` / `NoticeBanner`,
`MenuBar/{MenuBarController,MenuBarIconState,MenuBarPopoverContent}`, the
popover-open seam (U8), and the `AppDelegate.handleNoticeAction` dispatch.
Security (CLAUDE.md §6): truncated labels are metadata only; notices carry no
content, so no masking/capture-protection is needed. The UI must keep `snooze`
("Later") and `dismiss` (✕) distinct from `suppress` so a permission kind can never
be muted from a compact surface (only its badge clears, never the kind).

## Find the detail

- code: `CopyNestUI/Notifications/UserNoticeView.swift` (generic buttons + the
  "Later" action + truncation; `NoticeDismissButton` stays the ✕),
  `MenuBar/{MenuBarController,MenuBarIconState,MenuBarPopoverContent}.swift`
  (badge = Active slice, menu row = listed slice, click-to-popover),
  `Panel/HistoryPanelView.swift` (banner = listed slice),
  `CopyNestApp/AppDelegate.swift` (notice fan-out + `handleNoticeAction`, now routing
  `.later` → `snooze` and `.dismiss` → close)
- `docs/ui-design.md` §16, `docs/ui/ux-design.html` §16,
  `docs/ui/gallery.html` (`#notifications`)

## Done when

- The same action set renders in the popover (full labels), menu rows, and history
  rows (truncated with tooltip), never dropped or wrapped; "Later" is present on
  every notice and the ✕ stays the close.
- Clicking a notice opens the popover focused on it WITHOUT removing it from the
  menu, history, or icon badge; only Later / ✕ / suppress / resolve change state.
- "Later" clears the icon badge but keeps the notice in the menu and history; ✕
  removes it from the menu and history; both reappear (badge re-lit) when the
  trigger re-fires.
- "Don't show again" still suppresses advisory kinds only and is blocked for
  permission kinds (the guard test stays green).
- `swift build` and `swift test` green; the live UI pass (badge → click → popover
  focus → Later clears badge but stays listed → ✕ removes from list → retrigger
  re-lights badge) is handed to the user, or run via `copynest-ui-automation` if the
  user opted in.
