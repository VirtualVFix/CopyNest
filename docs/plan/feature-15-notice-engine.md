# Feature 15 · Generic notice engine (actions as data)

**Track:** Feature  **Order:** 15  **Status:** Planned  **Depends on:** none (rebuilds the ui-12 notice core)

## Goal

Turn the notice system into a generic engine where each notice kind declares its
own actions as data, so every surface renders any kind without a per-kind switch.
Today the action list is hardcoded in the view (`NoticeActionButtons` branches per
`NoticeKind`); adding a kind means editing the UI. This plan moves the action
composition into the model and adds the dismiss / retrigger / resolve state model
that the rebuild's req 1 and req 4 need. Core stays UI-free and the suppress guard
stays intact.

## Steps

1. **Action as data.** Add `NoticeActionDescriptor` (Sendable, Identifiable,
   Equatable): `{ id: NoticeAction, title: String, role: NoticeActionRole }`.
   `NoticeAction` stays the existing semantic-id enum (the stable dispatch
   contract `AppDelegate.handleNoticeAction` switches on); `NoticeActionRole` is
   `.primary / .standard / .destructive / .cancel` for styling. The descriptor
   holds data + the id only, never a closure, so Core keeps not importing AppKit.
2. **Declare actions per notice.** Add `var actions: [NoticeActionDescriptor]` to
   `UserNotice`, computed from `kind` + `detail` (the folder name interpolated into
   "Stop watching FOLDER", the cap into "Change limit"). This is the code that
   moves out of `NoticeActionButtons`' switch. The view renders `notice.actions`;
   dispatch stays `handleNoticeAction(_ id: NoticeAction, notice:)`.
3. **Dismiss / retrigger / resolve state (resolves open question 1).** Add a
   presentation state distinct from suppression:
   - **Active** — shown in the compact surfaces (menu badge/row, history banner)
     and in the popover.
   - **Acknowledged** — the user clicked it (req 1) or pressed ✕ (req 4): removed
     from the compact surfaces, still in the popover inbox and the Logs, and
     **re-activates when its trigger posts again** (a permission still needed on
     the next folder check / launch re-arms it). Dismissal is per-occurrence, not
     a mute.
   - **Resolved** — the condition cleared (folder readable again, capture
     re-enabled): gone from every live surface, kept only in the Logs.
   `NoticeCenter` gains `acknowledge(_:)` (click + ✕), keeps `suppress(_:)` (the
   advisory-only permanent mute) and `resolve(_:)` (condition cleared) as three
   separate transitions.
4. **Popover inbox split.** `NoticeCenter` publishes two derived slices: the
   **Active** subset (what compact surfaces show) and the **inbox** (active +
   acknowledged-this-session, where a clicked notice lives). `NoticeDecision`
   stays the pure decider and computes the split + badge severity.
5. **Preserve the invariants.** The suppress guard (`isSuppressible` only;
   permission kinds can never enter `AppSettings.suppressedNotices`) is unchanged
   and stays the release-blocker test. `UserNotice` still carries metadata only
   (no content field). `acknowledge` never writes `suppressedNotices`.

## Needs

No permission, on-device, UI-free Core. Reuses `NoticeKind` / `NoticeSeverity` /
`UserNotice` / `NoticeCenter` / `NoticeDecision` (ui-12). The `NoticeAction` enum
stays the dispatch contract for the app layer. Security (CLAUDE.md §6): a
descriptor's `title` is built from METADATA ONLY (folder name, cap bytes), never
clipboard content; the suppress-guard invariant (no permission kind muted) must
hold; `acknowledge` is dismissal, not suppression.

## Find the detail

- code: `CopyNestCore/Notifications/{UserNotice,NoticeCenter,NoticeDecision}.swift`
  (model + state); the per-kind switch in
  `CopyNestUI/Notifications/UserNoticeView.swift` (`NoticeAction`,
  `NoticeActionButtons`); dispatch in
  `CopyNestApp/AppDelegate.swift` (`handleNoticeAction`, the notice fan-out
  observer)
- `docs/design.md` §6 (the user-notifications bullet, being rebuilt),
  `docs/ui-design.md` §16
- `docs/plan/PROGRESS.md` ui-12 + extra-04 entries (the shipped system this
  refactors), `docs/plan/ui-12-user-notifications-detailed.md`

## Done when

- A new notice kind needs only a title/message + an `actions` list in the model;
  no edit to a UI switch (proven by the existing 3 kinds rendering from data, and
  a unit test that a synthetic kind's actions surface without touching the view).
- `acknowledge`, `suppress`, `resolve` are three distinct transitions; an
  acknowledged notice leaves the Active subset but re-activates when its trigger
  re-posts the same id (unit-tested).
- The suppress guard still rejects permission kinds (the existing release-blocker
  test stays green); `UserNotice` still has no content field.
- `swift build` and `swift test` green.
