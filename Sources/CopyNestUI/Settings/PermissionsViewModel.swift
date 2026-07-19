// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import Foundation
import SwiftUI
import AppKit
import CopyNestCore

// MARK: - Row model (pure data the view renders)

/// Who controls the grant for the rows in this group. The split is the load-bearing honesty: the app
/// can only flip an `.appManaged` capability; `.systemManaged` is the OS's to grant and the UI just
/// reflects + deep-links it; `.alwaysOn` / `.notInUse` are read-only transparency.
public enum PermissionGroup: Int, CaseIterable, Identifiable, Sendable {
    case appManaged, systemManaged, alwaysOn, notInUse
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .appManaged:    return "Managed by CopyNest"
        case .systemManaged: return "Managed by macOS"
        case .alwaysOn:      return "Always on"
        case .notInUse:      return "Not in use yet"
        }
    }
}

public enum PermissionRowID: String, Sendable {
    case launchAtLogin, autoPaste, captureImages, watchFolders, touchIDReveal, ignoredApps   // app-managed
    case accessibility, clipboard                                                            // system-managed
    case sandbox, encryption, screenCaptureProtection, recordingMask                         // always-on
    case iCloudSync                                                                          // not-in-use
}

/// What the row's status pip says. `.unavailable` is the honest pre-15.4 clipboard state ("Managed by
/// macOS 15.4+"), NEVER rendered as denied. `.info` is an always-on / not-in-use row.
public enum PermissionStatus: Equatable, Sendable { case on, off, attention, ask, unavailable, info }

public enum PermissionControl: Equatable, Sendable {
    case toggle                              // app-managed; the view binds $settings.<field> by row id
    case systemSettings                      // Open System Settings deep-link only
    case requestAndSystemSettings            // Accessibility: Request… + Open System Settings
    case folderHealth(FolderAccessSummary)   // summary + Re-grant + Manage…
    case ignoreCount(Int)                    // count + Edit…
    case readOnly                            // always-on / not-in-use
}

public struct PermissionRow: Identifiable, Equatable, Sendable {
    public let id: PermissionRowID
    public let group: PermissionGroup
    public let title: String
    public let detail: String                 // one-line "why", metadata only
    // nil means "no independent status pip": a pure-mirror toggle whose state IS its bound setting, so a
    // pip would be redundant data the pane doesn't separately verify. A non-nil status is a live read
    // (OS truth, folder health, the login-item state) the pip is meant to surface.
    public let status: PermissionStatus?
    public let control: PermissionControl
    public let systemImage: String
    public let systemSettingsURL: String?     // the deep-link for system rows, nil otherwise
    public let logName: String                // metadata-only name for the "Opened System Settings: X" line
}

public struct PermissionGroupSection: Identifiable, Equatable, Sendable {
    public let group: PermissionGroup
    public let rows: [PermissionRow]
    public var id: Int { group.rawValue }
}

public struct WatchedFolderHealth: Equatable, Sendable {
    public let displayName: String
    public let isAccessible: Bool
    public init(displayName: String, isAccessible: Bool) {
        self.displayName = displayName
        self.isAccessible = isAccessible
    }
}

public struct FolderAccessSummary: Equatable, Sendable {
    public let total: Int
    public let needingAccess: Int
    public static let empty = FolderAccessSummary(total: 0, needingAccess: 0)
    public init(from statuses: [WatchedFolderHealth]) {
        total = statuses.count
        needingAccess = statuses.filter { !$0.isAccessible }.count
    }
    public init(total: Int, needingAccess: Int) {
        self.total = total
        self.needingAccess = needingAccess
    }
}

// MARK: - View model (the headless seam, mirrors LogsViewModel)

@MainActor
public final class PermissionsViewModel: ObservableObject {
    // Live, re-read on appear / app re-activation. Never persisted (the OS owns these).
    @Published public private(set) var accessibility = false
    @Published public private(set) var clipboard: PasteboardAccess = .unknown
    @Published public private(set) var loginItemOn = false
    @Published public private(set) var folderSummary: FolderAccessSummary = .empty

