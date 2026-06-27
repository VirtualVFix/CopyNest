# Feature 10 · SQLCipher whole-DB encryption

**Track:** Feature  **Order:** 10  **Status:** Blocked (feasibility proven; needs a GRDB-fork strategy decision; see PROGRESS.md + the -detailed plan)  **Depends on:** none

## Goal

Encrypt the metadata columns too, not just payload bytes. Today `prepareDatabase`
is a no-op and `PRAGMA key` is commented out, so the on-disk schema is cleartext.

## Steps

1. Build GRDB with SQLCipher (`SQLITE_HAS_CODEC=1`) as a build-time wiring step.
2. Set `PRAGMA key` from the Keychain master key in `prepareDatabase`.
3. Verify under App Sandbox + Hardened Runtime on Apple silicon and Intel (Tahoe).

## Needs

No new permission. Build-system change (link SQLCipher).

## Find the detail

- `docs/feature-implementation.md` §6 (SQLCipher)
- `docs/design.md` §0.5, §5.3, §6.2 (implementation status note)
- code: `Storage/ClipStore.swift` (`prepareDatabase`, the commented `PRAGMA key`)

## Done when

- Copy `clipboard.sqlite` off-device: it is unreadable without the Keychain key
  (no metadata, no hashes). That is the acceptance test.
