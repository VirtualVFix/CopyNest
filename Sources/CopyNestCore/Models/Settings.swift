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

    // feature-17: the mask style for secret-shaped rows. Conservative-by-default (CLAUDE.md
    // §6): hideAll shows no fragment; the bullet count is always the neutral default length,
    // never the secret's real size (fix-25 removed the disclosure toggle entirely).
    public var secretMaskStyle: SecretMaskStyle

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

    /// Explicit, not synthesized: the fix-17 decode helpers take `CodingKeys` as a parameter type
    /// outside `init(from:)`, where a synthesized `CodingKeys` isn't visible. Cases match stored
    /// properties 1:1 with no explicit `rawValue`, so the wire format (and `encode(to:)`) is unchanged.
    private enum CodingKeys: String, CodingKey {
        case maxItems, maxImageBytes, maxInlineTextBytes, autoPasteEnabled, requireTouchIDOnOpen,
             requireTouchIDForCredentials, maskWhileRecording, idleLockSeconds, categoryTTLs,
             deniedBundleIDs, syncEnabled, syncedCategories, pollingIdleHz, pollingBoostHz,
             pollingBoostSeconds, screenshotAutoCaptureEnabled, watchedFolders, captureClipboardImages,
             launchAtLogin, previewPaneEnabled, rowDensity, typeIndicator, inlineActions,
             quickStripMode, pasteOnSelect, captureAnimationEnabled, captureAnimationCategories,
             ocrImageText, suppressedNotices, showUpdateNotesOnLaunch, menuRecentItemCount,
             secretMaskStyle
    }

    /// fix-17: per-field-tolerant decode. Every field decodes independently through
    /// `decodeOrDefault` (or a bespoke variant for `categoryTTLs`/`suppressedNotices`), so one bad
    /// field -- an unknown enum raw value, a wrong JSON type -- degrades only that field instead of
    /// throwing the whole blob away and silently resetting every other security setting (CLAUDE.md
    /// §6). `init(from:)` itself therefore never throws on a malformed FIELD; it can still throw if
    /// the top-level shape isn't a keyed container at all (`decoder.container(keyedBy:)` below),
    /// which `SettingsStore.loadReporting()` treats as the tier-(a) whole-blob fallback.
    ///
    /// `decoder.userInfo[SettingsCodingUserInfo.fallbackReportKey]` optionally carries a
    /// `SettingsFallbackBox`: when present (installed by `loadReporting()`), every per-field
    /// fallback records the FIELD NAME ONLY into it. A plain `JSONDecoder().decode(AppSettings.self,
    /// from:)` call (no box installed) decodes exactly as before, just unobserved.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.default
        let box = decoder.userInfo[SettingsCodingUserInfo.fallbackReportKey] as? SettingsFallbackBox

        self.maxItems = Self.decodeOrDefault(Int.self, key: .maxItems, default: fallback.maxItems, from: c, into: box)
        self.maxImageBytes = Self.decodeOrDefault(Int.self, key: .maxImageBytes, default: fallback.maxImageBytes, from: c, into: box)
        self.maxInlineTextBytes = Self.decodeOrDefault(Int.self, key: .maxInlineTextBytes, default: fallback.maxInlineTextBytes, from: c, into: box)
        self.autoPasteEnabled = Self.decodeOrDefault(Bool.self, key: .autoPasteEnabled, default: fallback.autoPasteEnabled, from: c, into: box)
        self.requireTouchIDOnOpen = Self.decodeOrDefault(Bool.self, key: .requireTouchIDOnOpen, default: fallback.requireTouchIDOnOpen, from: c, into: box)
        self.requireTouchIDForCredentials = Self.decodeOrDefault(Bool.self, key: .requireTouchIDForCredentials, default: fallback.requireTouchIDForCredentials, from: c, into: box)
        self.maskWhileRecording = Self.decodeOrDefault(Bool.self, key: .maskWhileRecording, default: fallback.maskWhileRecording, from: c, into: box)
        self.idleLockSeconds = Self.decodeOrDefault(Int.self, key: .idleLockSeconds, default: fallback.idleLockSeconds, from: c, into: box)
        // Per-CATEGORY tolerant, not just per-field: a missing category key backfills silently (a
        // normal upgrade, e.g. a pre-.personalInfo blob), but a present, corrupt entry backfills
        // AND reports -- see `decodeCategoryTTLs`.
        self.categoryTTLs = Self.decodeCategoryTTLs(from: c, default: fallback.categoryTTLs, into: box)
        self.deniedBundleIDs = Self.decodeOrDefault(Set<String>.self, key: .deniedBundleIDs, default: fallback.deniedBundleIDs, from: c, into: box)
        self.syncEnabled = Self.decodeOrDefault(Bool.self, key: .syncEnabled, default: fallback.syncEnabled, from: c, into: box)
        self.syncedCategories = Self.decodeOrDefault(Set<PrimaryType>.self, key: .syncedCategories, default: fallback.syncedCategories, from: c, into: box)
        self.pollingIdleHz = Self.decodeOrDefault(Double.self, key: .pollingIdleHz, default: fallback.pollingIdleHz, from: c, into: box)
        self.pollingBoostHz = Self.decodeOrDefault(Double.self, key: .pollingBoostHz, default: fallback.pollingBoostHz, from: c, into: box)
        self.pollingBoostSeconds = Self.decodeOrDefault(TimeInterval.self, key: .pollingBoostSeconds, default: fallback.pollingBoostSeconds, from: c, into: box)
        // Folder-watch is opt-in and off on absence, matching `.default`: an upgrading user whose
        // blob predates these fields must not have screenshot folder-watch silently switched on,
        // and a fresh install watches nothing either (consent-first; the user enables it explicitly).
        self.screenshotAutoCaptureEnabled = Self.decodeOrDefault(Bool.self, key: .screenshotAutoCaptureEnabled, default: false, from: c, into: box)
        self.watchedFolders = Self.decodeOrDefault([WatchedFolder].self, key: .watchedFolders, default: [], from: c, into: box)
        self.captureClipboardImages = Self.decodeOrDefault(Bool.self, key: .captureClipboardImages, default: fallback.captureClipboardImages, from: c, into: box)
        self.launchAtLogin = Self.decodeOrDefault(Bool.self, key: .launchAtLogin, default: fallback.launchAtLogin, from: c, into: box)
        self.previewPaneEnabled = Self.decodeOrDefault(Bool.self, key: .previewPaneEnabled, default: fallback.previewPaneEnabled, from: c, into: box)
        self.rowDensity = Self.decodeOrDefault(RowDensity.self, key: .rowDensity, default: fallback.rowDensity, from: c, into: box)
        self.typeIndicator = Self.decodeOrDefault(TypeIndicator.self, key: .typeIndicator, default: fallback.typeIndicator, from: c, into: box)
        self.inlineActions = Self.decodeOrDefault(Bool.self, key: .inlineActions, default: fallback.inlineActions, from: c, into: box)
        self.quickStripMode = Self.decodeOrDefault(Bool.self, key: .quickStripMode, default: fallback.quickStripMode, from: c, into: box)
        self.pasteOnSelect = Self.decodeOrDefault(Bool.self, key: .pasteOnSelect, default: fallback.pasteOnSelect, from: c, into: box)
        self.captureAnimationEnabled = Self.decodeOrDefault(Bool.self, key: .captureAnimationEnabled, default: fallback.captureAnimationEnabled, from: c, into: box)
        // A pre-feature blob (no key) loads all nine, so the master-on default keeps pulsing for
        // everything: byte-for-byte the old behavior (the syncedCategories/categoryTTLs precedent).
        self.captureAnimationCategories = Self.decodeOrDefault(Set<PrimaryType>.self, key: .captureAnimationCategories, default: fallback.captureAnimationCategories, from: c, into: box)
        self.ocrImageText = Self.decodeOrDefault(Bool.self, key: .ocrImageText, default: fallback.ocrImageText, from: c, into: box)
        // Sanitize on top of the per-field fallback: a never-suppressible kind must never survive
        // in this set even if it decoded cleanly -- the write-side close of NoticeDecision's
        // read-side defense. See `decodeSuppressedNotices`.
        self.suppressedNotices = Self.decodeSuppressedNotices(from: c, default: fallback.suppressedNotices, into: box)
        self.showUpdateNotesOnLaunch = Self.decodeOrDefault(Bool.self, key: .showUpdateNotesOnLaunch, default: fallback.showUpdateNotesOnLaunch, from: c, into: box)
        // Clamp to `menuRecentItemRange` on load: 0 hides the menu's recent list, 25 is the smallest
        // history cap. A hand-edited or out-of-range blob is pulled back into range rather than trusted.
        let decodedRecent = Self.decodeOrDefault(Int.self, key: .menuRecentItemCount, default: fallback.menuRecentItemCount, from: c, into: box)
        self.menuRecentItemCount = min(Self.menuRecentItemRange.upperBound,
                                       max(Self.menuRecentItemRange.lowerBound, decodedRecent))
        // Decision 4 (feature-17): an unknown raw value from a future style (a downgrade scenario)
        // degrades to the conservative default for just this key, same as every other field now
        // that `decodeOrDefault` carries the same try?-based tolerance everywhere.
        self.secretMaskStyle = Self.decodeOrDefault(SecretMaskStyle.self, key: .secretMaskStyle, default: .hideAll, from: c, into: box)
    }

    /// The per-field decode-or-default primitive every scalar/collection field above shares: a
    /// genuinely MISSING key silently takes `defaultValue` (a normal upgrade path, never reported);
    /// a PRESENT key that fails to decode (unknown enum case, wrong JSON type) also takes
    /// `defaultValue` but records `key`'s name into `box` -- the tier-(b) single-field fallback.
    private static func decodeOrDefault<T: Decodable>(
        _ type: T.Type,
        key: CodingKeys,
        default defaultValue: T,
        from container: KeyedDecodingContainer<CodingKeys>,
        into box: SettingsFallbackBox?
    ) -> T {
        guard container.contains(key) else { return defaultValue }
        if let decoded = try? container.decode(T.self, forKey: key) {
            return decoded
        }
        box?.record(key.stringValue)
        return defaultValue
    }

    /// `categoryTTLs` needs finer granularity than `decodeOrDefault`: a MISSING category key (an
    /// old blob predating a category) must backfill silently, but a PRESENT, corrupt entry (an
    /// unknown `TTLOption` case) must backfill AND report -- and a corrupt entry must never discard
    /// its well-formed siblings. `superDecoder()` walks the encoded alternating key/value array one
    /// element at a time; each element decodes into a scoped `Decoder`, so a failed value-level
    /// conversion never disturbs the walk's position, unlike decoding `[PrimaryType: TTLOption]` in
    /// one shot (which throws away the whole map on a single bad entry).
    private static func decodeCategoryTTLs(
        from container: KeyedDecodingContainer<CodingKeys>,
        default defaultMap: [PrimaryType: TTLOption],
        into box: SettingsFallbackBox?
    ) -> [PrimaryType: TTLOption] {
        guard container.contains(.categoryTTLs) else { return defaultMap }
        guard var unkeyed = try? container.nestedUnkeyedContainer(forKey: .categoryTTLs) else {
            box?.record(CodingKeys.categoryTTLs.stringValue)
            return defaultMap
        }

        // Seed from default: a category this blob never mentions -- an old build, or one dropped
        // by the per-entry corruption handling below -- keeps its real default TTL, never a nil
        // (keep-forever) entry (CLAUDE.md §6: absence is never an implicit keep-forever).
        var result = defaultMap
        var corrupted = false

        while !unkeyed.isAtEnd {
            guard let keyDecoder = try? unkeyed.superDecoder(),
                  let rawKey = try? String(from: keyDecoder),
                  !unkeyed.isAtEnd,
                  let valueDecoder = try? unkeyed.superDecoder()
            else {
                // Malformed pair shape (a dangling key, or a key that isn't even a string): stop,
                // don't misread -- but report it exactly like a corrupt VALUE, so a structural
                // truncation is never as silent as a same-position wrong-TYPE value.
                corrupted = true
                break
            }

            guard let category = PrimaryType(rawValue: rawKey) else { continue }   // forward-compat category name

            if let value = try? TTLOption(from: valueDecoder) {
                result[category] = value
            } else {
                corrupted = true   // this one entry stays at its seeded default
            }
        }

        if corrupted {
            box?.record(CodingKeys.categoryTTLs.stringValue)
        }
        return result
    }

    /// The write-side close of `NoticeDecision.shouldPresent`'s read-side defense: a persisted
    /// `suppressedNotices` set must never carry a never-suppressible (permission) kind, even if it
    /// decoded cleanly as a `Set<String>`. An unrecognized raw value (a future `NoticeKind` this
    /// build doesn't know) is left alone -- it isn't ours to judge, and it isn't a suppressible kind
    /// either.
    private static func decodeSuppressedNotices(
        from container: KeyedDecodingContainer<CodingKeys>,
        default defaultValue: Set<String>,
        into box: SettingsFallbackBox?
    ) -> Set<String> {
        let decoded = Self.decodeOrDefault(Set<String>.self, key: .suppressedNotices, default: defaultValue, from: container, into: box)
        let sanitized = decoded.filter { raw in
            guard let kind = NoticeKind(rawValue: raw) else { return true }
            return kind.isSuppressible
        }
        if sanitized != decoded {
            box?.record("suppressedNotices.sanitized")
        }
        return sanitized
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
        secretMaskStyle: SecretMaskStyle = .hideAll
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
        // Conservative by construction (CLAUDE.md §6): no fragment shown until the user opts in
        // from Settings ▸ Security ▸ Secret display. The real secret length is never shown at all.
        secretMaskStyle: .hideAll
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
