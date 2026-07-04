# Fix 23 · Docs status sync (post-audit)

**Track:** Fix  **Order:** 53  **Status:** Planned  **Depends on:** run after the code-fix plans (fix-09..fix-22); the App Store plans (infra-04/05) run after this and carry their own doc updates (design.md §7.5, feature-implementation.md)

## Why

2026-07-04 audit, docs findings. The ledger is truthful, but the narrative docs
carry stale claims, several saying the opposite of shipped code. An auditor
reading them would mistrust shipped security features:

- `docs/design.md` §0.5:58 claims fresh installs ship folder-watch ON with
  Desktop seeded; code ships it OFF (`Settings.swift:230-231`, the fix-04
  consent-first flip). The "Stubbed or not yet built" list (lines 64-84) still
  marks FTS5, paste transforms, update notes, About, rich popover, ui-18/ui-19 as
  absent, and line 73 says lockNow does not wipe (feature-05 wipes).
- `docs/design.md` §0.5:56/72 and §6.5(2):386 still conflate SCStream/Touch-ID
  reveal with feature-04 (closed differently; reveal shipped in feature-05).
- `docs/design.md` §6.5 claims items 3 (input-source audit) and 4 (drag-out
  guard) exist ("these four together close the leak path"); neither has any code.
  Mark them planned explicitly.
- `docs/ui-design.md` §9:852-856 says lock is PLANNED and doesn't wipe,
  contradicting its own inventory row 68 (SHIPPED feature-05); similar stale
  PLANNED rows at 321, 348, 786-789, 73-74; line 69 cites the deleted
  `OnboardingView.swift`; line 603 has the pre-SettingsLayout window sizing;
  132/179-180 lag `MenuBarIconState`.
- `docs/feature-implementation.md:72` says OCR is planned (feature-09 shipped).
- `docs/plan/README.md` snapshot rows lag (ui-12, ui-19 done*).
- `CLAUDE.md` §2 tree omits `docs/components/`, `docs/findings.md`,
  `docs/fixes.md`.

## Steps

1. Rewrite `docs/design.md` §0.5 against the ledger (shipped table is current;
   fix the stubbed list, the folder-watch default, the feature-04/05 split).
2. Correct §6.5: keep the shipped mitigations, mark 3 and 4 as planned, drop the
   "together close the leak path" overclaim.
3. Sweep `docs/ui-design.md` statuses against PROGRESS.md; fix the dead
   Onboarding reference and the window-sizing line; note the fix-09 mask glyph
   change if it landed by then.
4. Fix the `feature-implementation.md` OCR row and re-check its status column
   end-to-end.
5. Update the `CLAUDE.md` §2 tree; sync `docs/plan/README.md` snapshot rows.
6. Where an audit-batch fix changed behavior (popover lock, dedupe bump, pause,
   `.default` mapping, entitlements), verify the touched docs describe the new
   behavior (each plan's own doc pass should have done it; this is the
   consistency sweep).

## Needs

- Docs only, no code. Follow the repo markdown rules and humanize style; use the
  copynest-docs skill. Security framing matters: docs must not promise a
  guarantee code doesn't deliver (CLAUDE.md §9 "security is the spec").

## Find the detail

- The 2026-07-04 audit docs-consistency report (section 3) has the full
  line-by-line list; `docs/plan/PROGRESS.md` is the status authority.

## Done when

- No doc claims a security behavior the code lacks, and no shipped security
  behavior is documented as missing; statuses match the ledger; the §6.5 claims
  match reality.
