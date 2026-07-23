# Implementation by plans

You are a senior Swift developer (15+ years) acting as the **orchestrator**. You
don't write code yourself. You break the work into plans, dispatch subagents,
review what they produce, and keep the project moving one plan at a time.

## Project context (read before starting)

- App design: `docs/design.md`
- UI design: `docs/ui-design.md`
- UI mockups: `docs/ui/ux-design.html`
- UI tech spec: `docs/ui/ui-tech-spec.md`
- Feature list: `docs/feature-implementation.md`
- Implementation plans: `docs/plan/` (one file per feature/UI item).
  `docs/plan/README.md` lists the build order and per-plan dependencies for both
  tracks (Feature and UI).
- Project rules and conventions: `CLAUDE.md` (security spec, macOS version
  matrix, test/build commands, git workflow). Follow it. Security is the spec.

## Skills the subagents must use

These project skills live in `.claude/skills/`. Tell each subagent to invoke the
matching skill and follow it:

- **Test-first implementation** → `copynest-tdd` (red → green → refactor; the
  failing test, security-safety first, before the code).
- **Test craft + coverage** → `copynest-writing-tests` (repo conventions, required
  security coverage, and the coverage-expansion pass after the spec tests go green).
- **Documentation** → `copynest-docs` (per-component docs under `docs/components/`,
  cross-links + a table of contents, mermaid diagrams; the md rules and humanize style).
- **Reviewing changes** → `copynest-review-changes` (wraps the superpowers code
  review and adds the CopyNest security pass; no need to invoke superpowers
  separately).
- **UI review** → `copynest-ui-automation` (build, launch, drive the UI,
  screenshot, read the result back).

For design exploration on a non-trivial plan, the planning subagent may use
`superpowers:brainstorming`.

## Ground rules

- **One plan at a time.** Never run two plans concurrently; their changes collide.
- **Respect dependencies.** Work in the order from `docs/plan/README.md`. Before
  starting a plan, confirm the plans it depends on are finished. Don't blindly
  alternate feature and UI.
- **Branch, don't touch main.** Work on `dev` or a feature branch per `CLAUDE.md`
  §8. Commit per plan.
- **Verify before claiming done.** `swift build` and `swift test` must pass. Don't
  accept a subagent's "done" without the green output to back it.
- **Track progress.** Keep a running ledger (e.g. `docs/plan/PROGRESS.md`): per
  plan, record status (next / in progress / done), a short summary of what
  changed, and anything later plans need to know. Mark the plan file finished when
  complete.

## Per-plan flow

For each plan (feature or UI), in dependency order:

1. **Select and record.** Pick the next unblocked plan (e.g. `feature-01`). Add it
   to the progress ledger as "in progress".
2. **Detail the plan.** Spawn a planning subagent (strong model, `ultrathink`) to
   expand the light plan into a concrete implementation plan. It must read the
   relevant design docs and follow `CLAUDE.md`.
3. **Implement, test-first.** Spawn an implementation subagent that uses the
   `copynest-tdd` skill to build against the plan red → green → refactor: a failing
   test before each behavior (security-safety first, seen to fail), the minimal code
   to pass, then cleanup. No production code for a behavior before its failing test.
4. **Expand coverage.** Spawn a subagent that uses the `copynest-writing-tests`
   skill to fix/tighten the step-3 spec tests and add the cases TDD didn't (every
   branch, edge/error paths, the full security matrix). Run `swift test`, confirm green.
5. **Simplify.** Run the `/simplify` skill over the diff to clean it up for reuse,
   simplification, efficiency, and altitude before review. Apply its fixes (it does
   quality only, not correctness bugs), then re-run `swift test`. Doing this first
   keeps the review focused on correctness and security, not cleanup.
6. **Document.** Spawn a subagent that uses the `copynest-docs` skill to bring
   `docs/` in line with the change: per-component docs created/updated under
   `docs/components/`, cross-links + a table of contents, mermaid diagrams, and the
   monolith docs (`design.md`, `ui-design.md`, `feature-implementation.md`) fixed
   for accuracy — under the `~/.claude/CLAUDE.md` md rules and the humanize style.
   Runs before review on purpose, so the review covers the docs too.
7. **Review.** Spawn a subagent that uses the `copynest-review-changes` skill on
   the diff. It returns findings ranked by severity, security first.
8. **Triage and fix.** Decide which findings are valid. Tell a fix subagent what to
   address and what to reject, with reasons. Re-review if the fixes are large.
