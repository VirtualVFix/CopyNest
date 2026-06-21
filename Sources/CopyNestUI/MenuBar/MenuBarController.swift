// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import SwiftUI
import Combine
import CopyNestCore

@MainActor
public final class MenuBarController: NSObject, NSPopoverDelegate {
    public enum Action: Sendable {
        case openHistory
        case lockNow
        case togglePause
        case openSettings
        case quit
        case about
        case pasteLastClip
        case whatsNew
    }

    /// Schedules one MainActor revert after a delay and returns a cancellation handle.
    /// Production wraps a sleeping Task; tests inject a spy that fires on command (the fix-03/
    /// feature-05 injected-scheduler style: the pulse STATE is testable, the timer is not).
    public typealias ButtonPulseScheduler = @MainActor (
        _ after: TimeInterval, _ revert: @escaping @MainActor () -> Void
    ) -> AnyCancellable

    private let statusItem: NSStatusItem
    private let onAction: @MainActor (Action) -> Void
    private let pulse: ButtonPulseScheduler
    private var pulseHandle: AnyCancellable?
    private var isCapturePulsing = false
    private var locked = false
    private var syncBusy = false            // feature-12 stub; never set true in v1
    private var updateAvailable = false     // set by ui-10's unseen-notes flag via updateState
    private var notice: UserNotice?         // ui-12: the live notice to badge + surface, if any
    private let popover = NSPopover()
    private var popoverModel = MenuBarPopoverModel(lastClip: nil)
    /// The last count fed through updateState, so a real capture (count grew) flashes the
    /// capturing pulse. nil until the first feed, so the launch seed (nil -> N) does not
    /// pulse; only an increase between two real feeds does (the plan's count-grew heuristic).
    private var lastKnownCount: Int?

    public private(set) var paused: Bool = false
    public private(set) var itemCount: Int = 0
    public private(set) var syncStatus: String = "Up to date"
    /// Called when the popover is about to show, so the app can refresh the count/model.
    public var onPopoverWillShow: (() -> Void)?
    /// ui-12: a user choice on the live notice from the popover card. Wired in AppDelegate to
    /// the NoticeCenter; the panel banner shares the same handler.
    public var onNoticeAction: ((NoticeAction) -> Void)?

    public init(
        pulse: @escaping ButtonPulseScheduler = MenuBarController.systemPulseScheduler,
        onAction: @escaping @MainActor (Action) -> Void
    ) {
        self.pulse = pulse
        self.onAction = onAction
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureButton()
        configurePopover()
        applyIcon()                 // idle at first
    }

    public func updateState(
        itemCount: Int,
        paused: Bool,
        syncStatus: String,
        isLocked: Bool,
        lastClip: HistoryRow?,
        isMaskedForRecording: Bool,
        cloudStatusText: String,
        updateAvailable: Bool,         // ui-10: unseen-notes flag (was a hard-coded-false stub)
        notice: UserNotice? = nil      // ui-12: the notice to badge + show, or nil
    ) {
        // A real capture is the only thing that grows the visible count between two feeds;
        // flash the capturing badge on it (skipped/duplicate copies don't grow the count).
        if let previous = lastKnownCount, itemCount > previous { pulseCapture() }
        lastKnownCount = itemCount

        self.itemCount = itemCount
        self.paused = paused
        self.syncStatus = syncStatus
        self.locked = isLocked
        self.updateAvailable = updateAvailable     // resolve() maps this to the indigo sparkle
        self.notice = notice
        self.popoverModel = MenuBarPopoverModel(
            lastClip: lastClip,
            isMaskedForRecording: isMaskedForRecording,
            paused: paused,
            isLocked: isLocked,
            itemCount: itemCount,
            cloudStatusText: cloudStatusText,
            updateAvailable: updateAvailable,       // drives the popover's What's New row
            notice: notice                          // drives the popover's notice card
        )
        // If the popover is open, reflect the fresh model live (e.g. a capture while it's up).
        if popover.isShown { popover.contentViewController = makeContentController() }
        applyIcon()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.toolTip = "CopyNest (⌥⌘V)"
        // Off statusItem.menu (which fired actions during menu tracking, fix-01/ui-06) and onto
        // a button action: left-click toggles the popover, right-click pops the fallback menu.
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func configurePopover() {
        popover.behavior = .transient           // click-outside dismisses, like a menu
        popover.delegate = self                 // for the sharingType set on show (decision 1)
        // contentViewController set/refreshed on each open from the current model.
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return togglePopover() }
        if event.type == .rightMouseUp { showFallbackMenu() } else { togglePopover() }
    }

