// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import CopyNestCore

/// SwiftUI rendering of RowMenuModel for the .contextMenu surface. Pure mapping:
/// every Button routes through performMenuAction; no visibility or security logic
/// lives here (the model and the VM own those).
struct RowContextMenuContent: View {
    let row: HistoryRow
    @ObservedObject var viewModel: HistoryPanelViewModel

    var body: some View {
        let sections = RowMenuModel.sections(for: row, isLocked: viewModel.isLocked,
                                             transforms: viewModel.availableTransforms)
        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 { Divider() }
            ForEach(section) { entry in
                entryView(entry)
            }
        }
    }

    // Submenu nesting is one level deep (only Set TTL), and its children are leaf
    // entries, so the children render as plain buttons rather than recursing back into
    // entryView (which would make the opaque return type self-referential).
    @ViewBuilder private func entryView(_ entry: RowMenuEntry) -> some View {
        if entry.submenu.isEmpty {
            button(for: entry)
        } else {
            Menu(entry.title) {
                ForEach(entry.submenu) { sub in button(for: sub) }
            }
        }
    }

    @ViewBuilder private func button(for entry: RowMenuEntry) -> some View {
        let base = Button(role: entry.isDestructive ? .destructive : nil) {
            if let action = entry.action {
                viewModel.performMenuAction(action, rowID: row.id)
            }
        } label: {
            Label(entry.title, systemImage: entry.systemImage)
        }
        // Display-only hints for keys the panel really binds (↩ / ⌥↩). They resolve
        // only while the menu is open, which performs the same action anyway.
        switch entry.keyHint {
        case .returnKey: base.keyboardShortcut(.return, modifiers: [])
        case .optionReturn: base.keyboardShortcut(.return, modifiers: .option)
        case .optionCommandReturn: base.keyboardShortcut(.return, modifiers: [.option, .command])
        case nil: base
        }
    }
}

/// ⌘. renders the SAME model as an NSMenu: SwiftUI cannot open a .contextMenu
/// programmatically, so the keyboard path is honest AppKit. Built fresh per press
/// (entries depend on live row state) and popped at the selected row's tracked
/// frame, falling back to a point under the header when the selected row has no
/// frame (scrolled out of the lazy list). Placement is cosmetic; routing is what
/// the tests lock.
@MainActor
enum RowMenuPresenter {
    static func popUp(
        sections: [[RowMenuEntry]],
        at rowFrame: CGRect?,
        in window: NSWindow,
        onAction: @escaping @MainActor (RowMenuAction) -> Void
    ) {
        guard !sections.isEmpty, let contentView = window.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for entry in section { menu.addItem(item(for: entry, onAction: onAction)) }
        }
        // SwiftUI's .global space is top-left-origin in the window's content; the
        // panel's container NSView is bottom-left-origin, so flip through its height.
        let frame = rowFrame ?? CGRect(x: 14, y: 96, width: 0, height: 18)
        let point = NSPoint(x: frame.minX + 36,
                            y: contentView.bounds.height - frame.maxY)
        menu.popUp(positioning: nil, at: point, in: contentView)
    }

    private static func item(
        for entry: RowMenuEntry,
        onAction: @escaping @MainActor (RowMenuAction) -> Void
    ) -> NSMenuItem {
        guard entry.submenu.isEmpty else {
            let parent = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: nil)
            // A submenu parent can still advertise a hotkey (the ⌥⌘↩ "paste with last transform"
            // applies to the Transform submenu). NSMenu shows the equivalent on the parent row.
            applyKeyHint(entry.keyHint, to: parent)
            let sub = NSMenu()
            sub.autoenablesItems = false
            for child in entry.submenu { sub.addItem(item(for: child, onAction: onAction)) }
            parent.submenu = sub
            return parent
        }
        let item = ClosureMenuItem(title: entry.title) {
            if let action = entry.action { onAction(action) }
        }
        item.image = NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: nil)
        applyKeyHint(entry.keyHint, to: item)
        return item
    }

    private static func applyKeyHint(_ hint: RowMenuEntry.KeyHint?, to item: NSMenuItem) {
        switch hint {
        case .returnKey:
            item.keyEquivalent = "\r"
            item.keyEquivalentModifierMask = []      // default is .command; clear it
        case .optionReturn:
            item.keyEquivalent = "\r"
            item.keyEquivalentModifierMask = [.option]
        case .optionCommandReturn:
            item.keyEquivalent = "\r"
            item.keyEquivalentModifierMask = [.option, .command]
        case nil:
            break
        }
    }
}
#endif
