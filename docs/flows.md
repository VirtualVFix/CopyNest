<!-- SPDX-License-Identifier: Apache-2.0 -->

# Using a fresh local history

Discovery proposal for the first release. The shortest useful journey is to enable capture, copy once in an allowed app, find the item in History, copy it back and paste it manually. A user can complete that journey without granting Accessibility access. The owner selected a fresh local history and preservation of the Swift installation. Every flow below operates within the rewrite's own app identity, storage and key service. The Swift database, pins, preferences and keychain entries stay in place. [Rewrite brief](rewrite.md)

## First launch through first restore

1. **Find CopyNest.** Launch to a named menu-bar item with capture off. Its menu offers Enable Capture, Open History, Settings and Quit. Explain that enabling capture saves eligible future copies on this Mac. Opening History before opting in shows the same enable action. Do not sample the current clipboard to populate a welcome screen. Construct the status item even if opening storage fails. In that case it leads to recovery.
2. **Enable capture.** On Enable Capture, inspect available permission metadata and establish a new change baseline. Never read an existing clipboard item to force a permission prompt. If macOS needs a decision, offer System Settings or an explicitly user-initiated permission path verified on the signed host. Seed an excluded item before enabling and require zero payload reads and zero rows. Show the effective state on returning from System Settings. Where the OS cannot report a per-app decision, say “Permission status unavailable.” Offer capture only where the selected deployment floor and signed checks establish an effective grant path. A denial leaves an actionable permissions message in both the panel and Settings. Dismissing it never grants access. Establish a fresh change baseline when capture starts or resumes.
3. **Make the first copy.** Invite the user to copy sample text of their choosing in an allowed app. Check permission, source exclusions and sensitivity markers before accessing the payload. Recheck eligibility before committing. Skip before payload access if either source signal is denied, both signals disagree, the observed frontmost app changed during the polling interval, or there is no usable source signal. When a declaration is absent, propose allowing a continuously observed, allowed foreground app. This is best-effort attribution: a background producer can write without changing focus. Verify ordinary apps work with this rule and present the residual risk to the owner. An excluded marker always stops capture. A successful copy makes one row available. The status menu shows capture state without recent-item previews.
4. **Find the row.** Open History from the menu or with Option-Command-V. Focus Search. An empty query shows eligible history. Typing filters local searchable text across retained eligible items, including those outside the first page. Fixed-mask secret rows never match hidden content. Distinguish “No history yet” after a successful read from “No matches” with a Clear Search action. Keep selection on the same row by identity as results update. If it disappears, clear selection before allowing another restore.
5. **Restore.** Select a row, then activate Copy to Clipboard. Recheck lock, expiry, authorization and row identity, and prepare the requested representation before replacing the clipboard. If that representation is unavailable, preserve the clipboard and explain why the action is unavailable. Publish protected content and its secure markers together on the same item. Suppress recapture of the app's own write. After success, dismiss the panel, return focus and announce “Copied to clipboard.” The user chooses where to press Command-V.
6. **Optional delivery.** If the owner includes Paste into Previous App, offer it as a separate named action. Explain the Accessibility grant on first use. Remember the target before opening History. Immediately before posting Command-V, check the target, grant and current operation again. If focus changed, the app quit or permission was revoked, suppress the keystroke. If publication already succeeded, say “Copied to clipboard. Paste manually.” If publication failed, report that failure. Never report that the target accepted the paste based on posting a key event.
7. **Return later.** Relaunch opens the rewrite's existing store and respects capture and lock state. Only a successful read of an empty store gets the first-copy prompt. An inaccessible existing key takes the recovery path below.

## Settings and destructive actions

From the status menu, open Settings and move between Capture, Permissions, Security and History. Capture controls consent, Pause/Resume and excluded apps. List the effect of each exclusion on future copies. Permissions shows the observed OS state, why each grant matters and how to review it. Refresh when focus returns. Security offers Lock Now and explains how to unlock. Authenticate before weakening any enabled lock or disclosure control. Show only controls with a working action in the accepted scope.