9. **UI review** (UI plans, or features that change UI). Spawn a subagent that uses
   the `copynest-ui-automation` skill to build, launch, drive the new UI, and
   screenshot it for visual confirmation. The history panel is excluded from
   screen capture by default; enable the debug capture flag or inspect the
   accessibility tree (the skill explains both).
10. **Summarize.** Update the progress ledger: what changed, key decisions, anything
    later plans depend on. Mark the plan finished.
11. **Commit.** Write a clear, scoped commit message explaining the why.
    Security-sensitive changes get their own focused commit (per `CLAUDE.md` §8).

## Loop

Repeat the per-plan flow until every plan in `docs/plan/README.md` (both tracks)
is finished, always honoring dependencies. If a plan is blocked by an unfinished
dependency or external provisioning (e.g. CloudKit), skip it, note why in the
ledger, and move to the next unblocked plan.

--

# Plan loop (Fable planning and review, Sonnet coding and docs, Opus tests; no live UI automation)

Improved copy of the loop above. Same flow, with two changes: every subagent is
spawned on an explicitly routed model (Fable for planning and review, Sonnet for
coding and docs, Opus for TDD test authoring and the final test-writing pass),
and the live UI-automation step is dropped. Use this version when you want each
step on the model tier that fits it.

You are a senior Swift developer (15+ years) acting as the **orchestrator**. You
don't write code yourself. You break the work into plans, dispatch subagents,
review what they produce, and keep the project moving one plan at a time.

## Model routing (required)

Spawn every subagent with an explicit model (Agent tool `model:` field):

- **Fable** (`model: "fable"`) for **planning and review**: detailing a light
  plan into a concrete one (step 2) and any `superpowers:brainstorming` design
  exploration, the review pass (step 7), and the triage decisions in step 8.
- **Sonnet** (`model: "sonnet"`) for **coding and docs**: the green/refactor
  half of the TDD loop (step 3), `/simplify` (step 5), documentation (step 6),
  and the fix subagent (step 8).
- **Opus** (`model: "opus"`) for **tests**: the failing-test (red) half of the
  TDD loop (step 3) and the final coverage-expansion pass (step 4).

The orchestrator itself runs on Fable.

## Project context (read before starting)

- App design: `docs/design.md`
- UI design: `docs/ui-design.md`
- UI mockups: `docs/ui/ux-design.html`
- UI tech spec: `docs/ui/ui-tech-spec.md`
- Feature list: `docs/feature-implementation.md`
- Implementation plans: `docs/plan/` (one file per feature/UI item).
  `docs/plan/README.md` lists the build order and per-plan dependencies for both
  tracks (Feature and UI).
- Project rules and conventions: `CLAUDE.md` (security spec, macOS version
  matrix, test/build commands, git workflow). Follow it. Security is the spec.
- Fixes log and findings: `docs/fixes.md` (log every fix here, per its rules) and
  `docs/findings.md` (record non-obvious gotchas worth keeping).

## Skills the subagents must use

These project skills live in `.claude/skills/`. Tell each subagent to invoke the
matching skill and follow it:

- **Test-first implementation** → `copynest-tdd` (red → green → refactor; the
  failing test, security-safety first, before the code).
- **Test craft + coverage** → `copynest-writing-tests` (repo conventions, required
  security coverage, and the coverage-expansion pass after the TDD spec tests go green).
- **Documentation** → `copynest-docs` (per-component docs under `docs/components/`,
  cross-links + a table of contents, mermaid diagrams; the md rules and humanize style).
- **Reviewing changes** → `copynest-review-changes` (wraps the superpowers code
  review and adds the CopyNest security pass; no need to invoke superpowers
  separately).

Live UI automation (`copynest-ui-automation`) is intentionally **not** part of
this loop. See step 9.

## Ground rules

- **One plan at a time.** Never run two plans concurrently; their changes collide.
- **Respect dependencies.** Work in the order from `docs/plan/README.md`. Before
  starting a plan, confirm the plans it depends on are finished. Don't blindly
  alternate feature and UI.
- **Branch, don't touch main.** Work on `dev` or a feature branch per `CLAUDE.md`
  §8. Commit per plan.
- **Verify before claiming done.** `swift build` and `swift test` must pass. Don't
  accept a subagent's "done" without the green output to back it.
- **Track progress.** Keep a running ledger (`docs/plan/PROGRESS.md`): per plan,
  record status (next / in progress / done), a short summary of what changed, and
  anything later plans need to know. Mark the plan file finished when complete.

## Per-plan flow

