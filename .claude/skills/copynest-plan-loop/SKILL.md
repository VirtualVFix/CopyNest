---
name: copynest-plan-loop
description: >-
  Orchestrate CopyNest implementation work the way docs/prompts/prompts.md "Plan
  loop" prescribes: design variants → plan files → Opus-driven build/test/review
  loop. Use this whenever the user wants to turn an idea into shipped CopyNest
  code through the plan system, in any of three modes. (A) DESIGN: "explore UI
  variants", "mock up a new screen/affordance", "build a gallery" → variants in
  docs/ui/gallery.html, then on approval promote to ux-design.html and write UI +
  feature plans. (B) PLAN-ONLY: "write a plan", "create a feature plan", "plan
  this feature", "add a plan for X" → feature plan files + docs, no UI design. (C)
  IMPLEMENT: "implement the plans", "run the plan loop", "build feature-07 /
  ui-12", "work through docs/plan", "execute the selected plans" → pick which
  plans, ask whether to drive the live UI, then loop each one through
  detail→test-first build (TDD)→coverage→simplify→docs→review→fix→summarize→commit
  on Opus. Reach for
  this skill even when the user just names a plan id and says "do it". The
  orchestrator dispatches subagents and never writes the code itself.
---

# CopyNest plan loop

You are the **orchestrator**. You don't write feature code yourself. You break
work into plans, dispatch subagents on explicit models, review what they produce,
and move one plan at a time. This skill encodes the `docs/prompts/prompts.md`
"Plan loop (Opus planning, build, and review)" approach as a repeatable workflow
with three modes.

The reason this skill exists: CopyNest is a secure clipboard manager, so plans,
design docs, and the ledger have to stay in lockstep with the security spec, and
the build/review loop has to be disciplined. Doing this ad hoc drifts the docs and
skips the review pass. Security is the spec (`CLAUDE.md` §6).

## Pick the mode

Match the user's intent to one mode. If it's ambiguous, ask which they want before
starting. Don't blend modes in one run.

| Mode | User wants | Produces |
|---|---|---|
| **A — Design + plans** | new/changed UI affordance, "show me variants", a gallery | variants in `gallery.html` → (approval) → `ux-design.html` + UI **and** feature plans + docs |
| **B — Feature plans only** | a feature with no new UI design to explore | feature plan file(s) + updated docs, no gallery step |
| **C — Implement** | turn existing plans into shipped code | code, tests, review, commit, updated ledger — one plan at a time |

Mode C is the loop; A and B produce the plans that C consumes. A run that creates
plans (A or B) should normally stop after the plans exist and let the user kick
off C separately, so they can review the plans first.

## Shared rules (every mode)

**Read the context before doing anything.** Don't plan or build blind.
- `CLAUDE.md` — security spec, macOS version matrix, build/test/git rules. Follow it.
- `docs/design.md` (architecture, security, storage, sync, entitlements),
  `docs/ui-design.md` (UI spec), `docs/ui/ux-design.html` (rendered mockups),
  `docs/ui/ui-tech-spec.md`, `docs/feature-implementation.md` (feature/status sheet).
- `docs/plan/README.md` — build order + per-plan dependencies (both tracks).
- `docs/plan/PROGRESS.md` — the execution ledger and the **authority** on status.