Pause immediately stops new capture and invalidates pending reads, search responses and restores. Proposed default: the user may start a fresh read or manual restore of existing history while paused and unlocked. Resume begins with the next eligible copy. Lock blocks capture for the entire locked interval, including across relaunch. Unlock establishes a fresh board baseline so copies made while locked cannot be imported afterward. Lock immediately hides rows, clears selection, queries, details and accessibility values, and cancels pending capture and delivery. A late response cannot refill the panel or post a keystroke. Unlock takes a new authenticated session and reloads eligible rows. Cancellation leaves focus at Unlock. Unlocking preserves an independently set pause.

| User intent | Proposed interaction and result |
|---|---|
| Keep or release a pin | Pin or Unpin in the row actions. Announce the new state after persistence succeeds. Explain that a pin protects against ordinary capacity pruning. A privacy expiry still removes the row. |
| Remove one item | Delete Item opens a confirmation that identifies whether the selection is pinned without quoting its content. Cancel is the default. Confirm removes that item, its pin, search match and any displayed detail. Restore keyboard focus to the next surviving row or the empty-state control. |
| Shorten retention or lower capacity | Explain which existing items would be removed and the pin rule before applying a change that would prune immediately. Cancel keeps the previous setting and rows. Reject invalid values before scheduling cleanup. |
| Clear history | Proposed bulk action is “Clear Unpinned History.” State that pins will remain and the removal cannot be undone. Cancel or Escape dismisses the confirmation. Confirm removes all rows recorded as unpinned in the rewrite, irrespective of active filter, expiry or payload readability. Verify the store and search after reopen. If integrity failure prevents determining pin state, abort atomically and surface recovery. A failed operation requires a fresh read before reporting its effect. |
| Recover access | Show Retry and Quit for a store or existing-key failure. Never create a replacement key, erase history or expose a destructive reset as the default response. An old installation is outside the scope of every removal. |

## Keyboard and assistive access

| Focus | Proposed bindings and feedback |
|---|---|
| Outside History | Option-Command-V opens the panel. If registration fails, the menu still opens History and Settings explains the conflict. |
| Search | Printable characters, including leading digits and spaces, edit the query. Preserve standard text editing and input-method composition. Down Arrow moves into results. Return while composing confirms the composition. |
| Results | Up/Down changes selection. Return invokes the named Copy to Clipboard action for the selected, eligible row. Selecting or moving focus alone never copies or pastes. Tab reaches the row actions button. Its menu offers every supported row operation. |
| Dialog, menu or panel | Escape dismisses the innermost surface first. Cancel starts focused in destructive dialogs. Closing the panel returns focus to the invoking context where available. |
| Locked panel | Focus Unlock. Return activates it. Escape closes History. Row shortcuts and hidden controls are inaccessible until unlock succeeds. |

With VoiceOver, follow the same journey from the named status item through the labeled Search field, results list and row actions. Give rows an accessible type, pin state and selection state. A protected row has a fixed spoken label such as “Protected item,” with no fragments, length, tooltip or hidden detail. Announce result changes without reading each row or repeating the query. Expose status and errors as text as well as color, retain a visible focus indicator, and keep actions available without hover. On lock, move assistive focus out of the list immediately. Using VoiceOver or Full Keyboard Access requires no CopyNest grant to synthesize keystrokes.

## Errors at the point of action

| Condition | User-visible response and safe continuation |
|---|---|
| Clipboard access changes mid-capture | Discard pending work. Show capture blocked and an action to review permission. Once restored, wait for a fresh copy. |
| History read, search or save fails | Identify the failed operation with content-free text. Offer Retry for the read or search. On save failure, report that the item was not saved and invite a fresh copy after recovery. Keep destructive controls unavailable while the store state is unknown. |
| Selected row expires, is deleted or becomes protected during search or restore | Remove stale results or replace them with their masked state. Invalidate the pending action. Announce that the selection changed and require a new selection or authorization. |
| Authentication cancelled or unavailable | Keep protected content hidden. Leave Retry Unlock and Close reachable by keyboard. Distinguish cancelled authentication from a failure opening the existing key. |
| Clipboard write or optional delivery fails | Keep copy failure distinct from successful copy followed by failed delivery. Provide a manual next step only when publication is known to have succeeded. |

