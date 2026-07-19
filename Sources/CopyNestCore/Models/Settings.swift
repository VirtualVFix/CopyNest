// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct AppSettings: Codable, Hashable, Sendable {
    public var maxItems: Int
    public var maxImageBytes: Int
    public var maxInlineTextBytes: Int
    public var autoPasteEnabled: Bool
    public var requireTouchIDOnOpen: Bool
    public var requireTouchIDForCredentials: Bool
    public var maskWhileRecording: Bool
    public var idleLockSeconds: Int
    public var categoryTTLs: [PrimaryType: TTLOption]
    public var deniedBundleIDs: Set<String>
    public var syncEnabled: Bool
    public var syncedCategories: Set<PrimaryType>
    public var pollingIdleHz: Double
    public var pollingBoostHz: Double
    public var pollingBoostSeconds: TimeInterval
    public var screenshotAutoCaptureEnabled: Bool
    public var watchedFolders: [WatchedFolder]
    /// Capture images/screenshots that arrive on the clipboard (⌘⇧⌃3 / ⌘⇧⌃4 and any copied
    /// image). Default on (opt-out), independent of the folder-watch `screenshotAutoCaptureEnabled`.
    /// There is no reliable way to tell a clipboard screenshot from a pasted image, so this
    /// gates all clipboard image capture. The oversize/failure notices link to it.
    public var captureClipboardImages: Bool
    public var launchAtLogin: Bool

    // View settings (ui-01): one source of truth for what the panel lets the user
    // tune. The panel reads these reactively; the Settings View tab and the panel
    // popover both write the same fields.
    public var previewPaneEnabled: Bool
    public var rowDensity: RowDensity
    public var typeIndicator: TypeIndicator
    public var inlineActions: Bool
    public var quickStripMode: Bool
    public var pasteOnSelect: Bool
    /// Whether the menu-bar icon plays a brief pulse when a clip is captured. Default on;
    /// the user can mute it. Only the animation is gated; the count + open panel still update.
    public var captureAnimationEnabled: Bool
    /// Which captured categories make the menu-bar icon pulse, when `captureAnimationEnabled` is on
    /// (ui-14). Default = every PrimaryType, so the master toggle alone behaves exactly as before. A
    /// muted category (removed from the set) stops the pulse for that kind only; the header count and
    /// the open panel still update for it. Metadata only: the gate sees the clip's category, never its
    /// content. A Set, not nine Bools, mirroring `syncedCategories`.
    public var captureAnimationCategories: Set<PrimaryType>

    // Capture-pipeline behavior (feature-09). Opt-in: recognize the text inside
    // newly captured images so search can find them. Default false; see `.default`.
    public var ocrImageText: Bool

    // User notifications (ui-12). Raw values of advisory notice kinds the user muted via
    // "Don't show this again". Permission/action-needed kinds can NEVER enter this set (the
    // guard lives in NoticeCenter), so silencing them is impossible by construction.
    public var suppressedNotices: Set<String>

    // Update notes (ui-10). When true, an upgrade pops the What's New window once on
    // launch; the "Never show update notes again" opt-out (General) flips it false.
    // It gates ONLY the auto-popup: the menu-bar sparkle + What's New entry persist
    // until the current notes are viewed regardless of this flag. Default true; see `.default`.
    public var showUpdateNotesOnLaunch: Bool

    // Menu bar: how many recent clips the menu-bar popover lists (click-to-paste). A user setting
    // (General ▸ Menu bar), not a build constant. Range 0...25: 0 hides the recent list, 25 is the
    // floor of `maxItems`. Default 5; clamped on decode so a stale/hand-edited blob can't exceed it.
    public var menuRecentItemCount: Int

    // feature-17: the mask style + real-size disclosure for secret-shaped rows. Both are
    // conservative-by-default opt-ins (CLAUDE.md §6): hideAll shows no fragment, and the bullet
    // count reads the neutral default length, never the secret's real size, until the user
    // deliberately opts into either.
    public var secretMaskStyle: SecretMaskStyle
    public var showRealSecretSize: Bool

    public static let defaultDeniedBundleIDs: Set<String> = [
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx-helper",
        "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc",
        "com.apple.Passwords"
    ]

    /// Allowed ranges/steps for the numeric settings, defined once and shared by the decode clamps
    /// (this file) and the Settings controls (SettingsView), so a bound can't drift between them.
    /// These are value bounds; the Settings window's LAYOUT dimensions live in `SettingsLayout`.
    public static let maxItemsRange: ClosedRange<Int> = 25...5000
    public static let maxItemsStep: Int = 25
    public static let menuRecentItemRange: ClosedRange<Int> = 0...25

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.default
        self.maxItems = try c.decodeIfPresent(Int.self, forKey: .maxItems) ?? fallback.maxItems
        self.maxImageBytes = try c.decodeIfPresent(Int.self, forKey: .maxImageBytes) ?? fallback.maxImageBytes
        self.maxInlineTextBytes = try c.decodeIfPresent(Int.self, forKey: .maxInlineTextBytes) ?? fallback.maxInlineTextBytes
        self.autoPasteEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoPasteEnabled) ?? fallback.autoPasteEnabled
        self.requireTouchIDOnOpen = try c.decodeIfPresent(Bool.self, forKey: .requireTouchIDOnOpen) ?? fallback.requireTouchIDOnOpen
        self.requireTouchIDForCredentials = try c.decodeIfPresent(Bool.self, forKey: .requireTouchIDForCredentials) ?? fallback.requireTouchIDForCredentials
        self.maskWhileRecording = try c.decodeIfPresent(Bool.self, forKey: .maskWhileRecording) ?? fallback.maskWhileRecording
        self.idleLockSeconds = try c.decodeIfPresent(Int.self, forKey: .idleLockSeconds) ?? fallback.idleLockSeconds
        self.categoryTTLs = try c.decodeIfPresent([PrimaryType: TTLOption].self, forKey: .categoryTTLs) ?? fallback.categoryTTLs
        self.deniedBundleIDs = try c.decodeIfPresent(Set<String>.self, forKey: .deniedBundleIDs) ?? fallback.deniedBundleIDs
        self.syncEnabled = try c.decodeIfPresent(Bool.self, forKey: .syncEnabled) ?? fallback.syncEnabled
        self.syncedCategories = try c.decodeIfPresent(Set<PrimaryType>.self, forKey: .syncedCategories) ?? fallback.syncedCategories
        self.pollingIdleHz = try c.decodeIfPresent(Double.self, forKey: .pollingIdleHz) ?? fallback.pollingIdleHz
        self.pollingBoostHz = try c.decodeIfPresent(Double.self, forKey: .pollingBoostHz) ?? fallback.pollingBoostHz
        self.pollingBoostSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .pollingBoostSeconds) ?? fallback.pollingBoostSeconds
        // Folder-watch is opt-in and off on absence, matching `.default`: an upgrading user whose
        // blob predates these fields must not have screenshot folder-watch silently switched on,
        // and a fresh install watches nothing either (consent-first; the user enables it explicitly).
        self.screenshotAutoCaptureEnabled = try c.decodeIfPresent(Bool.self, forKey: .screenshotAutoCaptureEnabled) ?? false
        self.watchedFolders = try c.decodeIfPresent([WatchedFolder].self, forKey: .watchedFolders) ?? []
        self.captureClipboardImages = try c.decodeIfPresent(Bool.self, forKey: .captureClipboardImages) ?? fallback.captureClipboardImages
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? fallback.launchAtLogin
        self.previewPaneEnabled = try c.decodeIfPresent(Bool.self, forKey: .previewPaneEnabled) ?? fallback.previewPaneEnabled
        self.rowDensity = try c.decodeIfPresent(RowDensity.self, forKey: .rowDensity) ?? fallback.rowDensity
        self.typeIndicator = try c.decodeIfPresent(TypeIndicator.self, forKey: .typeIndicator) ?? fallback.typeIndicator
        self.inlineActions = try c.decodeIfPresent(Bool.self, forKey: .inlineActions) ?? fallback.inlineActions
        self.quickStripMode = try c.decodeIfPresent(Bool.self, forKey: .quickStripMode) ?? fallback.quickStripMode
        self.pasteOnSelect = try c.decodeIfPresent(Bool.self, forKey: .pasteOnSelect) ?? fallback.pasteOnSelect
        self.captureAnimationEnabled = try c.decodeIfPresent(Bool.self, forKey: .captureAnimationEnabled) ?? fallback.captureAnimationEnabled
        // A pre-feature blob (no key) loads all nine, so the master-on default keeps pulsing for
        // everything: byte-for-byte the old behavior (the syncedCategories/categoryTTLs precedent).
        self.captureAnimationCategories = try c.decodeIfPresent(Set<PrimaryType>.self, forKey: .captureAnimationCategories) ?? fallback.captureAnimationCategories
        self.ocrImageText = try c.decodeIfPresent(Bool.self, forKey: .ocrImageText) ?? fallback.ocrImageText
        self.suppressedNotices = try c.decodeIfPresent(Set<String>.self, forKey: .suppressedNotices) ?? fallback.suppressedNotices
        self.showUpdateNotesOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .showUpdateNotesOnLaunch) ?? fallback.showUpdateNotesOnLaunch
        // Clamp to `menuRecentItemRange` on load: 0 hides the menu's recent list, 25 is the smallest
        // history cap. A hand-edited or out-of-range blob is pulled back into range rather than trusted.
        let decodedRecent = try c.decodeIfPresent(Int.self, forKey: .menuRecentItemCount) ?? fallback.menuRecentItemCount
        self.menuRecentItemCount = min(Self.menuRecentItemRange.upperBound,
                                       max(Self.menuRecentItemRange.lowerBound, decodedRecent))
        // Deliberate deviation from decodeIfPresent (Decision 4): `try?` swallows BOTH a missing
        // key (older blob) and an unknown raw value (a future style this build doesn't know),
        // degrading only THIS key to the conservative default instead of throwing the whole
        // decode away and resetting every other security setting.
        self.secretMaskStyle = (try? c.decode(SecretMaskStyle.self, forKey: .secretMaskStyle)) ?? .hideAll
        self.showRealSecretSize = try c.decodeIfPresent(Bool.self, forKey: .showRealSecretSize) ?? fallback.showRealSecretSize
    }

    public init(
        maxItems: Int,
        maxImageBytes: Int,
        maxInlineTextBytes: Int,
        autoPasteEnabled: Bool,
        requireTouchIDOnOpen: Bool,
        requireTouchIDForCredentials: Bool,
        maskWhileRecording: Bool,
        idleLockSeconds: Int,
        categoryTTLs: [PrimaryType: TTLOption],
        deniedBundleIDs: Set<String>,
        syncEnabled: Bool,
        syncedCategories: Set<PrimaryType>,
        pollingIdleHz: Double,
        pollingBoostHz: Double,
        pollingBoostSeconds: TimeInterval,
        screenshotAutoCaptureEnabled: Bool,
        watchedFolders: [WatchedFolder],
        captureClipboardImages: Bool = true,   // appended, defaulted -> keeps the positional init source-compatible
        launchAtLogin: Bool = false,      // appended, defaulted -> keeps the positional init source-compatible
        previewPaneEnabled: Bool = true,
        rowDensity: RowDensity = .comfortable,
        typeIndicator: TypeIndicator = .chip,
        inlineActions: Bool = true,
        quickStripMode: Bool = false,
        pasteOnSelect: Bool = false,
        captureAnimationEnabled: Bool = true,
        captureAnimationCategories: Set<PrimaryType> = Set(PrimaryType.allCases),
        ocrImageText: Bool = false,
        suppressedNotices: Set<String> = [],
        showUpdateNotesOnLaunch: Bool = true,
        menuRecentItemCount: Int = 5,
        secretMaskStyle: SecretMaskStyle = .hideAll,
        showRealSecretSize: Bool = false
    ) {
        self.maxItems = maxItems
        self.maxImageBytes = maxImageBytes
        self.maxInlineTextBytes = maxInlineTextBytes
        self.autoPasteEnabled = autoPasteEnabled
        self.requireTouchIDOnOpen = requireTouchIDOnOpen
        self.requireTouchIDForCredentials = requireTouchIDForCredentials
        self.maskWhileRecording = maskWhileRecording
        self.idleLockSeconds = idleLockSeconds
        self.categoryTTLs = categoryTTLs
        self.deniedBundleIDs = deniedBundleIDs
        self.syncEnabled = syncEnabled
        self.syncedCategories = syncedCategories
        self.pollingIdleHz = pollingIdleHz
        self.pollingBoostHz = pollingBoostHz
        self.pollingBoostSeconds = pollingBoostSeconds
        self.screenshotAutoCaptureEnabled = screenshotAutoCaptureEnabled
        self.watchedFolders = watchedFolders
        self.captureClipboardImages = captureClipboardImages
        self.launchAtLogin = launchAtLogin
        self.previewPaneEnabled = previewPaneEnabled
        self.rowDensity = rowDensity
        self.typeIndicator = typeIndicator
        self.inlineActions = inlineActions
        self.quickStripMode = quickStripMode
        self.pasteOnSelect = pasteOnSelect
        self.captureAnimationEnabled = captureAnimationEnabled
        self.captureAnimationCategories = captureAnimationCategories
        self.ocrImageText = ocrImageText
        self.suppressedNotices = suppressedNotices
        self.showUpdateNotesOnLaunch = showUpdateNotesOnLaunch
        self.menuRecentItemCount = menuRecentItemCount
        self.secretMaskStyle = secretMaskStyle
        self.showRealSecretSize = showRealSecretSize
    }

    public static let `default` = AppSettings(
        maxItems: 25,
        maxImageBytes: 10 * 1024 * 1024,
        maxInlineTextBytes: 4 * 1024 * 1024,
        autoPasteEnabled: true,
        requireTouchIDOnOpen: false,
        requireTouchIDForCredentials: true,
        maskWhileRecording: true,
        idleLockSeconds: 300,
        categoryTTLs: [
            .text: .days(7),
            .link: .days(30),
            .image: .hours(24),
            .code: .days(7),
            .credential: .seconds(60),
            .personalInfo: .days(7),
            .color: .forever,
            .file: .days(30),
            .other: .days(7)
        ],
        deniedBundleIDs: defaultDeniedBundleIDs,
        syncEnabled: false,
        syncedCategories: [.text, .link, .image, .code, .color],
        pollingIdleHz: 1.0,
        pollingBoostHz: 4.0,
        pollingBoostSeconds: 5.0,
        // Folder-watch is OPT-IN (consent-first, CLAUDE.md §1/§6). A fresh install watches
        // nothing, so launch never probes a TCC-protected directory (~/Desktop) and never trips
        // a folder permission prompt at startup. The user enables it and picks the folder in
        // Settings ▸ Capture, where the OS prompt at that moment is the expected consent gesture.
        // (Clipboard image capture below stays opt-out: it needs no folder/permission grant.)
        screenshotAutoCaptureEnabled: false,
        watchedFolders: [],
        // Opt-out, not opt-in: clipboard screenshots are a core use case, so capture is on by
        // default. The user can disable it here or straight from an oversize/failure notice.
        captureClipboardImages: true,
        // Consent-first: never install a login item the user didn't ask for (CLAUDE.md §1/§6).
        // It's a one-toggle opt-in in General settings instead.
        launchAtLogin: false,
        previewPaneEnabled: true,
        rowDensity: .comfortable,
        typeIndicator: .chip,
        inlineActions: true,
        quickStripMode: false,
        pasteOnSelect: false,
        captureAnimationEnabled: true,
        // Every category animates by default, so the master toggle alone behaves exactly as it
        // did before ui-14; muting a category is an explicit opt-out.
        captureAnimationCategories: Set(PrimaryType.allCases),
        // Consent-first and cost-aware: recognizing text in every image is extra work
        // and extra derived content; the user opts in (CLAUDE.md §6 concealed-by-default).
        ocrImageText: false,
        // Nothing muted until the user explicitly checks "Don't show this again" on an advisory.
        suppressedNotices: [],
        // The notes pop on an upgrade by default; opt out in General settings. Defaulting
        // to true on absence is safe (unlike a capture toggle): it only shows a changelog.
        showUpdateNotesOnLaunch: true,
        // 5 recent clips in the menu by default; user-tunable 0...25 in General ▸ Menu bar.
        menuRecentItemCount: 5,
        // Conservative by construction (CLAUDE.md §6): no fragment shown, no real length shown,
        // until the user opts into either from Settings ▸ Security ▸ Secret display.
        secretMaskStyle: .hideAll,
        showRealSecretSize: false
    )
}

