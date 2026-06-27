# Feature 08 · NaturalLanguage PII tagging

**Track:** Feature  **Order:** 8  **Status:** Done* (2026-06-14; tag-only, masking policy → feature-08b; user live pass pending; see PROGRESS.md)  **Depends on:** none

## Goal

Tag names, addresses, and phone numbers so the user can filter them and set
category-specific TTLs. This is the missing classifier layer (tag, not redact).

## Steps

1. Add an `NLTagger` / `NLLanguageRecognizer` stage after the entropy layer.
2. Emit labels for person names, postal addresses, and phone numbers.
3. Tag only (no auto-redaction); feed the labels into filtering and TTL rules.
4. Cover EN to start; widen to EN/RU/ES/DE/FR for v1.1.

## Needs

No permission. `NaturalLanguage` framework.

## Find the detail

- `docs/feature-implementation.md` §5 (NaturalLanguage PII layer)
- `docs/design.md` §6.3 (layer 5), §7.1
- code: `Classifier/Classifier.swift` (new stage), `Models/ClassifierLabel.swift`

## Done when

- A copied address or phone number carries a PII label.
- Labels are filterable and drive category TTLs; nothing is auto-dropped.
