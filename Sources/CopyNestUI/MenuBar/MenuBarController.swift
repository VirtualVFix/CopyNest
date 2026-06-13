// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import SwiftUI

@MainActor
public final class MenuBarController: NSObject {
    public enum Action: Sendable {
        case openHistory
        case lockNow
        case togglePause
        case openSettings
        case quit
        case about
    }

    private let statusItem: NSStatusItem
    private let onAction: @MainActor (Action) -> Void
    public private(set) var paused: Bool = false
    public private(set) var itemCount: Int = 0
    public private(set) var syncStatus: String = "Up to date"

    public init(onAction: @escaping @MainActor (Action) -> Void) {
        self.onAction = onAction
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureButton()
        rebuildMenu()
    }

    public func updateState(itemCount: Int, paused: Bool, syncStatus: String) {
        self.itemCount = itemCount
        self.paused = paused
        self.syncStatus = syncStatus
        rebuildMenu()
    }

    private func configureButton() {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "CopyNest")
            button.image?.isTemplate = true
            button.toolTip = "CopyNest (⌥⌘V)"
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem.sectionHeader(title: "CopyNest · \(itemCount) items"))
        menu.addItem(.separator())

        addItem(menu, title: "Open history…", keyEquivalent: "v", modifiers: [.option, .command]) { [weak self] in
            self?.onAction(.openHistory)
        }
        addItem(menu, title: "Lock now", keyEquivalent: "l", modifiers: [.control, .option, .command]) { [weak self] in
            self?.onAction(.lockNow)
        }
        addItem(menu, title: paused ? "Resume capture" : "Pause capture", keyEquivalent: "") { [weak self] in
            self?.onAction(.togglePause)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "iCloud Sync: \(syncStatus)"))
        menu.addItem(.separator())
        addItem(menu, title: "Settings…", keyEquivalent: ",") { [weak self] in
            self?.onAction(.openSettings)
        }
        addItem(menu, title: "About CopyNest", keyEquivalent: "") { [weak self] in
            self?.onAction(.about)
        }
        addItem(menu, title: "Quit", keyEquivalent: "q") { [weak self] in
            self?.onAction(.quit)
        }
        statusItem.menu = menu
    }

    private func addItem(_ menu: NSMenu, title: String, keyEquivalent: String, modifiers: NSEvent.ModifierFlags = [.command], action: @escaping @MainActor () -> Void) {
        let item = ClosureMenuItem(title: title, keyEquivalent: keyEquivalent, action: action)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }
}

/// NSMenuItem that owns its handler (target-action over a stored closure), so callers
/// need no shared mutable target table. A @MainActor NSMenuItem subclass keeps the @objc
/// action main-actor-isolated under Swift 6 strict concurrency. Shared by the status-bar
/// menu here and the ui-07 row action menu (RowMenuPresenter).
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, keyEquivalent: String = "", action: @escaping @MainActor () -> Void) {
        self.handler = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        self.target = self
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    @MainActor @objc private func invoke() {
        handler()
    }
}
#endif