    private let accessibilityGranted: () -> Bool
    private let clipboardAccess: () -> PasteboardAccess
    private let loginItemEnabled: () -> Bool
    private let folderStatuses: () -> [WatchedFolderHealth]
    private let settingsSnapshot: () -> AppSettings
    private let requestAccessibilityPrompt: () -> Bool
    private let openURL: (URL) -> Void
    private let log: AppLogging

    private var hasReadOnce = false

    public init(
        accessibilityGranted: @escaping () -> Bool = { AccessibilityPermission.isGranted },
        clipboardAccess: @escaping () -> PasteboardAccess = { PermissionsViewModel.systemClipboardAccess() },
        loginItemEnabled: @escaping () -> Bool = { false },
        folderStatuses: @escaping () -> [WatchedFolderHealth] = { [] },
        settingsSnapshot: @escaping () -> AppSettings = { .default },
        requestAccessibilityPrompt: @escaping () -> Bool = { AccessibilityPermission.prompt() },
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        log: AppLogging = NoopAppLog()
    ) {
        self.accessibilityGranted = accessibilityGranted
        self.clipboardAccess = clipboardAccess
        self.loginItemEnabled = loginItemEnabled
        self.folderStatuses = folderStatuses
        self.settingsSnapshot = settingsSnapshot
        self.requestAccessibilityPrompt = requestAccessibilityPrompt
        self.openURL = openURL
        self.log = log
    }

    public func onAppear() { refresh() }

    public func refresh() {
        let newAccessibility = accessibilityGranted()
        let newClipboard = clipboardAccess()
        // The first read seeds the baseline, so it never logs a "change"; only a value that DIFFERS
        // from the prior read logs, exactly once. A spurious "granted"/"denied" on every open would
        // both spam the log and lie about a transition that didn't happen.
        if hasReadOnce {
            if newAccessibility != accessibility {
                log.info("permissions", newAccessibility
                         ? "Accessibility permission granted" : "Accessibility permission revoked")
            }
            if newClipboard != clipboard {
                log.info("permissions", "Clipboard access \(Self.clipboardLogPhrase(newClipboard))")
            }
        }
        accessibility = newAccessibility
        clipboard = newClipboard
        loginItemOn = loginItemEnabled()
        folderSummary = FolderAccessSummary(from: folderStatuses())
        hasReadOnce = true
    }

    public func requestAccessibility() {
        _ = requestAccessibilityPrompt()
        refresh()
    }

    public func openSystemSettings(for row: PermissionRow) {
        guard let url = URL(string: row.systemSettingsURL ?? Self.privacyRootURL) else { return }
        openURL(url)
        log.info("permissions", "Opened System Settings: \(row.logName)")   // metadata only
    }

    /// The four grouped row sets the view renders. Pure given the published statuses + the settings
    /// snapshot, so it unit-tests with injected fakes and no view.
    public var sections: [PermissionGroupSection] {
        Self.buildSections(accessibility: accessibility, clipboard: clipboard, loginItemOn: loginItemOn,
                           folderSummary: folderSummary, settings: settingsSnapshot())
    }

    // The 15.4 gate is confined to this default, so the VM body never touches AppKit version checks.
    public static func systemClipboardAccess() -> PasteboardAccess {
        if #available(macOS 15.4, *) { return PasteboardAccess(NSPasteboard.general.accessBehavior) }
        return .unknown
    }

    // MARK: - Deep-link URLs

    public static let accessibilityURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    public static let privacyRootURL   = "x-apple.systempreferences:com.apple.preference.security?Privacy"
    public static let clipboardURL = privacyRootURL
    public static let screenRecordingURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"

    // MARK: - Pure builders (unit-tested with no window or live OS)

