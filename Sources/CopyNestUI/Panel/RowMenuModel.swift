// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import Foundation
import CopyNestCore

/// What a menu entry does when picked. Every case routes through
/// HistoryPanelViewModel.performMenuAction into an EXISTING action method; the menu
/// adds no mutation or decrypt path of its own beyond the ones ui-07 defines
/// (copyRow / setTTL / openLinkRow).
enum RowMenuAction: Equatable {
    case paste
    case pastePlainText
    case copyWithoutPasting
    case togglePin
    case setTTL(RowMenuTTL)
    case pasteWithTransform(TransformID)   // feature-06
    case openURL
    case neverCaptureFromApp
    case showDetails
    case moveToSecure                      // feature-14 reclassify; ui-17 surface
    case delete
}

/// The Set TTL choices: a fresh countdown FROM NOW ("keep this one more hour"), never
/// from capturedAt, so applying a choice can never expire the row on the spot.
/// `forever` (nil) clears the TTL, the same explicit-keep power as pinning.
enum RowMenuTTL: String, CaseIterable, Equatable {
    case oneHour, oneDay, sevenDays, thirtyDays, forever

    /// One switch keeps the interval and its label in lockstep: a new choice can't ship
    /// with a duration but no title (or vice versa). `forever` is the nil-interval clear.
    private var spec: (interval: TimeInterval?, title: String) {
        switch self {
        case .oneHour: return (3600, "1 hour")
        case .oneDay: return (86_400, "1 day")
        case .sevenDays: return (7 * 86_400, "7 days")
        case .thirtyDays: return (30 * 86_400, "30 days")
        case .forever: return (nil, "Keep forever")
        }
    }

    var interval: TimeInterval? { spec.interval }
    var title: String { spec.title }
}

/// One rendered menu entry. `keyHint` is DISPLAY-ONLY (the panel key monitor owns the
/// real bindings) and appears only on entries whose keys actually work today (↩ / ⌥↩),
/// per the ui-02 no-dead-hints rule. A non-empty `submenu` makes this a submenu parent
/// (`action` nil).
struct RowMenuEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    var isDestructive: Bool = false
    var keyHint: KeyHint? = nil
    var action: RowMenuAction? = nil
    var submenu: [RowMenuEntry] = []

    enum KeyHint: Equatable {
        case returnKey            // ↩
        case optionReturn         // ⌥↩
        case optionCommandReturn  // ⌥⌘↩ (paste with the last transform; feature-06)
    }
}

/// One row's action menu, as data. Pure so the matrix (which entries show for which
/// row shape/state) unit-tests without SwiftUI or AppKit, and so the .contextMenu and
/// the ⌘. NSMenu render IDENTICAL menus from one source. Entries whose backing feature
/// does not exist yet (tags, edit, save-to-file) are not modeled at all: hidden, not
/// disabled. The owning plans add them.
enum RowMenuModel {
    /// Sections in display order; renderers put a separator between sections.
    /// Empty while locked: the locked panel renders no rows and the ⌘. handler sits
    /// behind the lock gate, so this is defense in depth, not the primary barrier.
    /// `transforms` is the available list (built-ins + enabled user scripts) the app passes
    /// from the TransformStore; it defaults to empty so callers that predate feature-06 (and the
    /// existing matrix tests) compile unchanged and surface no transform submenu.
    static func sections(for row: HistoryRow, isLocked: Bool, transforms: [Transform] = []) -> [[RowMenuEntry]] {
        guard !isLocked else { return [] }
        var sections: [[RowMenuEntry]] = []

        sections.append([
            RowMenuEntry(id: "paste", title: "Paste",
                         systemImage: "arrow.right.doc.on.clipboard",
                         keyHint: .returnKey, action: .paste),
            RowMenuEntry(id: "paste-plain", title: "Paste as plain text",
                         systemImage: "doc.plaintext",
                         keyHint: .optionReturn, action: .pastePlainText),
            RowMenuEntry(id: "copy", title: "Copy without pasting",
                         systemImage: "doc.on.doc", action: .copyWithoutPasting)
        ])

        var stateSection: [RowMenuEntry] = [
            RowMenuEntry(id: "pin",
                         title: row.pinned ? "Unpin" : "Pin",
                         systemImage: row.pinned ? "pin.slash" : "pin",
                         action: .togglePin),
            RowMenuEntry(id: "ttl", title: "Set TTL", systemImage: "timer",
                         submenu: RowMenuTTL.allCases.map {
                             RowMenuEntry(id: "ttl-\($0.rawValue)", title: $0.title,
                                          systemImage: "timer", action: .setTTL($0))
                         })
        ]
        // ui-17: escalate to the Secrets category. Offered only for a non-secret row (an
        // already-secret row has nothing to escalate), the same isSecretShaped gate the inline
        // shield reads, so the menu and the cluster never disagree. No keyHint: there is no global
        // hotkey for this, and the no-dead-hints rule forbids advertising a key that does nothing.
        if !isSecretShaped(row) {
            stateSection.append(RowMenuEntry(id: "move-to-secure", title: "Move to Secure",
                                             systemImage: "lock.shield", action: .moveToSecure))
        }
        sections.append(stateSection)

        // "Paste with transform" submenu: a credential cannot be transformed (the done-criterion),
        // so it is offered ONLY for non-secret rows, and only when at least one transform exists.
        // The ⌥⌘↩ hint sits on the submenu PARENT (the hotkey applies the last transform); the
        // children carry no hint.
        if !isSecretShaped(row), !transforms.isEmpty {
            sections.append([
                RowMenuEntry(id: "transform", title: "Paste with transform",
                             systemImage: "wand.and.stars",
                             keyHint: .optionCommandReturn,
                             submenu: transforms.map { t in
                                 RowMenuEntry(id: "transform-\(t.id.rawValue)", title: t.displayTitle,
                                              systemImage: "wand.and.stars",
                                              action: .pasteWithTransform(t.id))
                             })
            ])
        }

        // Open URL only for link rows that are not secret-shaped: a redacted or
        // credential-labelled link must not offer a content-reading action. The read
        // itself (fullPreview) still fail-closes if this races a state change.
        if row.primaryType == .link, !isSecretShaped(row) {
            sections.append([
                RowMenuEntry(id: "open-url", title: "Open URL",
                             systemImage: "arrow.up.right.square", action: .openURL)
            ])
        }

        var info: [RowMenuEntry] = []
        if let bundleID = row.sourceBundleID {
            let appName = row.sourceAppName ?? bundleID
            info.append(RowMenuEntry(id: "never-capture",
                                     title: "Never capture from \u{201C}\(appName)\u{201D}",
                                     systemImage: "nosign", action: .neverCaptureFromApp))
        }
        info.append(RowMenuEntry(id: "details", title: "Show details",
                                 systemImage: "info.circle", action: .showDetails))
        sections.append(info)

        sections.append([
            RowMenuEntry(id: "delete", title: "Delete", systemImage: "trash",
                         isDestructive: true, action: .delete)
        ])
        return sections
    }
}
#endif