public extension AppSettings {
    /// The ui-14 pulse gate: pulse only when the master animation is on AND this category is animated.
    /// Pure, so the menu-bar pulse decision is unit-tested without a status item. The master `&&` is
    /// first, so a muted master silences every category regardless of the set (the single off switch).
    func shouldAnimateCapture(for category: PrimaryType) -> Bool {
        captureAnimationEnabled && captureAnimationCategories.contains(category)
    }

    /// The menu-bar "capture screenshots & images" master toggle (ui-16, bug G), as a pure decision so
    /// it is unit-tested without an AppDelegate. If ANY capture is on (clipboard images OR folder-watch)
    /// it clears both; otherwise it turns on only the permissionless clipboard-image path.
    ///
    /// SECURITY INVARIANT: the result's `screenshotAutoCaptureEnabled` is ALWAYS false. The popover
    /// master can never silently arm folder-watch, which needs its own folder grant in Settings ▸
    /// Capture; turning the master back on re-enables only the clipboard-image path.
    func togglingScreenshotMaster() -> AppSettings {
        var updated = self
        let anyOn = captureClipboardImages || screenshotAutoCaptureEnabled
        if anyOn {
            updated.captureClipboardImages = false
            updated.screenshotAutoCaptureEnabled = false
        } else {
            updated.captureClipboardImages = true
        }
        return updated
    }

