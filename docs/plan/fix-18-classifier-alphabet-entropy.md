# Fix 18 · Alphabet-aware entropy detection (hex secrets)

**Track:** Fix  **Order:** 48  **Status:** Done (2026-07-24; explicit hex rule + .hexSecret label, hex-over-IBAN precedence; review SHIP)  **Depends on:** none

## Why

2026-07-04 audit, capture finding 6. The entropy rule uses a flat 4.0 bits/char
threshold (`Classifier.swift:69-77`), which is the theoretical maximum for a
16-symbol alphabet. A real random hex token always measures below it (64-char hex
~3.8-3.95, 32-char ~3.6-3.7), so a copied 64-char hex API key or session token
with no `KEY=`/keyword context lands as plain `.text`: previewable, indexed, 7-day
TTL. Only mixed-case/base64-ish tokens clear the bar today (the pinned test token
at `ClassifierTests.swift:43` is mixed-case).

## Steps

1. Make the entropy check alphabet-aware: classify the candidate's charset
   (hex, base32, base64/mixed, digits) and compare measured entropy against a
   per-alphabet threshold, or add the explicit rule "single-case hex-only, length
   >= 32 → secret-shaped".
2. Handle the deliberate false-positive trade-offs in the detail phase and record
   them: canonical UUIDs (8-4-4-4-12 hex with dashes) are extremely common
   non-secret copies; git commit SHAs (40/64 hex) are borderline. Recommendation:
   exclude the canonical dashed-UUID format, treat bare 32+ hex as secret-shaped
   (a credential-shaped row is maskable and revealable, never dropped, so the cost
   of a false positive is one reveal click).
3. Extend the classifier test matrix: hex API keys, session tokens, SHA-256 hex,
   UUIDs, short hex color codes (must stay `.text`), digits-only strings.

## Needs

- No new permissions; pure `CopyNestCore` classifier change behind the existing
  rule seam. Security-relevant: this decides whether a secret is masked (CLAUDE.md
  §6), so it is test-first with the failing secret-shape test written before the
  rule.

## Find the detail

- `Sources/CopyNestCore/Classifier/Classifier.swift:69-77`
- `Sources/CopyNestCore/Classifier/ShannonEntropy.swift`
- `Tests/CopyNestCoreTests/ClassifierTests.swift` (token cases), `LuhnTests.swift`
  (pattern for table-driven rule tests)

## Done when

- A 64-char single-case hex token classifies secret-shaped (masked preview, not
  indexed); dashed UUIDs and short hex stay `.text`; the matrix is pinned by
  table-driven tests, red seen first.
- `swift build` + `swift test` green.