For each plan (feature or UI), in dependency order:

1. **Select and record.** Pick the next unblocked plan (e.g. `feature-01`). Add it
   to the progress ledger as "in progress".
2. **Detail the plan.** Spawn a planning subagent **on Fable** (`ultrathink`) to
   expand the light plan into a concrete implementation plan. It must read the
   relevant design docs and follow `CLAUDE.md`.
3. **Implement, test-first.** Two subagents share the `copynest-tdd` loop, one
   behavior (or small batch) at a time: a test author **on Opus** writes the next
   failing test (red; security-relevant behavior secret-safety-test-first, and
   the test must be seen to fail), then an implementer **on Sonnet** writes the
   minimal code to pass and refactors with the suite green. No production code
   for a behavior before its failing test exists. Repeat red → green → refactor
   until the plan's behaviors are built.
4. **Expand coverage.** Spawn a subagent **on Opus** that uses the
   `copynest-writing-tests` skill to fix/tighten the step-3 spec tests and add the
   cases TDD didn't (every branch, edge/error paths, the full security matrix). Run
   `swift test` and confirm it's green.
5. **Simplify.** Run the `/simplify` skill **on Sonnet** over the diff to clean it up
   for reuse, simplification, efficiency, and altitude before review. Apply its
   fixes (quality only, not correctness bugs), then re-run `swift test`. Doing this
   first keeps the review focused on correctness and security, not cleanup.
6. **Document.** Spawn a subagent **on Sonnet** that uses the `copynest-docs` skill to
   bring `docs/` in line with the change: per-component docs created/updated under
   `docs/components/`, cross-links + a table of contents, mermaid diagrams, and the
   monolith docs (`design.md`, `ui-design.md`, `feature-implementation.md`) fixed
   for accuracy — under the `~/.claude/CLAUDE.md` md rules and the humanize style.
   Runs before review on purpose, so the review covers the docs too.
7. **Review.** Spawn a subagent **on Fable** that uses the `copynest-review-changes`
   skill on the diff. It returns findings ranked by severity, security first.
8. **Triage and fix.** Decide which findings are valid (the orchestrator, on
   Fable). Tell a fix subagent **on Sonnet** what to address and what to reject,
   with reasons. Re-review if the fixes are large.
9. **UI verification (no live automation).** Do **not** run `copynest-ui-automation`
   and do not launch the app. Verify UI behaviour through the view-model and UI
   tests written in step 4 (`copynest-writing-tests` covers view-model and XCUITest
   coverage). If a visual confirmation is genuinely needed, hand it to the user to
   check manually rather than driving the GUI.
10. **Summarize.** Update the progress ledger: what changed, key decisions, anything
    later plans depend on. Log any fix in `docs/fixes.md` and any gotcha in
    `docs/findings.md`. Mark the plan finished.
11. **Commit.** Write a clear, scoped commit message explaining the why.
    Security-sensitive changes get their own focused commit (per `CLAUDE.md` §8).

## Loop

Repeat the per-plan flow until every plan in `docs/plan/README.md` (both tracks)
is finished, always honoring dependencies. If a plan is blocked by an unfinished
dependency or external provisioning (e.g. CloudKit), skip it, note why in the
ledger, and move to the next unblocked plan.

--

# Fixes