    /// One metadata-only "Setting changed: …" line per field that differs from `old`. Pure, so the
    /// feature-16 settings observer can emit it from the single `update(settings:)` choke point and
    /// the "every field is covered" guard is a unit test. Settings hold no clipboard content, so
    /// every line is metadata (field name + new value, deny-list/synced counts, folder names).
    ///
    /// `suppressedNotices` is deliberately NOT reported here: the suppress action is already recorded
    /// through the notice trail, so emitting it again would double the entry.
    func changeMessages(since old: AppSettings) -> [String] {
        var messages: [String] = []
        func note(_ message: String) { messages.append("Setting changed: \(message)") }
        func bool(_ name: String, _ oldValue: Bool, _ newValue: Bool) {
            if oldValue != newValue { note("\(name) \(newValue ? "on" : "off")") }
        }

        if old.maxItems != maxItems { note("History limit \(old.maxItems) to \(maxItems)") }
        if old.maxImageBytes != maxImageBytes {
            note("Image cap \(LogMessage.formatBytes(old.maxImageBytes)) to \(LogMessage.formatBytes(maxImageBytes))")
        }
        if old.maxInlineTextBytes != maxInlineTextBytes {
            note("Text cap \(LogMessage.formatBytes(old.maxInlineTextBytes)) to \(LogMessage.formatBytes(maxInlineTextBytes))")
        }
        bool("Auto-paste", old.autoPasteEnabled, autoPasteEnabled)
        bool("Touch ID on open", old.requireTouchIDOnOpen, requireTouchIDOnOpen)
        bool("Touch ID for credentials", old.requireTouchIDForCredentials, requireTouchIDForCredentials)
        bool("Mask while recording", old.maskWhileRecording, maskWhileRecording)
        if old.idleLockSeconds != idleLockSeconds { note("Idle lock \(old.idleLockSeconds)s to \(idleLockSeconds)s") }

        for type in PrimaryType.allCases where old.categoryTTLs[type] != categoryTTLs[type] {
            note("\(type.rawValue) TTL \(Self.ttlDescription(old.categoryTTLs[type])) to \(Self.ttlDescription(categoryTTLs[type]))")
        }

        if old.deniedBundleIDs != deniedBundleIDs {
            let added = deniedBundleIDs.subtracting(old.deniedBundleIDs).count
            let removed = old.deniedBundleIDs.subtracting(deniedBundleIDs).count
            note("Deny list +\(added) -\(removed)")
        }
        bool("Sync", old.syncEnabled, syncEnabled)
        if old.syncedCategories != syncedCategories {
            let added = syncedCategories.subtracting(old.syncedCategories).count
            let removed = old.syncedCategories.subtracting(syncedCategories).count
            note("Synced categories +\(added) -\(removed)")
        }
        if old.pollingIdleHz != pollingIdleHz { note("Idle polling \(old.pollingIdleHz) to \(pollingIdleHz) Hz") }
        if old.pollingBoostHz != pollingBoostHz { note("Boost polling \(old.pollingBoostHz) to \(pollingBoostHz) Hz") }
        if old.pollingBoostSeconds != pollingBoostSeconds { note("Boost window \(old.pollingBoostSeconds)s to \(pollingBoostSeconds)s") }
        bool("Screenshot folder watch", old.screenshotAutoCaptureEnabled, screenshotAutoCaptureEnabled)

        if old.watchedFolders != watchedFolders {
            let oldIDs = Set(old.watchedFolders.map(\.id))
            let newIDs = Set(watchedFolders.map(\.id))
            for folder in watchedFolders where !oldIDs.contains(folder.id) {
                note("Watched folder added \(folder.displayName)")
            }
            for folder in old.watchedFolders where !newIDs.contains(folder.id) {
                note("Watched folder removed \(folder.displayName)")
            }
        }
        bool("Clipboard image capture", old.captureClipboardImages, captureClipboardImages)
        bool("Launch at login", old.launchAtLogin, launchAtLogin)
        bool("Preview pane", old.previewPaneEnabled, previewPaneEnabled)
        if old.rowDensity != rowDensity { note("Row density \(old.rowDensity.rawValue) to \(rowDensity.rawValue)") }
        if old.typeIndicator != typeIndicator { note("Type indicator \(old.typeIndicator.rawValue) to \(typeIndicator.rawValue)") }
        bool("Inline actions", old.inlineActions, inlineActions)
        bool("Quick strip mode", old.quickStripMode, quickStripMode)
        bool("Paste on select", old.pasteOnSelect, pasteOnSelect)
        bool("Capture animation", old.captureAnimationEnabled, captureAnimationEnabled)
        if old.captureAnimationCategories != captureAnimationCategories {
            let added = captureAnimationCategories.subtracting(old.captureAnimationCategories).count
            let removed = old.captureAnimationCategories.subtracting(captureAnimationCategories).count
            note("Animated categories +\(added) -\(removed)")
        }
        bool("OCR image text", old.ocrImageText, ocrImageText)
        bool("Show update notes on launch", old.showUpdateNotesOnLaunch, showUpdateNotesOnLaunch)
        if old.menuRecentItemCount != menuRecentItemCount {
            note("Menu recent items \(old.menuRecentItemCount) to \(menuRecentItemCount)")
        }
        if old.secretMaskStyle != secretMaskStyle {
            note("Secret mask style \(old.secretMaskStyle.rawValue) to \(secretMaskStyle.rawValue)")
        }
        bool("Show real secret length", old.showRealSecretSize, showRealSecretSize)

        return messages
    }