## Evidence and limits

The following are source observations at `origin/dev` commit `52f7f1f`. Paths and symbols refer to that tree. The journeys above are proposed acceptance behavior. The separate read-only comparison at `docs/prompts/audit-comparison.md` supplied investigation leads. Its runtime results were not repeated here.

| Reference path and location | Observation relevant to the journey |
|---|---|
| `Sources/CopyNestApp/AppDelegate.swift`, `applicationDidFinishLaunching`, `bootstrap`, `configureMenuBar` | Bootstrap loads the key before configuring the menu. A thrown error goes to the application error presenter. Menu and global history shortcut share an entry point. |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift`, `handle` | Denied access, excluded types, frontmost excluded source and undecided access can each stop capture before a payload read. A declared source supplies another exclusion check. Attribution under rapid app switches remains a host question. |
| `Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift`, `recentBlockState`, and `Sources/CopyNestUI/Settings/PermissionsViewModel.swift`, `systemManagedRows` | The reference menu can render recent rows or a locked state. Permission rows distinguish the Accessibility grant for keystrokes from OS clipboard state, including the older-system fallback. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift`, `installKeyMonitor` | The handler routes arrows by layout, Escape to close and Return to paste. An unmodified digit 1–9 with empty search pastes the corresponding row. Typing a leading digit in the proposed Search field is a deliberate change. |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`, `reload`, `refilter` | Reload checks lock before an asynchronous query limited to 500 rows. Search filters that loaded set. A thrown read clears the lists. The ordering supports the audit's stale-completion concern. It does not establish a reproduced race in this review. |
| `Sources/CopyNestCore/Security/PasteCoordinator.swift`, `writeToPasteboard`, `paste` | Clear precedes the optional plain-text check. Marker writes follow content writes. Target activation precedes a delay and keystroke. These orderings warrant tests for clipboard loss, marker visibility and a focus change during delivery. |
| `Sources/CopyNestUI/Settings/SettingsView.swift`, `SecurityTab`, and `Sources/CopyNestApp/AppDelegate.swift`, `pin`, `delete` | Wipe and Rotate have empty button handlers. Row deletion calls the store directly and discards thrown errors. A working bulk action needs explicit scope and failure feedback. |

The audit's signed-key loss scenario remains a hypothesis. The bootstrap order alone establishes a recovery UX requirement. Source inspection also cannot establish VoiceOver usability, pasteboard marker visibility to other apps, or focus at keystroke delivery. No screen-capture exclusion guarantee follows from these flows.

## Decisions for the manager to take to the owner

| Decision | Proposed default and what it settles |
|---|---|
| First-release surfaces and delivery | Ship one searchable text history panel and manual copy-back. Defer automatic paste, strip, extra previews, image/OCR and transforms. This fixes the primary action, keyboard contract and grant requests. |
| Capture and lock policy | Skip uncertain sources, allow fresh manual restores while paused, and require authentication after lock, including relaunch while locked. This sets the pause/lock acceptance cases. |
| Secret handling | Fixed visual and spoken mask, exclude secret content from search and require authentication for protected restore. Decide which formats may be retained and which expire before specifying protected restore coverage. |
| Deletion and retention | Confirm individual deletes, preserve pins on bulk clear and capacity pruning, and apply privacy expiry even to pins. Owner to select retention limits and confirm whether a bulk action ships. |

**Verification handoff.** Use synthetic records in a separate namespace. Portable checks can cover eligibility, expiry, selection invalidation and cancellation. The manager's signed-host lane should exercise first launch and restart with an inaccessible existing key, grant/deny/revoke on supported OS versions, shortcut conflicts, VoiceOver and keyboard-only completion, target switches, and lock/pause while results or delivery are pending. Observe protected restores from a second test app and verify required markers accompany the item on first observation. Record only pass/fail states. No product implementation or host execution was part of this discovery.
