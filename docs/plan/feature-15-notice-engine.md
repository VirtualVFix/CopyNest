# Feature 15 · Generic notice engine (actions as data)

**Track:** Feature  **Order:** 15  **Status:** Done (2026-06-27; Core engine + model + badge-source, 590 tests green, reviewed SHIP; cross-surface rendering is ui-18)  **Depends on:** none (rebuilds the ui-12 notice core)

## Goal

Turn the notice system into a generic engine where each notice kind declares its
own actions as data, so every surface renders any kind without a per-kind switch.
Today the action list is hardcoded in the view (`NoticeActionButtons` branches per
`NoticeKind`); adding a kind means editing the UI. This plan moves the action
composition into the model and adds the four-state lifecycle (active / snoozed /
closed / resolved) the rebuild's refined req 1 and req 4 need: pressing **"Later"**
clears the menu-bar **icon badge** but keeps the notice listed in the menu and
history, while the **✕** close button removes it from those lists. Both stay
re-triggerable, and the icon re-flags on the next trigger. Core stays UI-free and
the suppress guard stays intact.

## Steps

1. **Action as data.** Add `NoticeActionDescriptor` (Sendable, Identifiable,
   Equatable): `{ id: NoticeAction, title: String, role: NoticeActionRole }`.
   `NoticeAction` stays the existing semantic-id enum (the stable dispatch
   contract `AppDelegate.handleNoticeAction` switches on); `NoticeActionRole` is
   `.primary / .standard / .destructive / .cancel` for styling. The descriptor
   holds data + the id only, never a closure, so Core keeps not importing AppKit.
2. **Declare actions per notice.** Add `var actions: [NoticeActionDescriptor]` to
   `UserNotice`, computed from `kind` + `detail` (the folder name interpolated into
   "Stop watching FOLDER", the cap into "Change limit"). Add a `.later` case to
   `NoticeAction` (role `.cancel`) so the snooze gesture is a first-class action,
   and keep `.dismiss` as the ✕ close. Today both map to one hide-and-re-post path
   (`NoticeCenter.dismiss`, `UserNoticeView` comments call ✕ "Got it / Later / ✕");
   the rebuild splits them. This is the code that moves out of
   `NoticeActionButtons`' switch. The view renders `notice.actions`; dispatch stays
   `handleNoticeAction(_ id: NoticeAction, notice:)`.
3. **Lifecycle: active / snoozed / closed / resolved (resolves open question 1,
   refined).** Give each live notice a presentation state separate from
   suppression, and derive every surface from it:
   - **Active** — just posted or just re-triggered. The menu-bar **icon badge**
     flags it, and it shows in the menu row, the history banner, and the popover.
   - **Snoozed** — the user opened it and pressed **"Later"** (req 1, refined). The
     icon badge clears, but the notice STAYS in the menu row, the history banner,
     and the popover. It re-arms to Active (badge back) when its trigger posts
     again. "Later" stops the icon nagging without hiding the notice.
   - **Closed** — the user pressed the **✕** close button (req 4). Removed from the
     menu row, the history banner, and the icon badge; it stays in the popover
     inbox (this session) and the Logs, and re-triggers to Active on the next post.
   - **Resolved** — the condition cleared (folder readable again, grant succeeded,
     capture disabled): gone from every live surface, kept only in the Logs.
   `NoticeCenter` gains `snooze(_:)` ("Later") and keeps `dismiss(_:)` (now the ✕ →
   Closed, replacing the old combined acknowledge), `suppress(_:)` (advisory-only
   permanent mute), and `resolve(_:)` — four distinct transitions. Opening a notice
   (a click) focuses the popover but does NOT change its state; only Later / ✕ /
   suppress / resolve do (this revises req 1's "remove on open").
4. **Derived surface slices + badge from Active only.** `NoticeCenter` publishes
   the three slices the surfaces consume: **badge** (Active only → the icon-badge
   severity), **listed** (Active ∪ Snoozed → menu row + history banner), and
   **inbox** (Active ∪ Snoozed ∪ Closed-this-session → the popover). The badge moves
   from "all live notices" to "Active only": `NoticeDecision.badge` /
   `NoticeCenter.badgeSeverity` take the Active slice, so a Snoozed or Closed notice
   no longer lights the menu-bar icon. `NoticeDecision` stays the pure decider and
   computes the slices + badge severity from the state, so the split unit-tests
   without a live UI.
5. **Preserve the invariants.** The suppress guard (`isSuppressible` only;
   permission kinds can never enter `AppSettings.suppressedNotices`) is unchanged
   and stays the release-blocker test. `UserNotice` still carries metadata only
   (no content field). Neither `snooze` nor `dismiss` writes `suppressedNotices` —
   both are per-occurrence dismissal, re-triggerable, never a mute.

## Needs

No permission, on-device, UI-free Core. Reuses `NoticeKind` / `NoticeSeverity` /
`UserNotice` / `NoticeCenter` / `NoticeDecision` (ui-12). The `NoticeAction` enum
stays the dispatch contract for the app layer. Security (CLAUDE.md §6): a
descriptor's `title` is built from METADATA ONLY (folder name, cap bytes), never
clipboard content; the suppress-guard invariant (no permission kind muted) must
hold; `snooze` and `dismiss` are dismissal, not suppression.

## Find the detail

- code: `CopyNestCore/Notifications/{UserNotice,NoticeCenter,NoticeDecision}.swift`
  (model + state; today `NoticeCenter.dismiss` is the single hide-and-re-post path
  for both Later and ✕, and `badgeSeverity` reads all live notices — both change);
  the badge in `CopyNestUI/MenuBar/MenuBarIconState.swift` (driven from the Active
  slice); the per-kind switch in
  `CopyNestUI/Notifications/UserNoticeView.swift` (`NoticeAction`,
  `NoticeActionButtons`, `NoticeDismissButton`); dispatch in
  `CopyNestApp/AppDelegate.swift` (`handleNoticeAction`, the notice fan-out
  observer)
- `docs/design.md` §6 (the user-notifications bullet, being rebuilt),
  `docs/ui-design.md` §16
- the Logs consumers: `docs/plan/feature-16-notice-log-store.md` (records each
  post/snooze/dismiss/suppress/resolve/action transition via `onLog`) and
  `docs/plan/ui-19-settings-logs.md` (renders the lifecycle pill + disables the
  action already taken). The action-as-data model here is what lets the Logs view
  show any kind's actions without a per-kind switch.
- `docs/plan/PROGRESS.md` ui-12 + extra-04 entries (the shipped system this
  refactors), `docs/plan/ui-12-user-notifications-detailed.md`

## Done when

- A new notice kind needs only a title/message + an `actions` list in the model;
  no edit to a UI switch (proven by the existing 3 kinds rendering from data, and
  a unit test that a synthetic kind's actions surface without touching the view).
- `snooze`, `dismiss`, `suppress`, `resolve` are four distinct transitions
  (unit-tested): **Snoozed** drops the badge but stays in the listed slice;
  **Closed** leaves the listed slice but stays in the inbox; both re-activate when
  the trigger re-posts the same id; **Resolved** leaves every live slice.
- The icon badge derives from the Active slice only: a Snoozed or Closed notice
  produces no menu-bar badge, and a re-trigger restores it (unit-tested against
  `NoticeDecision.badge` / `badgeSeverity`).
- The suppress guard still rejects permission kinds (the existing release-blocker
  test stays green); `UserNotice` still has no content field; neither `snooze` nor
  `dismiss` writes `suppressedNotices`.
- `swift build` and `swift test` green.