**Model routing.** Spawn every subagent on Opus (Agent tool `model: "opus"`),
matching the prompt. The orchestrator runs on Opus too. (The base prompt routed
planning to Fable once; it's all Opus now.)

**Subagent skills.** Tell each subagent to invoke the matching skill and follow it:
- test-first implementation → `copynest-tdd` (red → green → refactor)
- test craft + coverage expansion → `copynest-writing-tests`
- docs (per-component, cross-linked, diagrams) → `copynest-docs`
- review → `copynest-review-changes` (it wraps the superpowers review + the
  CopyNest security pass; don't invoke superpowers separately)
- live UI (Mode C, only if the user opts in — see the gate) → `copynest-ui-automation`
- non-trivial design exploration → the planning subagent may use `superpowers:brainstorming`

**Test-first is non-negotiable.** Implementation is test-driven (`copynest-tdd`): a
behavior gets a failing test before its code, and security-safety tests (store /
skip / crypto / paste / reveal / lock) are driven first. Coverage is widened after
green (`copynest-writing-tests`). On the capture/skip/crypto paths a vacuous test
hides a leak, so the red step (seeing the test fail) is the point, not overhead.

**Discipline.** One plan at a time (concurrent plans collide). Respect
dependencies from `README.md` — confirm a plan's deps are done before starting it.
Work on `dev` or a feature branch, never `main` (`CLAUDE.md` §8). Verify before
claiming done: `swift build` and `swift test` must pass, and you must see the
green output, not assume it. Keep `PROGRESS.md` current.

---

## Mode A — Design variants → UI + feature plans

For a new or changed UI affordance where the look is worth exploring first. Don't
invent a new visual language; extend the one in `ux-design.html`.

1. **Explore variants.** Build a few distinct variants of each addition in
   `docs/ui/gallery.html` — the single-file variant-comparison surface, assembled
   by `docs/ui/build-single.py` (it's one self-contained file because macOS blocks
   cross-file `file://` navigation inside the Google Drive folder). Reuse the
   existing patterns, naming, and spacing from `ux-design.html`. The `docs/ui/*.py`
   builders are churny and Drive sync rewrites files, so open the result and
   confirm it actually renders before handing it over.
2. **STOP for approval.** Show the user the variants and wait for them to pick.
   This is a hard gate. Do not promote, edit other docs, or write plans until they
   approve. Use `AskUserQuestion` if a clean pick helps.
3. **Promote the chosen design.** Fold the approved variant(s) into the
   consolidated `docs/ui/ux-design.html` (generated by `docs/ui/build-design.py`;
   `build.py` inlines the shared `assets/` CSS/JS). Edit the source the builder
   reads, then re-run it, rather than hand-patching generated HTML.
4. **Update the docs.** Reflect the approved design in `docs/ui-design.md`,
   `docs/design.md`, and `docs/ui/ui-tech-spec.md` if affected. Keep them
   consistent with the surrounding docs.
5. **Write the plans.** Add **light** plan files under `docs/plan/` for the UI work
   and every feature it needs (see "Plan file format"). Slot each into
   `docs/plan/README.md` with its track and dependencies, add a row to the
   `PROGRESS.md` execution table as `todo`, and cross-reference related plans/docs.
   Update `docs/feature-implementation.md` if the feature sheet tracks it.

Then stop and let the user start Mode C when they're ready.

---

## Mode B — Feature plans only

For backend/logic work with no new UI design to explore (or where the UI is
already specced). Same as Mode A without the gallery and approval gate.

1. **Gather the spec.** Read the relevant design docs. If intent is fuzzy, use
   `superpowers:brainstorming` to nail the requirements before writing.
2. **Write the light plan(s).** One file per feature under `docs/plan/`, following
   the existing format.
3. **Fill the docs.** Slot into `docs/plan/README.md` (track + deps), add the
   `todo` row to `PROGRESS.md`, update `docs/design.md` (if architecture changes)
   and `docs/feature-implementation.md`.

Then stop and let the user start Mode C.

---

## Mode C — Implement (the loop)

Turn existing plans into shipped code. Two gates up front, then the per-plan loop.

### Gate 1 — Which plans?

List the unblocked plans from `docs/plan/README.md` / `PROGRESS.md` (status `todo`
or `next`, with dependencies satisfied) and **ask the user which to implement**
(`AskUserQuestion`). Don't assume "all". If they named specific ids ("do ui-16 and
feature-14"), confirm the dependency order and proceed. Respect dependencies: a
plan whose deps aren't done is not eligible — say so rather than silently building
out of order.

### Gate 2 — Live UI automation?

The base prompt drops live UI automation. This skill does **not** decide for the
user: **if the user hasn't said whether to validate in the live UI, ask them**
(`AskUserQuestion`, yes/no). Never drive or screenshot the running app without an
explicit yes (`copynest-ui-automation` needs Accessibility + Screen Recording, and
the user often prefers to verify the UI themselves).
- **Yes** → step 8 runs `copynest-ui-automation` for UI plans / UI-affecting features.
- **No** → step 8 is view-model + UI tests only; hand any genuinely visual check to
  the user to confirm manually.

Record the choice so you don't re-ask every plan in the same run.

### Per-plan flow

For each selected plan, in dependency order:

1. **Select and record.** Mark it `in progress` in `PROGRESS.md`.
2. **Detail the plan.** Spawn a planning subagent on Opus (`ultrathink`) to expand
   the light plan into a concrete `docs/plan/<plan>-detailed.md` (matching the
   existing detailed-plan files). It reads the design docs and follows `CLAUDE.md`.
   Skip this only when the light plan is already concrete enough to build from
   (feature-04 did, after an audit found it already shipped) — note that in the
   ledger rather than writing a detail file for its own sake.
3. **Implement, test-first.** Spawn an implementation subagent on Opus that invokes
   `copynest-tdd` and builds against the detailed plan red → green → refactor: for
   each behavior, a failing test first, the minimal code to pass, then cleanup. No
   production code for a behavior before a failing test exists. Security-relevant
   behavior is driven secret-safety-test-first (the test must be seen to fail).
4. **Expand coverage.** Spawn an Opus subagent that uses `copynest-writing-tests` to
   fix/tighten the step-3 spec tests and add the cases TDD didn't (every branch,
   edge/error paths, the full security matrix). Run `swift test`, confirm green.
5. **Simplify.** Run `/simplify` on Opus over the diff (quality only, not bug
   hunting), apply fixes, re-run `swift test`. Doing this first keeps the review on
   correctness and security.
6. **Document.** Spawn an Opus subagent that uses `copynest-docs` to bring `docs/`
   in line with the change: per-component docs created/updated under
   `docs/components/`, cross-links + a table of contents, mermaid diagrams, and the
   index/monolith docs (`design.md`, `ui-design.md`, `feature-implementation.md`)
   fixed for accuracy — all under the `~/.claude/CLAUDE.md` md rules and the
   humanize style. This runs right before review on purpose: the review then covers
   the docs too, and the doc pass often surfaces a stale invariant worth fixing in
   code. (The ledger/plan-status bookkeeping is still step 10; this is the prose +
   diagrams.)
7. **Review.** Spawn an Opus subagent that uses `copynest-review-changes` on the
   diff. Findings come back ranked by severity, security first.
8. **Triage and fix.** Decide which findings are valid; tell a fix subagent on Opus
   what to address and what to reject, with reasons. Re-review if the fixes are large.
9. **UI verification.** Per Gate 2: either `copynest-ui-automation` (opted in) or
   tests-only + manual handoff (opted out).
10. **Summarize.** Mark the plan done in **all three** places, or the records drift
    (early plans left their light-file status at "Planned" while PROGRESS said done):
    (a) `PROGRESS.md` — flip the table row and append a per-plan log entry (what
    changed, key decisions, anything later plans depend on); (b) `docs/plan/README.md`
    status snapshot; (c) the light plan file's own `**Status:**` header → `Done` /
    `Done*` with the date and a one-line note (`*` = code done, user live UI pass
    pending). `PROGRESS.md` is the authority if they ever disagree. Log fixes/gotchas
    in `docs/fixes.md` / `docs/findings.md` if the change warrants it.
11. **Commit.** Only after the user's go-ahead (the project rule is: don't commit
    without explicit approval). Write a scoped commit message explaining the *why*;
    security-sensitive changes get their own focused commit (`CLAUDE.md` §8). Don't
    open a PR unless asked.