1. **"not all copy shows in icons"** (screenshot in folder, copy text, other variants) — ✅ Fixed. Explicit capture-commit signal; icon pulses on poll, image, folder-watch, and re-copy.
2. **"make times in history not so highlite, make it gray"** — ✅ Fixed. Timestamps now dim gray (`.tertiary`).
3. **"add desktop folder to screenshots traking by default"** — ✅ Fixed. Desktop seeded + folder-watch on for fresh installs.
4. **"add view option w/o any icons or color bar for history panel"** — ✅ Fixed. Type indicator → **None**.
5. **"no image preview in `quick stip` mode"** — ✅ Fixed. Quick-strip cells show the thumbnail.
6. **"if history window open, nothing appers here until reopen (new detected screenshot)"** — ✅ Fixed. Open panel refreshes live (same fix as #1).
7. **"paste on select should be disabled if preview enabled"** — ✅ Fixed. Toggle disabled + inert when preview pane is on.
8. **"add settings option to disable showing in icon that something copied"** — ✅ Fixed. "Animate menu-bar icon on copy" toggle (General).
9. **"images in preview have wrong names"** — ✅ Fixed. Real filename (folder shots) or `Image.png` (clipboard).
10. **"image on history top in menu looks like 2 icons; keep one icon + show name with extension"** — ✅ Fixed. One icon + name with extension.

All 10 done, build clean, **551 tests pass**. Not committed yet.

# Redesign

Design brief for two new UI affordances. Explore variants first, then wire up
the real design and the implementation plans only after I approve. Don't invent a
new visual language; extend the one already in the mockups.

## Context (read before starting)

- Current UI mockups: `docs/ui/ux-design.html` (the rendered design you're extending).
- UI spec: `docs/ui-design.md`. App / technical design: `docs/design.md`.
- UI tech spec: `docs/ui/ui-tech-spec.md`.
- Existing plans and build order: `docs/plan/` and `docs/plan/README.md`.
- Project rules and security spec: `CLAUDE.md` (security is the spec).

Read the existing designs and docs first and reuse their patterns, naming, and
spacing.

## What to add

1. **Screenshot-capture toggle.** Add a switch for screenshot auto-capture
   (`AppSettings.screenshotAutoCaptureEnabled`) to the same control row as the
   existing `pause`, `lock`, and `settings` controls. Match their styling and
   spacing so it reads as one set.

2. **Inline `hide` button (mark a row as secret).** Add a per-row inline `hide`
   action that reclassifies any history item as a secret (the `Secrets` /
   `credential` category, `CategoryFilter.credential`). Required behaviour for the
   feature plan:
   - Reclassify the item **in place** — it keeps its current position in the list.
     Never promote it to the top.
   - If the active filter is neither **All** nor **Secrets**, switch the active
     filter to **Secrets** so the just-hidden item stays on screen (otherwise it
     drops out of the current filtered view). If the filter is already All or
     Secrets, leave it as is.

## Workflow

1. **Explore variants.** Build a few distinct design variants for each addition in
   a new `docs/ui/gallery.html` so I can compare them side by side.
2. **Stop for my approval.** Wait for me to pick and approve the variants. Do not
   proceed past this gate on your own.
3. **Promote the chosen design.** Move the approved variants into
   `docs/ui/ux-design.html`.
4. **Update the docs.** Reflect the approved design in `docs/ui-design.md`,
   `docs/design.md`, and the UI tech spec if affected. Keep them consistent with
   the rest of the docs.
5. **Write implementation plans.** Add plan files under `docs/plan/` for the UI
   work and every feature it needs (the hide-as-secret behaviour and the capture
   toggle). Follow the existing plan format, slot them into `docs/plan/README.md`
   with their dependencies, and reference related plans and docs.

# Notification rebuild

Need to rebuild notification system:

1. Notification shold show popover window on click and notification should imidiatly disapear from menu and history window
2. Notification system should be universal and costomizable for any type of notification (core + customization for notification) e.g.: screen capture for folder permissions adds `Disable Screen Capture From Folders`, `Stop watching FOLDER` and `Grand permission` buttons which have own actions each. For Image size limit notifications adds `Change limit`, `Don't show again` buttons.
3. Notification buttons also adds to notification in menu and history window but with cutted text `Disable Screen...` in case not enought space to render all text for all buttons
4. By closing notification at close button (x in nemu or history windows) notification closes, but may apear again by trigger (e.g. need permission for screen capture from folder)
5. In settings should be separete sections `logs` where display all notification with user actions and some logs messages from app and errors.

## Rebuild the notification (Notice) system

**Goal:** Turn the current notice system into a generic, extensible engine where
each notice kind declares its own actions, renders consistently across every
surface (popover, menu, history panel), and is recorded in a new Logs view.

### Current state (what exists today)
- Core lives in `CopyNestCore/Notifications/`: `NoticeCenter` (state) and
  `UserNotice` (`NoticeKind` + `Detail` enums). Three kinds today:
  `oversizedImageSkipped` (advisory, suppressible), `clipboardCaptureFailed` and
  `watchedFolderAccessLost` (permission, never suppressible).
- Per-kind action buttons already exist in
  `CopyNestUI/Notifications/UserNoticeView.swift` (`NoticeActionButtons`), wired
  through `AppDelegate.handleNoticeAction()`. Actions are currently hardcoded in
  the view, branched per kind.
- Surfaces: popover card + panel `NoticeBanner` (`UserNoticeView.swift`),
  menu-bar badge (`MenuBarIconState`), right-click fallback menu row
  (`MenuBarController`).
- No notice history / Logs view exists.

### Requirements

1. **Click opens the popover; "Later" clears the icon, keeps it listed.**
   (Refined 2026-06-27 — supersedes the original "immediately disappears on click".)
   Clicking a notice in the menu or history list opens the main popover window
   focused on that notice, but does NOT dismiss it: it stays in the menu and
   history with the menu-bar icon badge still lit. Pressing **"Later"** clears the
   icon badge (the icon stops warning) but KEEPS the notice in the menu and history;
   it stays that way until the same trigger fires again, which re-lights the icon.
   "Later" is a soft snooze of the icon, not a hide.

2. **Generic core + per-notice customization.** Move action definitions out of
   the view and into the notice model. A notice kind should declare its own
   actions as data (id, title, role/style, handler), so the core engine renders
   any kind without a per-kind switch in the UI. Examples:
   - Screen-capture-from-folder permission: `Disable Screen Capture From
     Folders`, `Stop watching FOLDER`, `Grant permission` — each its own action.
   - Image size limit: `Change limit`, `Don't show again`.
   Adding a new kind = define its title/message + action list, no UI changes.

3. **Same actions in compact surfaces, with truncation.** The action buttons
   render in the menu and history rows too, not just the popover. When there
   isn't room for every button's full label, truncate labels (`Disable
   Screen...`) rather than dropping buttons or wrapping. Full label stays in the
   popover and on hover/tooltip.

4. **Close vs. Later vs. suppress.** The close button (`x` in the menu / history /
   popover row) removes the notice from the menu and history (hides it), but does
   NOT permanently suppress it: the same notice reappears when its trigger fires
   again (e.g. screen-capture-from-folder permission is still needed). This is
   distinct from **"Later"** (req 1: clears only the icon badge, keeps the notice
   listed) and from **"Don't show again"** (the existing advisory-only suppression
   path, which must stay blocked for permission kinds — `NoticeCenter.suppress`
   guard, release blocker if violated). Both ✕ and Later are per-occurrence and
   re-triggerable; only "Don't show again" mutes a kind.

   Surface model: the menu-bar **icon badge** reflects the **Active** notices only;
   the **menu row + history banner** show **Active + Snoozed** (Later); the
   **popover inbox** holds Active + Snoozed + closed-this-session. Every gesture
   (post, open, Later, ✕, suppress, resolve, re-trigger, each action) is recorded
   in the Logs (req 5).

5. **Settings ▸ Logs section.** Add a separate Logs section in Settings that
   lists every notice that fired, the user action taken on it (or none), plus
   selected app log messages and errors. This is a history/audit view.

### Constraints (do not regress)
- A notice carries METADATA ONLY (kind, byte cap, source app name, folder name).
  Never clipboard content. Nothing logged with content — this applies to the new
  Logs view too: log the kind and action, never the copied payload.
- Permission/action-needed kinds can never enter `AppSettings.suppressedNotices`.
- Core (`NoticeCenter`/`UserNotice`) stays UI-free and unit-testable; keep action
  handlers injectable rather than reaching into AppKit from the core.

### Open questions to confirm before building
- ~~Req 1: when a notice is clicked and opened, is it gone from the menu/history?~~
  **Resolved (2026-06-27):** clicking does NOT remove it. "Later" clears only the
  icon badge (keeps it listed); ✕ removes it from the menu/history; both are
  re-triggerable per occurrence (not a session-only wipe, not a suppress). See the
  refined req 1 / req 4 above and `PROGRESS.md` open-question 1.
- Logs retention: how long do log entries persist, and are they encrypted at rest
  like clips, or plaintext metadata? Is there a clear/export action?
- Do app log messages and errors come from an existing logger, or does this
  introduce one? Define the severity levels shown.

# Issues fix

- App on start request permissions, but should not request anything and requries permissions should be requests by notification.
- Warnin in terminal: `2026-06-28 14:41:32.614 CopyNestApp[94741:41246381] WARNING: Application performed a reentrant operation in its NSTableView delegate. This warning will become an assert in the future.`
- Logs in settings add offset for left panel, left panel should not change it's size in any options.
- Grand permission for screen capture don't really grand permission and didn't show window when permission may be granded as call it from logs.
- Notification in logs never update. e.g. User disable screen capture (logs mark this astin as user select), but notification still extists and user grand permission in logs. Here 2 questions (need to figure out why notification not disapear after user select somthing): 
   1. Why this notification still active.
   2. Why user may click to other button if logs marked it as user selected.
- Search button in logs settings do nothing, not search area at all.
- Checkbox in menu disable insoccect function: Should disables screen capture at all, but it disable only screen capture from folder
   - Checkbox not follow OS design: Missing blue colors on enable and should be alight to right when text to left
- Wrong design of `pause`, `lock` and `settings` buttons, it should take all space and ther hight should 3 time more (refer to design).
- Never capture settings broken. Nothing display there.

# Issues fix details

Fix the following issues in CopyNest. These are bug reports and design corrections, not new features. Investigate root causes before patching, especially the notification-state items.

### Permissions
1. **Don't request permissions at launch.** The app currently prompts for permissions on startup. It should request nothing on launch. Each permission should be requested on demand, triggered by a notification (the in-app `NoticeCenter` action), at the moment the feature actually needs it.
2. **"Grant permission" for screen capture is broken.** When triggered from the Logs view, the Grant Permission button doesn't actually grant the permission and never shows the macOS system permission dialog. It should surface the real system prompt (or open the correct Settings pane) so the permission can be granted.

### Logs view (in Settings)
3. **Left panel must have a fixed width.** Opening the Logs section adds a horizontal offset to the sidebar / left panel. The left panel should keep a constant width across every Settings option and never resize.
4. **Notifications in Logs never update.** When the user makes a choice (e.g. disables screen capture, which logs record as a user selection), the notification doesn't clear and the Grant Permission action stays clickable. Investigate and answer two things, then fix:
   - Why does the notification stay active after the user has already made a selection?
   - Why is the other action button still clickable when logs already mark the choice as made? (The notification and its actions should reflect the resolved state.)
5. **Search does nothing.** The search button in Logs settings has no effect, and there's no search field / search area rendered at all. It should filter the log entries.

### Menu bar
6. **Checkbox disables the wrong thing.** The menu checkbox is meant to disable screen capture entirely, but it only disables screen capture *from the watched folder*. It should turn off all screen capture. (Note: confirm whether this is the clipboard-image capture toggle vs. the folder-watch toggle, since CopyNest has both.)
7. **Checkbox doesn't match macOS styling.** It's missing the blue fill when enabled, and when the label is on the left the checkbox should be right-aligned.

### Buttons and layout
8. **Pause / Lock / Settings buttons have the wrong layout.** They should span the full available width and be about 3x taller. Match the approved design (please point me to which mockup in `docs/ui/` so I match the right one).

### Settings
9. **"Never Capture" settings panel is broken.** Nothing renders in it. It should show its content.

### Terminal warning
10. **Reentrant NSTableView delegate warning.** Fix:
    ```
    WARNING: Application performed a reentrant operation in its NSTableView delegate.
    This warning will become an assert in the future.
    ```
    This usually means a delegate/data-source method is mutating the table (reload, insert, model change) during a callback. Find the reentrant call and defer the mutation.

# New issue
1. Logs settings layouts wrong
2. Notification heven open popover window
3. Notification in menu never grang permission
5. Secrets issues:
   - ugly hide pattern (need follow macos style ******)
   - protect and show buttons in different positions
   - show button requires pwd which close history and never show secret
6. Lock brolen at all
7. Pause capture cannot be resumed. ✅ Fixed (fix-15). Root cause: `togglePause` drove pause via two unstructured Tasks (a pause Task calling `poller.stop()`, a separate resume Task calling `startPolling` → `poller.start()`); if the resume Task won the race and ran first, `start()` saw a live task and no-op'd, then the still-pending pause Task's `stop()` landed after and killed the loop for good. Replaced with one Task that awaits `PasteboardPoller.setPaused`/`ScreenshotWatcher.setPaused` in order, which has no stop/start ordering to lose. Widened along the way per fix-15's own scope: pause now also suspends folder-watch ingestion, and resume never replays what changed on the pasteboard or in a watched folder during the pause.

## secret fixes
lets fix secrets:
   1. ugly hide pattern (need follow macos style ******)
   2. protect and show buttons in different positions, should be the
   3. show button requires user allowes via password or fingerprint (when enabled) which close history and never show secret. In this case history
   windows shouldn't closed.
   4. Show other secrets should hide others.
   5. protected records should have the same exrired time that original record not a 1 minute.
   Use plan-loop skill to prepare plan and implement fixes

6. Increae of default secret length from 8 to 16
7. Option to show real sectet size which mark sertet, but keep the same size: 123456 -> ******, 123 -> ***
8. Options of mask selector to show some part of sectres to indetification: ****567, 1234****, 1234****6789 (w/o show real secter size option shown information should affect default secret length). 
9. Be default should be used mask which hide all and `show real sectet size` disabled.

  