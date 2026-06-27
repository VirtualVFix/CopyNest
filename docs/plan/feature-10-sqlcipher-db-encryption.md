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

## Logging (feature-16)

- When the SQLCipher migration runs, log it once as a metadata-only `maintenance`
  `AppLog` line through the existing migration trail, e.g. `Encrypted store
  migrated (SQLCipher)`, next to the `Database migrated (vN)` lines. One line, no
  content, no key.
- feature-16's `app_log` table lives in the SAME database as `items`/`payloads`,
  so once `PRAGMA key` is set this whole-DB encryption covers the activity log for
  free, resolving the log's plaintext-at-rest note (metadata only, no second key).

## Done when

- Copy `clipboard.sqlite` off-device: it is unreadable without the Keychain key
  (no metadata, no hashes). That is the acceptance test.
