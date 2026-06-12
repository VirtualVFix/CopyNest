# Feature 09 · OCR image text (Vision)

**Track:** Feature  **Order:** 9  **Status:** Done (2026-06-13, see PROGRESS.md)  **Depends on:** F3 (FTS5 search)

## Goal

Make image clips searchable by the text inside them.

## Steps

1. Run `VNRecognizeTextRequest` on image clips (including screenshot-relay items).
2. Store the recognized text alongside the clip (encrypted like any payload).
3. Feed the OCR text into the FTS5 index (F3).
4. Gate it behind an opt-in setting (cost + privacy).

## Needs

No permission (operates on image bytes already stored). `Vision` framework.

## Find the detail

- `docs/feature-implementation.md` §5 (OCR)
- `docs/design.md` §5.3, §7.1 (Vision)
- code: new helper in `Classifier/` or `Capture/`; index hook from F3;
  `Capture/ScreenshotWatcher.swift` for relayed images

## Done when

- Searching a word visible in a screenshot finds that clip.
- OCR is off unless the user enables it.
