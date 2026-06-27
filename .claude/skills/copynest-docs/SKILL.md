---
name: copynest-docs
description: >-
  Create and update the CopyNest documentation under docs/ so it stays in sync
  with the code: one doc per component, cross-linked, with a table of contents and
  mermaid diagrams, following the Markdown Generation Rules in ~/.claude/CLAUDE.md
  and the humanize writing style. Use this whenever code changed and the docs must
  follow — after implementing or fixing a feature, when the user asks to "document
  this", "write/update the docs", "create component docs", "add a diagram", "fix
  the docs", "add cross-links", or as the documentation step of the plan loop
  (copynest-plan-loop, right before review). It splits monolithic docs by component,
  creates missing component docs, fixes and cross-links existing ones, and adds
  mermaid diagrams. CopyNest handles secrets, so docs must never embed real keys,
  tokens, or clipboard content — only obviously-fake placeholders.
---

# Documenting CopyNest

Docs drift the moment code lands. This skill keeps `docs/` true to the code:
component-split, cross-linked, diagrammed, and written in plain engineer prose.
Accuracy is the whole point, so read the source you're documenting and describe
what's actually there. Never invent an API, a flag, or a flow.

Security carries over from the product: CopyNest exists to protect secrets, so a
doc must never contain a real key, token, master-key value, or real clipboard
content. Any example secret is an obviously-fake placeholder (`ghp_EXAMPLE…`,
`sk_live_FAKE…`).

## Step 1 — Find what changed, map it to components

Start from the diff, not from memory:

```bash
git diff main...HEAD --stat        # or the working-tree diff / the just-finished plan
```

Map each changed source path to its component. One component = one doc. The
taxonomy follows the `Sources/` tree:

| Source dir | Component doc |
|---|---|
| `CopyNestCore/Capture` | `docs/components/capture-arch.md` |
| `CopyNestCore/Storage` | `docs/components/storage-arch.md` |
| `CopyNestCore/Security` | `docs/components/security-arch.md` |
| `CopyNestCore/Classifier` | `docs/components/classifier-arch.md` |
| `CopyNestCore/Search` *(in Storage today)* | `docs/components/search-arch.md` |
| `CopyNestCore/Transform` (+ `CJSCPrivate`) | `docs/components/transform-arch.md` |
| `CopyNestCore/Notifications` | `docs/components/notifications-arch.md` |
| `CopyNestCore/{Sync,Updates,About,Models}` | one doc each |
| `CopyNestUI/Panel` | `docs/components/ui-panel-arch.md` |
| `CopyNestUI/MenuBar` | `docs/components/ui-menubar-arch.md` |
| `CopyNestUI/Settings` | `docs/components/ui-settings-arch.md` |
| `CopyNestUI/{Notifications,LoginItem,Hotkey,Onboarding,Updates,About,Components}` | one doc each |
| `CopyNestApp` | `docs/components/app-wiring-arch.md` |

`docs/components/` doesn't exist yet; create it on first run. Document only the
components the change actually touched (plus any whose doc is missing and is now
relevant) — don't backfill the whole tree in one pass unless asked.

## Step 2 — Create or update the component doc

For each affected component:
- **Missing** → create the doc.
- **Exists** → update it for the change and fix anything now wrong (stale type
  names, removed APIs, changed flows). Don't rewrite what's still correct.

Cover, per component: its purpose, the key types and their roles, the data flow
through it, the **security invariants** it upholds (the capture/skip/crypto/mask
rules from `CLAUDE.md` §6 are the load-bearing part for this app), its public
surface (the seams other components use), and the plans/tests that own it.

## Step 3 — Follow the Markdown Generation Rules

The authority is **"Markdown Generation Rules" in `~/.claude/CLAUDE.md`** — read
it and apply it. The must-hits:
- **Filename**: `<topic>-<suffix>.md`, lowercase, hyphen-separated. Component
  architecture docs use the `<component>-arch.md` form.
