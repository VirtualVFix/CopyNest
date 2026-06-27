# UI 18 · Notice rendering across surfaces

**Track:** UI  **Order:** 18  **Status:** Planned  **Depends on:** F15 (the action-as-data engine + dismiss/retrigger state), U8 (menu-bar badge + popover seam)

## Goal

Render notice actions generically on every surface from the F15 data, with label
truncation where space is tight, and wire the rebuild's click-to-popover (req 1),
same-actions-in-compact-surfaces (req 3), and close-vs-retrigger (req 4) behaviour.
Replaces the per-kind `NoticeActionButtons` switch with a single data-driven view.

## Steps

1. **Generic action buttons (req 2/3).** Replace `NoticeActionButtons`' per-kind
   branch with a loop over `notice.actions`, styled by `role`. The popover shows
   full labels; menu rows and history rows truncate (`Disable Screen...`) with the
   full label in a tooltip/`help` and on hover. Never drop a button or wrap — only
   truncate.
2. **Click → popover (req 1).** Clicking a notice in the menu row or the history
   banner opens the main popover focused on that notice (`NoticeCenter.acknowledge`
   + open the popover anchored/scrolled to it). On open it immediately leaves the
   compact surfaces (menu badge/row, history banner) and lives in the popover inbox
   + the Logs from then on. Reuse the existing popover-open seam from U8.
3. **Compact surfaces consume Active only.** The menu-bar badge
   (`MenuBarIconState`), the right-click fallback notice row
   (`MenuBarController.showFallbackMenu`), and the panel `NoticeBanner` subscribe
   to the Active subset (F15). Acknowledged notices vanish from them but remain in
   the popover.
4. **Close vs retrigger (req 4).** The ✕ on a menu/history row calls
   `acknowledge` (dismiss from view, NOT suppress); the same notice reappears when
   its trigger fires again. "Don't show again" stays the advisory-only `suppress`
   path (guard unchanged) and reads as a visually distinct, heavier action.
5. **Popover inbox.** The popover renders the F15 inbox slice (active +
   acknowledged-this-session), each entry with its full actions — the home a
   clicked/acknowledged notice persists in for the session.

## Needs

No permission. Reuses `UserNoticeView` / `NoticeActionButtons` / `NoticeBanner`,
`MenuBar/{MenuBarController,MenuBarIconState,MenuBarPopoverContent}`, the
popover-open seam (U8), and the `AppDelegate.handleNoticeAction` dispatch.
Security (CLAUDE.md §6): truncated labels are metadata only; notices carry no
content, so no masking/capture-protection is needed. The UI must keep `acknowledge`
(✕ / click) distinct from `suppress` so a permission kind can never be muted from
a compact surface.

## Find the detail

- code: `CopyNestUI/Notifications/UserNoticeView.swift` (generic buttons +
  truncation), `MenuBar/{MenuBarController,MenuBarIconState,MenuBarPopoverContent}.swift`
  (Active-subset surfaces + click-to-popover), `Panel/HistoryPanelView.swift`
  (banner), `CopyNestApp/AppDelegate.swift` (notice fan-out + `handleNoticeAction`)
- `docs/ui-design.md` §16, `docs/ui/ux-design.html` #15,
  `docs/ui/gallery.html` (`#notifications`)

## Done when

- The same action set renders in the popover (full labels), menu rows, and history
  rows (truncated with tooltip), never dropped or wrapped.
- Clicking a notice opens the popover focused on it and removes it from the menu
  and history immediately; it stays in the popover inbox.
- ✕ dismisses without suppressing; the notice reappears when its trigger re-fires;
  "Don't show again" still suppresses advisory kinds only and is blocked for
  permission kinds.
- `swift build` and `swift test` green; the live UI pass (badge → click → popover
  focus → compact removal → retrigger) is handed to the user, or run via
  `copynest-ui-automation` if the user opted in.