    /// Human, content-free rendering of a category TTL for the settings-change line.
    private static func ttlDescription(_ option: TTLOption?) -> String {
        guard let option else { return "default" }
        switch option {
        case .seconds(let s): return "\(s)s"
        case .minutes(let m): return "\(m)m"
        case .hours(let h): return "\(h)h"
        case .days(let d): return "\(d)d"
        case .forever: return "forever"
        }
    }
}

/// Row height/spacing in the history panel. ui-01 wires this to row padding; the
/// full per-density layouts live in ui-04.
public enum RowDensity: String, Codable, Hashable, Sendable, CaseIterable {
    case compact, comfortable, rich
}

/// How a row signals its category: an icon chip (shipped), a leading color bar (ui-04), or
/// nothing at all (`none`, a plain text-only list). The field is the source of truth.
public enum TypeIndicator: String, Codable, Hashable, Sendable, CaseIterable {
    case chip, bar, none
}

/// feature-17: how a masked secret's row/detail rendering partially identifies the underlying
/// value. `.hideAll` (default) shows no fragment; the other three reveal a head and/or tail
/// substring, gated by `SecretMaskPolicy`'s short-secret guard. String-raw so it round-trips
/// through `AppSettings`' JSON blob.
public enum SecretMaskStyle: String, Codable, CaseIterable, Sendable {
    case hideAll, showTail, showHead, showEnds
}

public enum TTLOption: Codable, Hashable, Sendable {
    case seconds(Int)
    case minutes(Int)
    case hours(Int)
    case days(Int)
    case forever

    public func ttl() -> TimeInterval? {
        switch self {
        case .seconds(let s): return TimeInterval(s)
        case .minutes(let m): return TimeInterval(m * 60)
        case .hours(let h): return TimeInterval(h * 3600)
        case .days(let d): return TimeInterval(d * 86400)
        case .forever: return nil
        }
    }
}