    private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        showPopover()
    }

    private func showPopover() {
        onPopoverWillShow?()        // app refreshes the count + model just-in-time
        popover.contentViewController = makeContentController()
        guard let button = statusItem.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func makeContentController() -> NSViewController {
        NSHostingController(
            rootView: MenuBarPopoverContent(
                model: popoverModel,
                onAction: { [weak self] action in
                    self?.popover.performClose(nil)        // a chosen action closes the popover
                    self?.onAction(action)
                },
                onNoticeAction: { [weak self] action in
                    self?.popover.performClose(nil)
                    self?.onNoticeAction?(action)
                }
            )
        )
    }

    /// NSPopoverDelegate: the content window exists once shown, so set its sharingType HERE.
    /// The popover shows clipboard content, so it gets the SAME screen-capture exclusion as the
    /// panel, through the SAME ScreenCapturePolicy (release = .none, debug opt-in = .readOnly).
    /// Never hard-code .none here: the debug automation path must be able to screenshot it.
    public func popoverDidShow(_ notification: Notification) {
        popover.contentViewController?.view.window?.sharingType =
            ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none
    }

    /// Right-click escape hatch: the few "just get me out" commands, in case the popover can't
    /// surface under some Space configs. Built with the SHARED ClosureMenuItem (so that type
    /// stays used and ui-07's RowMenuPresenter keeps compiling). Popped, not assigned to
    /// statusItem.menu, so it never reinstates the during-tracking action firing fix-01 removed.
    private func showFallbackMenu() {
        let menu = NSMenu()
        // ui-12: surface a live notice in the menu too. Opening history shows the banner with
        // its actions; the popover card is the richer surface, but the menu must not hide it.
        if let notice {
            addItem(menu, title: "⚠ \(notice.title)", keyEquivalent: "") { [weak self] in
                self?.onAction(.openHistory)
            }
            menu.addItem(.separator())
        }
        addItem(menu, title: "Open history…", keyEquivalent: "v", modifiers: [.option, .command]) { [weak self] in
            self?.onAction(.openHistory)
        }
        addItem(menu, title: "Settings…", keyEquivalent: ",") { [weak self] in
            self?.onAction(.openSettings)
        }
        menu.addItem(.separator())
        addItem(menu, title: "Quit", keyEquivalent: "q") { [weak self] in
            self?.onAction(.quit)
        }
        guard let button = statusItem.button else { return }
        // Pop just under the status item; popUp(positioning:) blocks while tracking but does
        // NOT reinstate statusItem.menu, so the during-tracking firing fix-01 removed stays gone.
        let origin = NSPoint(x: 0, y: button.bounds.height + 4)
        menu.popUp(positioning: nil, at: origin, in: button)
    }

    private func currentIconState() -> MenuBarIconState {
        MenuBarIconState.resolve(
            paused: paused,
            locked: locked,
            capturing: isCapturePulsing,
            syncBusy: syncBusy,
            updateAvailable: updateAvailable,
            notice: notice?.severity
        )
    }

    /// Compose the layered SF Symbol image from the pure state and assign it. The pure
    /// (base, badge) comes from MenuBarIconState.symbol; this method only builds the NSImage
    /// (base template + a small tinted badge in the spec'd corner) and assigns button.image.
    private func applyIcon() {
        let (base, badge) = currentIconState().symbol
        statusItem.button?.image = Self.composeIcon(base: base, badge: badge)
    }

    /// Flip to the capturing glyph briefly on a real capture (the filled clipboard + green
    /// dot, clearly distinct from idle), plus a one-shot scale pop, reverting via the injected
    /// scheduler. State-only is pure-testable (isCapturePulsing true then false); the icon swap
    /// and the pop are the visible motion. Re-pulsing while already pulsing resets the revert.
    /// Glyph swap + scale pop share this duration, so the badge reverts exactly as the pop
    /// settles. One constant keeps them from drifting apart.
    private static let captureAnimationDuration: TimeInterval = 0.35

    public func pulseCapture() {
        isCapturePulsing = true
        applyIcon()
        bounceButton()
        pulseHandle = pulse(Self.captureAnimationDuration) { [weak self] in
            self?.isCapturePulsing = false
            self?.applyIcon()
        }
    }

    /// A brief scale pop on the status-item button so a capture reads as motion, not just a
    /// glyph swap. The keyframe starts and ends at identity, so it self-reverts with no
    /// permanent transform (and no anchor-point drift across repeated pulses). No-op if the
    /// button has no backing layer yet.
    private func bounceButton() {
        guard let button = statusItem.button else { return }
        button.wantsLayer = true
        guard let layer = button.layer else { return }
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1.0, 1.22, 1.0]
        pop.keyTimes = [0.0, 0.4, 1.0]
        pop.duration = Self.captureAnimationDuration
        pop.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeIn),
        ]
        layer.add(pop, forKey: "capturePop")
    }

    private func addItem(_ menu: NSMenu, title: String, keyEquivalent: String, modifiers: NSEvent.ModifierFlags = [.command], action: @escaping @MainActor () -> Void) {
        let item = ClosureMenuItem(title: title, keyEquivalent: keyEquivalent, action: action)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }

    /// The impure edge: build the layered status-item image from the pure (base, badge) spec.
    /// No badge -> a plain template glyph (AppKit tints it live with the menu bar). A badge
    /// forces the composition below, which handles its own appearance adaptation.
    private static func composeIcon(base: String, badge: BadgeSpec?) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        guard let baseImage = NSImage(systemSymbolName: base, accessibilityDescription: "CopyNest")?
            .withSymbolConfiguration(config) else { return nil }
        guard let badge,
              let badgeImage = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)) else {
            baseImage.isTemplate = true
            return baseImage
        }

        // A colored badge forces a non-template composed image; a template would flatten the
        // badge tint into one menu-bar color. So the base can't ride AppKit's template tinting
        // either, and is drawn in `labelColor` instead, which resolves to the menu bar's
        // appearance at draw time (dark/light, Increase Contrast) the same way a template would.
        let size = baseImage.size
        let composed = NSImage(size: size)
        composed.lockFocus()
        baseImage.tinted(with: .labelColor).draw(in: NSRect(origin: .zero, size: size))

        let badgeSide = min(size.width, size.height) * 0.6
        let tinted = badgeImage.tinted(with: nsColor(for: badge.tint))
        let badgeOrigin: NSPoint
        switch badge.corner {
        case .topTrailing:
            badgeOrigin = NSPoint(x: size.width - badgeSide, y: size.height - badgeSide)
        case .bottomTrailing:
            badgeOrigin = NSPoint(x: size.width - badgeSide, y: 0)
        }
        tinted.draw(in: NSRect(origin: badgeOrigin, size: NSSize(width: badgeSide, height: badgeSide)))
        composed.unlockFocus()
        composed.isTemplate = false
        return composed
    }

    private static func nsColor(for tint: BadgeSpec.Tint) -> NSColor {
        switch tint {
        case .capturing: return .systemGreen
        case .neutral:   return .secondaryLabelColor
        case .accent:    return .controlAccentColor
        case .update:    return .systemIndigo
        case .advisory:  return .systemOrange
        case .permission: return .systemRed
        }
    }

    /// Production scheduler: one cancellable Task that sleeps `after` seconds, then reverts on
    /// the MainActor. The twin of HistoryPanelViewModel.systemExpiryScheduler. Cancellation
    /// (a re-pulse) aborts the sleep; a cancel landing after sleep-end is caught by isCancelled.
    @MainActor
    public static func systemPulseScheduler(
        after: TimeInterval,
        revert: @escaping @MainActor () -> Void
    ) -> AnyCancellable {
        let task = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(after)) } catch { return }
            guard !Task.isCancelled else { return }
            revert()
        }
        return AnyCancellable { task.cancel() }
    }
}

private extension NSImage {
    /// Return a copy of the symbol image tinted with `color`, for the corner badge.
    func tinted(with color: NSColor) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        color.set()
        let rect = NSRect(origin: .zero, size: size)
        draw(in: rect)
        rect.fill(using: .sourceAtop)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }
}

/// NSMenuItem that owns its handler (target-action over a stored closure), so callers
/// need no shared mutable target table. A @MainActor NSMenuItem subclass keeps the @objc
/// action main-actor-isolated under Swift 6 strict concurrency. Shared by the status-bar
/// right-click fallback menu here and the ui-07 row action menu (RowMenuPresenter).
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
