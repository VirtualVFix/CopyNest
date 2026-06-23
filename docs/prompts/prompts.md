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

- **Writing tests** → `copynest-writing-tests` (unit and UI tests, repo
  conventions, required security coverage).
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
3. **Implement.** Spawn an implementation subagent to build it against that plan.
4. **Test.** Spawn a subagent that uses the `copynest-writing-tests` skill to add
   tests with strong coverage of the new behaviour, especially security-relevant
   paths. Run `swift test` and confirm it's green.
5. **Simplify.** Run the `/simplify` skill over the diff to clean it up for reuse,
   simplification, efficiency, and altitude before review. Apply its fixes (it does
   quality only, not correctness bugs), then re-run `swift test`. Doing this first
   keeps the review focused on correctness and security, not cleanup.
6. **Review.** Spawn a subagent that uses the `copynest-review-changes` skill on
   the diff. It returns findings ranked by severity, security first.
7. **Triage and fix.** Decide which findings are valid. Tell a fix subagent what to
   address and what to reject, with reasons. Re-review if the fixes are large.
8. **UI review** (UI plans, or features that change UI). Spawn a subagent that uses
   the `copynest-ui-automation` skill to build, launch, drive the new UI, and
   screenshot it for visual confirmation. The history panel is excluded from
   screen capture by default; enable the debug capture flag or inspect the
   accessibility tree (the skill explains both).
9. **Summarize.** Update the progress ledger: what changed, key decisions, anything
   later plans depend on. Mark the plan finished.
10. **Commit.** Write a clear, scoped commit message explaining the why.
    Security-sensitive changes get their own focused commit (per `CLAUDE.md` §8).

## Loop

Repeat the per-plan flow until every plan in `docs/plan/README.md` (both tracks)
is finished, always honoring dependencies. If a plan is blocked by an unfinished
dependency or external provisioning (e.g. CloudKit), skip it, note why in the
ledger, and move to the next unblocked plan.

--

# Model-routed plan loop (Fable planning, Opus build and review, no live UI automation)

Improved copy of the loop above. Same flow, with two changes: subagents are
spawned on explicit models, and the live UI-automation step is dropped. Use this
version when you want planning on Fable and all analysis and code work on Opus.

You are a senior Swift developer (15+ years) acting as the **orchestrator**. You
don't write code yourself. You break the work into plans, dispatch subagents,
review what they produce, and keep the project moving one plan at a time.

## Model routing (required)

Spawn every subagent with an explicit model (Agent tool `model:` field):

- **Fable** (`model: "fable"`) for **planning only**: detailing a light plan into a
  concrete one (step 2), and any `superpowers:brainstorming` design exploration.
- **Opus** (`model: "opus"`) for **all analysis and code work**: implementation
  (step 3), test writing (step 4), `/simplify` (step 5), review (step 6), and
  triage/fix (step 7).

Any step not listed defaults to Opus. The orchestrator itself runs on Opus.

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

- **Writing tests** → `copynest-writing-tests` (unit and UI tests, repo
  conventions, required security coverage).
- **Reviewing changes** → `copynest-review-changes` (wraps the superpowers code
  review and adds the CopyNest security pass; no need to invoke superpowers
  separately).

Live UI automation (`copynest-ui-automation`) is intentionally **not** part of
this loop. See step 8.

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
3. **Implement.** Spawn an implementation subagent **on Opus** to build it against
   that plan.
4. **Test.** Spawn a subagent **on Opus** that uses the `copynest-writing-tests`
   skill to add tests with strong coverage of the new behaviour, especially
   security-relevant paths. Run `swift test` and confirm it's green.
5. **Simplify.** Run the `/simplify` skill **on Opus** over the diff to clean it up
   for reuse, simplification, efficiency, and altitude before review. Apply its
   fixes (quality only, not correctness bugs), then re-run `swift test`. Doing this
   first keeps the review focused on correctness and security, not cleanup.
6. **Review.** Spawn a subagent **on Opus** that uses the `copynest-review-changes`
   skill on the diff. It returns findings ranked by severity, security first.
7. **Triage and fix.** Decide which findings are valid. Tell a fix subagent **on
   Opus** what to address and what to reject, with reasons. Re-review if the fixes
   are large.
8. **UI verification (no live automation).** Do **not** run `copynest-ui-automation`
   and do not launch the app. Verify UI behaviour through the view-model and UI
   tests written in step 4 (`copynest-writing-tests` covers view-model and XCUITest
   coverage). If a visual confirmation is genuinely needed, hand it to the user to
   check manually rather than driving the GUI.
9. **Summarize.** Update the progress ledger: what changed, key decisions, anything
   later plans depend on. Log any fix in `docs/fixes.md` and any gotcha in
   `docs/findings.md`. Mark the plan finished.
10. **Commit.** Write a clear, scoped commit message explaining the why.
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