    /// Assemble the four grouped row sets from the current statuses + settings snapshot. Pure: every
    /// row's status and control derive from the arguments, so the whole row surface is testable with
    /// injected fakes. Group order is fixed (app-managed first, not-in-use last).
    static func buildSections(
        accessibility: Bool, clipboard: PasteboardAccess, loginItemOn: Bool,
        folderSummary: FolderAccessSummary, settings: AppSettings
    ) -> [PermissionGroupSection] {
        [
            PermissionGroupSection(group: .appManaged, rows: appManagedRows(
                loginItemOn: loginItemOn, folderSummary: folderSummary, settings: settings)),
            PermissionGroupSection(group: .systemManaged, rows: systemManagedRows(
                accessibility: accessibility, clipboard: clipboard)),
            PermissionGroupSection(group: .alwaysOn, rows: alwaysOnRows()),
            PermissionGroupSection(group: .notInUse, rows: notInUseRows()),
        ]
    }

    /// App-managed: launch-at-login carries a LIVE status (the OS login-item read, which can diverge from
    /// the stored flag); the other toggles are pure mirrors of their bound setting, so they carry no
    /// status (the toggle IS their state) and the view shows no redundant pip for them.
    private static func appManagedRows(
        loginItemOn: Bool, folderSummary: FolderAccessSummary, settings: AppSettings
    ) -> [PermissionRow] {
        [
            PermissionRow(id: .launchAtLogin, group: .appManaged, title: "Launch at login",
                          detail: "Start CopyNest when you log in.",
                          status: launchAtLoginStatus(loginItemOn: loginItemOn, wantsLaunch: settings.launchAtLogin),
                          control: .toggle,
                          systemImage: "power", systemSettingsURL: nil, logName: "Launch at login"),
            PermissionRow(id: .autoPaste, group: .appManaged, title: "Auto-paste into the active app",
                          detail: "Needs Accessibility (see below).",
                          status: nil, control: .toggle,
                          systemImage: "doc.on.clipboard", systemSettingsURL: nil, logName: "Auto-paste"),
            PermissionRow(id: .captureImages, group: .appManaged, title: "Capture clipboard images",
                          detail: "Screenshots and copied images.",
                          status: nil, control: .toggle,
                          systemImage: "photo", systemSettingsURL: nil, logName: "Capture clipboard images"),
            PermissionRow(id: .watchFolders, group: .appManaged, title: "Watch folders for screenshots",
                          detail: "\(folderSummary.total) folders · \(folderSummary.needingAccess) need access.",
                          status: settings.screenshotAutoCaptureEnabled ? .on : .off,
                          control: .folderHealth(folderSummary),
                          systemImage: "folder", systemSettingsURL: nil, logName: "Watch folders"),
            PermissionRow(id: .touchIDReveal, group: .appManaged, title: "Require Touch ID to reveal secrets",
                          detail: "Same setting as Security.",
                          status: nil, control: .toggle,
                          systemImage: "touchid", systemSettingsURL: nil, logName: "Touch ID reveal"),
            PermissionRow(id: .ignoredApps, group: .appManaged, title: "Ignored apps",
                          detail: "Never capture from these apps.",
                          status: .info, control: .ignoreCount(settings.deniedBundleIDs.count),
                          systemImage: "nosign", systemSettingsURL: nil, logName: "Ignored apps"),
        ]
    }

    /// System-managed: the OS owns the grant, so each row shows the live status + a deep-link (and, for
    /// Accessibility, the one-time request). The status is the live read mapped to a pip, never cached.
    private static func systemManagedRows(accessibility: Bool, clipboard: PasteboardAccess) -> [PermissionRow] {
        [
            PermissionRow(id: .accessibility, group: .systemManaged, title: "Accessibility",
                          detail: accessibility ? "Granted." : "Required for auto-paste (synthesizing ⌘V).",
                          status: accessibility ? .on : .attention, control: .requestAndSystemSettings,
                          systemImage: "accessibility", systemSettingsURL: accessibilityURL,
                          logName: "Accessibility"),
            PermissionRow(id: .clipboard, group: .systemManaged, title: "Clipboard access",
                          detail: clipboardDetail(clipboard), status: clipboardStatus(clipboard),
                          control: .systemSettings, systemImage: "doc.on.clipboard",
                          systemSettingsURL: clipboardURL, logName: "Clipboard access"),
        ]
    }