### Loop

Repeat for each selected plan, honoring dependencies. If a plan turns out blocked
by an unfinished dependency or external provisioning (e.g. a CloudKit container),
skip it, note why in `PROGRESS.md`, and move to the next eligible one.

---

## Plan file format

Match the existing light plans (e.g. `docs/plan/ui-16-screenshot-capture-toggle.md`).
The light plan is what Modes A/B produce; the `-detailed.md` is produced in Mode C
step 2.

```markdown
# <Track> <NN> · <Title>

**Track:** Feature|UI  **Order:** <NN>  **Status:** Planned  **Depends on:** <ids or none>

## Goal
What and why, in a sentence or two.

## Steps
1. ...
2. ...

## Needs
Permissions, key APIs, what it reuses. Security notes (CLAUDE.md §6) if it touches
capture/classify/crypto/entitlements.

## Find the detail
- docs/design.md §..., docs/ui-design.md §..., code paths to read

## Done when
- Concrete, checkable criteria (the review and tests verify these).
```

Naming follows the repo: `feature-NN-<slug>.md` / `ui-NN-<slug>.md` /
`fix-NN-<slug>.md`, with the `-detailed.md` sibling added during implementation.

## Writing style for docs and commits

Plain and direct (the repo's humanize rule): no em dashes in prose, no AI-tell
vocabulary (`leverage`, `seamless`, `robust` outside code, `comprehensive`,
`crucial`, `delve`, `realm`, snappy triads, "it's not just X, it's Y"). State the
point. Match the voice of the existing plans and ledger entries.
