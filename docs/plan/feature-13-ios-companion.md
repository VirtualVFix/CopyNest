# Feature 13 · iOS companion

**Track:** Feature  **Order:** 13  **Status:** Blocked (depends on F12 + provisioning; see PROGRESS.md)  **Depends on:** F12 (sync)

## Goal

An iPhone/iPad app that shows the synced history and pastes a chosen item. No iOS
target exists in the repo today.

## Steps

1. Add an iOS target reusing `CopyNestCore` and the CloudKit container + E2EE wrap.
2. Read-mostly UI: display synced history, write a selected item to
   `UIPasteboard.general` per user action.
3. Add a Share extension ("Send to clipboard history") and a keyboard extension for
   fast paste.
4. No auto-paste: iOS does not allow synthesized paste keystrokes.

## Needs

iOS clipboard rules: foreground-only reads, system banner for non-user reads.
Keyboard extension needs "Allow Full Access" (disclosed).

## Find the detail

- `docs/feature-implementation.md` §11 (iOS companion)
- `docs/design.md` §8.3 (iOS companion), §10 (build order step 9)
- code: new iOS target; shares `Sources/CopyNestCore/`

## Logging (feature-16)

- The iOS app would carry its own equivalent activity log built on the shared
  `CopyNestCore` logging types; the shared rule holds: metadata only, never
  clipboard content or synced plaintext.

## Done when

- The phone shows Mac history and pastes a selected item into another app.
