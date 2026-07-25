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
        case toggleScreenshotCapture   // ui-16: flip the folder-watch screenshot capture gate
        case openSettings
        case quit
        case about
        case pasteClip(UUID)           // paste a specific recent clip by id (re-gated app-side)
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
    /// ui-18: the Listed slice (Active ∪ Snoozed) drives the right-click fallback-menu rows; the
    /// Inbox slice drives the popover. A snoozed notice stays listed with no badge.
    private var listedNotices: [UserNotice] = []
    private var inbox: [NoticeEntry] = []
    /// The click->popover scroll/highlight target, set by `openPopover(focusing:)` and carried into
    /// every popover model build so an async re-feed keeps the focus. Cleared when the popover closes.
    private var focusedNoticeID: String?
    /// feature-15: the badge severity, derived from the ACTIVE slice only, so a snoozed/closed
    /// notice can still surface in the menu/popover without lighting the icon badge.
    private var badgeSeverity: NoticeSeverity?
    private let popover = NSPopover()
    private var popoverModel = MenuBarPopoverModel(recentClips: [])

    public private(set) var paused: Bool = false
    public private(set) var itemCount: Int = 0
    public private(set) var syncStatus: String = "Up to date"
    /// fix-11 D9: read-only visibility seam so AppDelegate can gate the recent-clips feed on
    /// whether the popover is actually up. `popover.isShown` is still false at will-show time
    /// (the moment `onPopoverWillShow` fires), which is why `refreshMenuBarCount` also takes a
    /// `popoverOpening` override rather than relying on this alone.
    public var isPopoverShown: Bool { popover.isShown }
    /// Called when the popover is about to show, so the app can refresh the count/model.
    public var onPopoverWillShow: (() -> Void)?
    /// ui-18: a user choice on a SPECIFIC notice from the popover inbox or the fallback menu. Wired
    /// in AppDelegate to the NoticeCenter; the panel banner shares the same handler. Carries the
    /// notice so Later/✕/suppress/folder-actions act per-notice, not on a single "current" winner.
    public var onNoticeAction: ((NoticeAction, UserNotice) -> Void)?
    /// ui-18: a click on a notice's body (a fallback-menu title row) opens the popover focused on it
    /// WITHOUT changing its state. AppDelegate maps this to `noteOpened` + `openPopover(focusing:)`.
    public var onNoticeOpen: ((UserNotice) -> Void)?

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
        recentClips: [HistoryRow] = [],
        isMaskedForRecording: Bool,
        screenshotCaptureEnabled: Bool = false,   // ui-16: the live folder-watch gate the popover switch shows
        secretMaskStyle: SecretMaskStyle = .hideAll,   // feature-17 R7: popover parity with the panel
        cloudStatusText: String,
        updateAvailable: Bool,         // ui-10: unseen-notes flag (was a hard-coded-false stub)
        listedNotices: [UserNotice] = [],   // ui-18: Active ∪ Snoozed -> the fallback-menu rows
        inbox: [NoticeEntry] = [],          // ui-18: the popover Inbox slice
        badgeSeverity: NoticeSeverity? = nil  // feature-15: the icon badge, Active-slice only
    ) {
        // updateState only feeds display state. The capturing pulse is fired explicitly by
        // AppDelegate's capture-commit hook (gated by the user's animation setting), so a feed
        // never guesses a capture from the count.
        self.itemCount = itemCount
        self.paused = paused
        self.syncStatus = syncStatus
        self.locked = isLocked
        self.updateAvailable = updateAvailable     // resolve() maps this to the indigo sparkle
        self.listedNotices = listedNotices
        self.inbox = inbox
        self.badgeSeverity = badgeSeverity
        self.popoverModel = MenuBarPopoverModel(
            recentClips: recentClips,
            isMaskedForRecording: isMaskedForRecording,
            secretMaskStyle: secretMaskStyle,
            paused: paused,
            screenshotCaptureEnabled: screenshotCaptureEnabled,
            isLocked: isLocked,
            itemCount: itemCount,
            cloudStatusText: cloudStatusText,
            updateAvailable: updateAvailable,       // drives the popover's What's New row
            inbox: inbox,                           // drives the popover's notice Inbox
            focusedNoticeID: focusedNoticeID        // keep the click->popover focus across a re-feed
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
        popover.delegate = self                 // popoverDidShow backstops the exclusion viewWillAppear already applied (decision 1)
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
        // LSUIElement (.accessory) apps stay inactive when their status item is clicked, so the
        // popover never takes key focus and AppKit's transient monitor doesn't reliably dismiss it
        // on an outside click. Activate first so the popover opens focused and closes like a menu.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// ui-18 click->popover: open (or refresh, if already open) the popover scrolled/highlighted to
    /// `noticeID`. The focus is stored so the async re-feed (`updateState`) keeps it. Opening does
    /// NOT change the notice's state; AppDelegate fires `noteOpened` alongside this for the log.
    public func openPopover(focusing noticeID: String?) {
        focusedNoticeID = noticeID
        popoverModel.focusedNoticeID = noticeID
        if popover.isShown {
            popover.contentViewController = makeContentController()
        } else {
            showPopover()
        }
    }

    private func makeContentController() -> NSViewController {
        // fix-22: a plain NSHostingController only gets a window at `popoverDidShow`, one frame
        // after the popover is already on screen. This subclass applies the SAME exclusion at
        // `viewWillAppear`, ahead of that -- the earliest point the view's window is reachable.
        ScreenCaptureExcludedHostingController(
            rootView: MenuBarPopoverContent(
                model: popoverModel,
                onAction: { [weak self] action in
                    guard let self else { return }
                    // The capture switch flips in place: the popover stays open and AppDelegate
                    // re-feeds it live, so the switch shows the new state without drift. Every other
                    // command dismisses the popover first.
                    switch action {
                    case .toggleScreenshotCapture: break
                    default: self.popover.performClose(nil)
                    }
                    self.onAction(action)
                },
                // A notice action does NOT close the popover: the inbox is the home the notice
                // persists in, so a Later/✕/suppress restyles the entry in place (the $entries
                // re-feed rebuilds the content while shown). Actions that open another window
                // (Settings, the folder picker) dismiss the transient popover on their own.
                onNoticeAction: { [weak self] action, notice in
                    self?.onNoticeAction?(action, notice)
                }
            )
        )
    }

    /// NSPopoverDelegate: the content window exists once shown, so set its sharingType HERE too
    /// (belt-and-suspenders alongside `ScreenCaptureExcludedHostingController`'s earlier
    /// `viewWillAppear` application below -- redundant application is harmless). The popover shows
    /// clipboard content, so it gets the SAME exclusion as the panel, through the SAME choke point
    /// (`ScreenCaptureExclusion`, release = .none, debug opt-in = .readOnly). Never hard-code .none
    /// here: the debug automation path must be able to screenshot it.
    public func popoverDidShow(_ notification: Notification) {
        let window = popover.contentViewController?.view.window
        if let window { ScreenCaptureExclusion.apply(to: window) }
        // Make the popover key now that its window exists: gives keyboard focus on open and lets
        // the transient behavior dismiss it on an outside click (see showPopover's activate call).
        window?.makeKey()
    }

    /// Drop the click->popover focus when the popover closes so a later open doesn't resurrect a
    /// stale highlight. fix-11 D9(b): also empty the retained recent-clip previews and drop the
    /// hosting-view tree, so neither outlives the popover they were rendered in. Accepted UX:
    /// the next open's recent block appears one async hop after the popover (the will-show feed
    /// is a Task); `recentBlockState` already renders `.hidden` for the empty frame in between.
    public func popoverDidClose(_ notification: Notification) {
        focusedNoticeID = nil
        popoverModel.recentClips = []
        popover.contentViewController = nil
    }

    /// Right-click escape hatch: the few "just get me out" commands, in case the popover can't
    /// surface under some Space configs. Built with the SHARED ClosureMenuItem (so that type
    /// stays used and ui-07's RowMenuPresenter keeps compiling). Popped, not assigned to
    /// statusItem.menu, so it never reinstates the during-tracking action firing fix-01 removed.
    private func showFallbackMenu() {
        let menu = NSMenu()
        // ui-18: one section per LISTED notice (Active ∪ Snoozed). The title row opens the popover
        // focused on it (no state change); the indented rows carry the notice's own actions
        // (`notice.actions`, the same data the popover loops) plus a Dismiss. Each item sets its
        // full text as the toolTip so an AppKit-truncated title still reveals itself on hover. Flat
        // rows are the v1 default since there is usually 0-1 listed notice (a submenu is the
        // fallback if it ever reads long).
        for notice in listedNotices {
            let titleItem = ClosureMenuItem(title: "⚠ \(notice.title)") { [weak self] in
                self?.onNoticeOpen?(notice)
            }
            titleItem.toolTip = notice.title
            menu.addItem(titleItem)
            for descriptor in notice.actions {
                let actionItem = ClosureMenuItem(title: descriptor.title) { [weak self] in
                    self?.onNoticeAction?(descriptor.id, notice)
                }
                actionItem.indentationLevel = 1
                actionItem.toolTip = descriptor.title
                menu.addItem(actionItem)
            }
            let dismissItem = ClosureMenuItem(title: "Dismiss") { [weak self] in
                self?.onNoticeAction?(.dismiss, notice)
            }
            dismissItem.indentationLevel = 1
            menu.addItem(dismissItem)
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
            notice: badgeSeverity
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

/// fix-22: applies `ScreenCaptureExclusion` at `viewWillAppear`, ahead of `popoverDidShow`'s
/// notification (which only fires once the popover is already on screen for a frame). Generic
/// over `Content` purely to host `MenuBarPopoverContent` without a type-erased rootView.
@MainActor
private final class ScreenCaptureExcludedHostingController<Content: View>: NSHostingController<Content> {
    override func viewWillAppear() {
        super.viewWillAppear()
        if let window = view.window {
            ScreenCaptureExclusion.apply(to: window)
        }
    }
}
#endif
