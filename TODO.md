# TODO list

- [] Refactoring
    - [] Fix code style
    - [] Fix different code approuches
    - [] Add Event Bus
        - [] Add events manager with queue for orders depends operations
- [] Update history window
    - [] Fix options offsets
    - [] Reorder duplicate records to top of list
    - [] Add option to change record catedory
    - [] Cleanup right button menu
- [] Make windows resizable
    - [] Make history window resizable
    - [] Make preview part reszable
- [] Rebuild buttons 
    - [] Add past by doubleclick in history window
    - [] Add buttons to preview page
    - [] Add buttons selection for inline and preview buttons
- [] Storage limits
    - [] Reduce min list limits to 10
    - [] Reduce defaut max limit to 128
    - [] Remove total storage limit
    - [] Add rotate storage or keep permament options
- [] Fix Pin system
    - [] Pin should take CMD + Number hotkey
    - [] Fix pin button istead of add new pin icon
    - [] Replace infigity 1 sec to expired 
- [] Implement past transform
    - [] Add transform button to inline buttons
    - [] Add transform button to preview
- [] Fix Quick Strip offsets to fit images preview
- [x] Rebuild notification system
- [x] Implement logs storage system (feature-16)
- [] Add the Settings Logs UI (ui-19, not started)
- [x] Fix sceen capture switch box
- [] Fix secrets show
    - [] Fix how it displays
    - [] Fix show button
    - [] Fix secret show mask option apply to exests data
    - [] Add option to move data from secret to orifinal source or text

## Manual verification checklist
Eyes-on checks the unit suite (1295 green) cannot cover. `make run` is enough for everything except the last section, which needs the signed sandboxed .app (`make project`, set `DEVELOPMENT_TEAM` in `project.yml`). Full spec: [design.md](docs/design.md), [ui-design.md](docs/ui-design.md), [docs/components/](docs/components/README.md).

### Clipboard capture
- [] Basic capture. How: copy text in any app. See: row at the top of history within about a second. Doc: [capture-arch](docs/components/capture-arch.md)
- [] Dedupe. How: copy the same text twice. See: one row, not two.
- [] Access prompt (macOS 15.4+). How: enable the pasteboard-privacy preview (`defaults write <bundle-id> EnablePasteboardPrivacyDeveloperPreview -bool yes`), copy once. See: at most one system prompt per app; picking "never" makes CopyNest skip quietly, no crash. Doc: [CLAUDE.md](CLAUDE.md) section 5

### Sensitive skips
- [] Concealed marker. How: copy a password from a password manager. See: never stored, no row. Doc: [capture-arch](docs/components/capture-arch.md)
- [] Deny list. How: add an app to the ignore list in Settings, copy from it. See: no row (the pasteboard-declared source is honored too, fix-14).
- [] Re-copy concealment. How: paste a masked secret from CopyNest while another clipboard manager (e.g. Maccy) runs. See: the other manager does not capture it.

### Classifier and masking
- [] Credential mask. How: copy a 64-char hex string or an API-key-shaped token. See: masked row with a constant 16-dot preview (no length leak), credential TTL. Doc: [classifier-arch](docs/components/classifier-arch.md)
- [] Card number. How: copy 4111 1111 1111 1111. See: masked credential row (Luhn).
- [] Reveal. How: click Show on a masked row. See: content revealed in place, Show-ends style per fix-25. Doc: [ui-design](docs/ui-design.md) section 6
- [] PII tag. How: copy an English sentence with a name and a phone number. See: normal previewable row tagged personal info; never masked, never dropped.