- **H1 then tags**, blank line after the tags. The global tag table
  (`#im360`, `#imav`, …) is for a different project — adapt to a CopyNest
  namespace: `#copynest/<component> #arch` (categories: `#arch`, `#overview`,
  `#research`, `#tests`).
- **Wiki-link TOC** right after the tags, before the intro:
  `> [[storage-arch]]: encrypted history store and queries`. No `.md` extension,
  group with **bold labels** when there are several, never internal anchor links.
- **`## Links`** after the intro: external URLs, then an **Internal** block with
  repo file paths (`Sources/CopyNestCore/Storage/ClipStore.swift`).
- **Spacing**: one blank line before a header (except right after another header
  or at the doc start); no blank line after a `##` header; one blank line around
  bold titles.
- **Tables** for reference data (type lists, settings, UTIs).
- **No `---` for content separation** (headers only); the one allowed `---` is
  above the metadata footer.
- **Code fences carry a language tag** (`swift`, `bash`, `mermaid`).
- **Metadata footer** at file end (`*Generated:` / `*Based:` / `*Prompt:`);
  on later edits append an `*Updated:` block, don't overwrite.

## Step 4 — Table of contents and cross-links

Every doc gets the wiki-link TOC (Step 3) pointing at the related docs. Wire the
graph both ways:
- component ↔ component where they share a seam (capture → storage → classifier →
  search; security underpins storage and the paste/reveal/lock path);
- component ↔ the big docs (`design.md`, `ui-design.md`) and the owning plan
  (`docs/plan/<plan>.md`).
- Keep `docs/components/README.md` as the index: a wiki-link TOC of every
  component doc, so the set is navigable from one place.

Verify each link target exists before finishing (Step 8). A TOC pointing at a
file that isn't there is worse than no TOC.

## Step 5 — Mermaid diagrams

Diagram the structure, don't just prose it. Per the global rules, prefer
`flowchart TD` (top-down); inside subgraphs add `direction TB`, chain siblings
with invisible links (`~~~`), and avoid the `&` fan-out operator (it forces nodes
onto one rank). Good defaults:
- **architecture** per component-arch doc (the types and what calls what);
- **the capture pipeline** as a flow: poll → detect types → skip markers / denied
  source / classify → read → seal → store (this is the security-critical path, so
  the diagram should make the detect-before-read ordering obvious);
- **`sequenceDiagram`** for interactions (paste with Touch-ID gate, lock/panic
  wipe, popover one-tap paste).

Every `mermaid` block must be syntactically valid (Step 8).

## Step 6 — Fix the index/monolith docs

Update the existing big docs for accuracy and link them to the new component docs:
`design.md` (esp. its §0.5 implementation-status list), `feature-implementation.md`
(status sheet), `ui-design.md` (surface inventory). Fix wrong content and add
cross-links to `docs/components/`; do NOT reformat the whole legacy doc into the
component-doc style — that's churn, not value. The component docs are the new
detail; the monoliths stay the overview.

## Step 7 — Humanize the prose

Same writing style the rest of the repo uses (`CLAUDE.md` §7 and the global
anti-LLM rules). Plain, direct, engineer-to-engineer. No em dashes — use a comma,
parentheses, or split the sentence. Drop the AI-tell vocabulary: `delve`,
`leverage` (verb), `seamless(ly)`, `robust` (outside code), `comprehensive`
(filler), `crucial`, `pivotal`, `underscore`, `bolster`, `realm`,
`tapestry`/`landscape` (metaphorical), snappy triads ("fast, safe, and simple"),
"it's not just X, it's Y", and filler openers ("It's worth noting that…"). State
the point.

## Step 8 — Verify before done

- **Links resolve**: every wiki-link and Internal path points at a file that
  exists. List and check them.
- **Mermaid parses**: blocks are fenced ```mermaid and use valid syntax.
- **Md rules hold**: filename, tags+blank line, TOC, Links, spacing, metadata
  footer.
- **Accuracy**: every type/flow/flag described exists in the code you read. No
  fabrication, no real secrets in examples.
