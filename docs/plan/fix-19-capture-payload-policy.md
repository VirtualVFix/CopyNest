# Fix 19 · Oversized non-image sibling policy

**Track:** Fix  **Order:** 49  **Status:** Done (2026-07-24; accumulate-and-continue sibling policy + oversizedTextSkipped advisory + text-cap picker; review SHIP)  **Depends on:** fix-13 (payload loop)

## Why

2026-07-04 audit, capture finding 7. Oversized image representations are correctly
skipped per-sibling (keep the fitting PNG, drop the huge TIFF), but one oversized
NON-image representation aborts the whole capture
(`CaptureCoordinator.swift:232-234`): copying an image from a browser that also
puts a >4 MB `public.html` (inline data-URI) on the pasteboard drops the entire
clip as `.oversizedText`, including the small plain text and the fitting PNG. The
user silently loses the copy; `.oversizedText` maps to no notice
(`AppDelegate.swift:248-253`), only a log line.

## Steps

1. Apply the image-sibling policy uniformly: an oversized non-image representation
   is dropped individually; the capture proceeds with every representation that
   fits.
2. Skip-and-notify only when NOTHING fits, mirroring the image path
   (`oversizedImageSkipped`); decide in the detail phase whether text-only
   oversized reuses that advisory kind or gets a text-specific one, and keep it
   suppressible (advisory, metadata only: byte cap, source name).
3. Keep the ui-12 ordering invariant: the `captureClipboardImages` gate still runs
   before any size check, so a disabled feature never emits a notice.

## Needs

- No new permissions. Notices stay metadata-only (CLAUDE.md §6).
- Test-first: image + huge HTML sibling stores text+image and drops the HTML;
  everything-oversized skips with one advisory; disabled image capture still
  emits nothing.

## Find the detail

- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:205-258`
- `Sources/CopyNestApp/AppDelegate.swift:248-253` (skip → notice mapping)
- ui-12 plan (notice kinds and the gate-before-size invariant)

## Done when

- No fitting representation is ever lost to an oversized sibling; nothing-fits
  captures surface exactly one advisory; tests pin both plus the disabled-gate
  silence.
- `swift build` + `swift test` green.