### History panel
- [] Hotkey + search. How: Option+Cmd+V, type in the search field. See: filtered list; "%" and "_" in the needle match literally, not as wildcards (fix-22). Doc: [storage-arch](docs/components/storage-arch.md)
- [] Paste. How: pick a row, press Enter. See: content lands in the frontmost app. Doc: [paste-delivery-arch](docs/components/paste-delivery-arch.md)
- [] Pin vs TTL. How: pin a row, set a short category TTL, wait, reopen the panel. See: pinned row survives, unpinned peers are gone. Doc: [settings-arch](docs/components/settings-arch.md)
- [] Row age. How: look at any row. See: relative age text (fix-16).
- [] Move to Secure. How: run it on a plain row. See: row gets the masked credential treatment. Doc: [move-to-secure-arch](docs/components/move-to-secure-arch.md)
- [] Unreadable row (only if a decrypt failure ever occurs). See: "Can't read this item" listed inline, not hidden; paste no-ops (fix-21). Doc: [storage-arch](docs/components/storage-arch.md)

### Menu bar and notices
- [] Popover. How: click the status item. See: recent items; badge when notices are pending; notice row in the fallback menu. Doc: [ui-design](docs/ui-design.md) section 5
- [] Oversized image advisory. How: copy an image above the image cap. See: one advisory card, cap value only, no content; "Don't show again" works. Doc: [notifications-arch](docs/components/notifications-arch.md)
- [] Oversized text advisory. How: copy text above the text cap. See: text advisory; "Raise limit" matches the Settings text-size picker (fix-19).
- [] Non-suppressible kinds. How: check an action-needed notice (folder access lost, capture failed). See: no "Don't show again" on it (ui-12 invariant). Doc: [notifications-arch](docs/components/notifications-arch.md)

### Settings
- [] Image capture toggle. How: turn clipboard-image capture off, copy an image. See: nothing stored and no notice. Doc: [ui-settings-arch](docs/components/ui-settings-arch.md)
- [] Size caps. How: open Settings, Capture. See: image-size picker and "Maximum text size" picker (2/4/8/16 MB, fix-19).
- [] Settings reset. How: trigger a settings reset (corrupt defaults). See: one settingsReset advisory (fix-17). Doc: [notifications-arch](docs/components/notifications-arch.md)

### Screenshot folder watch
- [] Auto-capture. How: enable the watch, press Cmd+Shift+3. See: screenshot row appears. Doc: [capture-arch](docs/components/capture-arch.md)
- [] Oversized file. How: drop a file above the cap into the watched folder. See: advisory only, no row; bytes are never read (fix-22).
- [] Mid-flight disable. How: take a screenshot and flip the watch off within the same second. See: not ingested (fix-22); pausing behaves the same (fix-15).
- [] Folder access lost. How: rename or move the watched folder. See: non-suppressible access-lost notice.

### Pause and resume
- [] Pause boundary. How: pause from the menu bar, copy a few items, resume. See: nothing captured while paused, the backlog is NOT replayed, new copies capture again. Doc: [capture-arch](docs/components/capture-arch.md)

### Screen-capture exclusion
- [] Panel. How: start a screen recording (Cmd+Shift+5), open the panel. See: panel absent from the recording. Doc: [screen-capture-exclusion-arch](docs/components/screen-capture-exclusion-arch.md)
- [] Popover timing. How: while recording, open the popover repeatedly. See: it never appears, not even one frame (fix-22). Doc: [design](docs/design.md) section 6.5

### Signed .app only (sandbox + Secure Enclave)
- [] SE key provenance. How: launch the signed app, check the app log. See: hardware-wrapped key provenance line; history persists across relaunches. Doc: [security-arch](docs/components/security-arch.md)
- [] DP keychain migration. How: launch with a pre-existing legacy key item. See: one-time migration, history still decrypts, no duplicate key on the next launch (fix-20). Doc: [security-arch](docs/components/security-arch.md)
- [] SE fallback notice. How: run a Release-config unsigned binary. See: the Secure Enclave fallback notice posts and cannot be muted (fix-21). Doc: [notifications-arch](docs/components/notifications-arch.md)

---
*Generated: 2026-07-25 16:42:34*
*Based: docs/design.md, docs/ui-design.md, docs/components/*.md, docs/plan/PROGRESS.md (fix-25..fix-22 run)*
*Prompt: Create a checklist for a manual check of all functionality; what to check, how, expected result, links to docs; saved into TODO.md*