    /// Always-on transparency rows: built-in guarantees with no toggle (a toggle here could weaken the
    /// sandbox / Secure Enclave / screen-capture protection, which this pane must never offer).
    private static func alwaysOnRows() -> [PermissionRow] {
        func row(_ id: PermissionRowID, _ title: String, _ detail: String, _ image: String) -> PermissionRow {
            PermissionRow(id: id, group: .alwaysOn, title: title, detail: detail, status: .info,
                          control: .readOnly, systemImage: image, systemSettingsURL: nil, logName: title)
        }
        return [
            row(.sandbox, "Runs sandboxed",
                "Every file and network access is gated by the App Sandbox.", "shield.lefthalf.filled"),
            row(.encryption, "History encrypted on this Mac",
                "Key in the Keychain, hardware-wrapped by the Secure Enclave.", "lock.shield"),
            row(.screenCaptureProtection, "Windows hidden from screen capture",
                "The panel and popover never appear in a recording.", "eye.slash"),
            row(.recordingMask, "Masks while your screen is recorded",
                "Detected with no Screen Recording permission.", "rectangle.dashed"),
        ]
    }

    private static func notInUseRows() -> [PermissionRow] {
        [
            PermissionRow(id: .iCloudSync, group: .notInUse, title: "iCloud sync (CloudKit)",
                          detail: "Off until end-to-end-encrypted sync ships (feature-12).",
                          status: .info, control: .readOnly, systemImage: "icloud",
                          systemSettingsURL: nil, logName: "iCloud sync"),
        ]
    }

    /// The launch-at-login pip reads the LIVE OS login-item state, not the stored flag, and surfaces
    /// drift: if the user asked for launch-at-login (`wantsLaunch`) but the OS no longer has the login
    /// item (removed in System Settings while the app ran), the pip shows `.attention` so the mismatch is
    /// visible (toggle on + attention) instead of the row lying as "on" off the flag.
    static func launchAtLoginStatus(loginItemOn: Bool, wantsLaunch: Bool) -> PermissionStatus {
        if wantsLaunch && !loginItemOn { return .attention }   // asked for it, the OS doesn't have it
        return loginItemOn ? .on : .off
    }

    /// Map the clipboard access to a pip. `.unknown` (pre-15.4 / unavailable) is `.unavailable`, NEVER
    /// `.attention`: the user hasn't denied anything, the OS just can't report it.
    static func clipboardStatus(_ access: PasteboardAccess) -> PermissionStatus {
        switch access {
        case .allow:         return .on
        case .ask:           return .ask
        case .deny:          return .attention
        case .systemDefault: return .ask // no choice recorded yet; renders like the undecided .ask pip
        case .unknown:       return .unavailable
        }
    }

    /// The clipboard row's "why" line. The `.unknown` case reads "Managed by macOS 15.4+", never
    /// "denied" (the honesty invariant: a wrong "denied" misleads the user about their own clipboard).
    static func clipboardDetail(_ access: PasteboardAccess) -> String {
        switch access {
        case .allow:         return "CopyNest may read the clipboard."
        case .ask:           return "macOS asks before each read."
        case .deny:          return "Reading the clipboard is turned off in System Settings."
        case .systemDefault: return "No choice yet. macOS may ask when CopyNest first reads the clipboard."
        case .unknown:       return "Managed by macOS 15.4+."
        }
    }

    /// The metadata-only phrase for the detected-change log line (e.g. "Clipboard access set to never
    /// allow"). Content-free by construction: a setting name + its new state, never a clipboard value.
    static func clipboardLogPhrase(_ access: PasteboardAccess) -> String {
        switch access {
        case .allow:         return "set to always allow"
        case .ask:           return "set to ask"
        case .deny:          return "set to never allow"
        case .systemDefault: return "not set (system default)"
        case .unknown:       return "unavailable"
        }
    }
}
#endif
