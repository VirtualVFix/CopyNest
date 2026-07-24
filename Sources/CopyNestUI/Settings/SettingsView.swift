// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CopyNestCore
import KeyboardShortcuts

/// The Settings sidebar sections, in display order (matches the pre-refactor TabView).
/// Pure and CaseIterable so the sidebar list and the detail switch read one source, and
/// the order/labels are unit-tested. String-raw so it drives List(selection:) and
/// @AppStorage; raw values are stable identifiers (renaming a case would reset a
/// persisted selection to .general, which is safe - see the test).
public enum SettingsSection: String, CaseIterable, Identifiable {
    // ui-13 inserts `.permissions` at index 6, between `.keyboard` and `.logs`: `.logs` STAYS last and
    // the first six keep their raw values, so a persisted selection can't shift (two guard tests).
    case general, view, capture, security, sync, keyboard, permissions, logs

    public var id: String { rawValue }

    /// The @AppStorage key for the persisted sidebar selection. Exposed as one constant (and public,
    /// so the app-module deep-link helper `AppDelegate.openSettings(to:)` and the @AppStorage write the
    /// SAME string). ui-15 reuses this + `openSettings(to: .permissions)` to land notices on the pane.
    public static let selectionDefaultsKey = "settings.selectedSection"

    var title: String {
        switch self {
        case .general:     return "General"
        case .view:        return "View"
        case .capture:     return "Capture"
        case .security:    return "Security"
        case .sync:        return "Sync"
        case .keyboard:    return "Keyboard"
        case .permissions: return "Permissions"
        case .logs:        return "Logs"
        }
    }

    var systemImage: String {
        switch self {
        case .general:     return "gearshape"
        case .view:        return "slider.horizontal.3"
        case .capture:     return "doc.on.clipboard"
        case .security:    return "lock"
        case .sync:        return "icloud"
        case .keyboard:    return "keyboard"
        case .permissions: return "checkmark.shield"
        case .logs:        return "list.bullet.rectangle"
        }
    }
}

public struct SettingsView: View {
    @Binding var settings: AppSettings
    // @AppStorage, NOT @SceneStorage: the visible Settings window is a hand-built NSWindow
    // hosting this view via NSHostingController (AppDelegate.openSettings), which has no
    // SwiftUI scene. @SceneStorage needs a scene to back it; without one it silently drops
    // selection writes, so the sidebar highlights a row but the detail snaps back to .general
    // and every tab past General appears to do nothing. @AppStorage is UserDefaults-backed,
    // works in a scene-less host, and still persists the choice across launches.
    @AppStorage(SettingsSection.selectionDefaultsKey) private var selectedSection: SettingsSection = .general

    /// ui-19: builds the Logs view model over the app's real LogStore + live notice center. Returns
    /// nil before bootstrap (the store isn't up yet); Settings can only open after bootstrap, so in
    /// practice it is non-nil. Defaulted so other call sites stay unchanged.
    private let makeLogsViewModel: @MainActor () -> LogsViewModel?

    /// ui-13: builds the Permissions view model over the app's real permission probes. Same
    /// nil-before-bootstrap shape as makeLogsViewModel; defaulted so other call sites stay unchanged.
    private let makePermissionsViewModel: @MainActor () -> PermissionsViewModel?

    public init(settings: Binding<AppSettings>,
                makeLogsViewModel: @escaping @MainActor () -> LogsViewModel? = { nil },
                makePermissionsViewModel: @escaping @MainActor () -> PermissionsViewModel? = { nil }) {
        self._settings = settings
        self.makeLogsViewModel = makeLogsViewModel
        self.makePermissionsViewModel = makePermissionsViewModel
    }

    public var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selectedSection) { section in
                Label(section.title, systemImage: section.systemImage)
                    .tag(section)
            }
            // Pin the sidebar to a single width (min == ideal == max). A min..max range let the
            // split view reflow the sidebar when a detail pane (e.g. Logs, with fixed-size toolbar
            // pickers) demanded more width, so switching tabs visibly resized the left panel. A fixed
            // width keeps it identical for every section.
            .navigationSplitViewColumnWidth(SettingsLayout.sidebarWidth)
        } detail: {
            detail(for: selectedSection)
                .formStyle(.grouped)   // grouped-box look for every section (ux #11)
                .navigationTitle(selectedSection.title)
        }
        .frame(minWidth: SettingsLayout.windowMinWidth,
               idealWidth: SettingsLayout.windowIdealWidth,
               maxWidth: SettingsLayout.windowMaxWidth,
               minHeight: SettingsLayout.windowMinHeight,
               idealHeight: SettingsLayout.windowIdealHeight,
               maxHeight: SettingsLayout.windowMaxHeight)
    }

    @MainActor @ViewBuilder
    private func detail(for section: SettingsSection) -> some View {
        switch section {
        case .general:  GeneralTab(settings: $settings)
        case .view:     ViewTab(settings: $settings)
        case .capture:  CaptureTab(settings: $settings)
        case .security: SecurityTab(settings: $settings)
        case .sync:     SyncTab(settings: $settings)
        case .keyboard: KeyboardTab()
        case .permissions:
            if let viewModel = makePermissionsViewModel() {
                PermissionsTab(settings: $settings, viewModel: viewModel)
            } else {
                ContentUnavailableView("Permissions unavailable", systemImage: "checkmark.shield")
            }
        case .logs:
            if let viewModel = makeLogsViewModel() {
                LogsTab(viewModel: viewModel)
            } else {
                ContentUnavailableView("Logs unavailable", systemImage: "list.bullet.rectangle")
            }
        }
    }
}

/// The view-settings controls, shared verbatim between the Settings View tab and the
/// panel's view-options popover so the two surfaces can never drift. Both bind to the
/// same `AppSettings`; the popover's binding routes writes through the panel view model.
struct ViewSettingsControls: View {
    @Binding var settings: AppSettings
    var body: some View {
        // All six view controls ship as of ui-05: Row density (ui-01), Type indicator
        // (ui-04), Inline row actions (ui-03), Quick-strip mode (ui-06), Show preview
        // pane (ui-05), Paste on select (logic ui-03, toggle ui-05). Flipping Quick-strip
        // or Show preview pane snaps the open panel and resizes the window in place.
        Picker("Row density", selection: $settings.rowDensity) {
            Text("Compact").tag(RowDensity.compact)
            Text("Comfortable").tag(RowDensity.comfortable)
            Text("Rich").tag(RowDensity.rich)
        }
        Picker("Type indicator", selection: $settings.typeIndicator) {
            Text("Icon chip").tag(TypeIndicator.chip)
            Text("Color bar").tag(TypeIndicator.bar)
            Text("None").tag(TypeIndicator.none)
        }
        Toggle("Inline row actions", isOn: $settings.inlineActions)
        Toggle("Quick-strip mode", isOn: $settings.quickStripMode)
        Toggle("Show preview pane", isOn: $settings.previewPaneEnabled)
        // Paste-on-select can't coexist with the preview pane: a body click can't both paste
        // and drive a master-detail preview (HistoryPanelViewModel.tapAction already enforces
        // this), so the toggle is disabled while the pane is on.
        Toggle("Paste on select", isOn: $settings.pasteOnSelect)
            .disabled(settings.previewPaneEnabled)
        if settings.previewPaneEnabled {
            Text("Disabled while the preview pane is on — selecting a row previews it instead.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ViewTab: View {
    @Binding var settings: AppSettings
    var body: some View {
        Form {
            Section {
                ViewSettingsControls(settings: $settings)
            } footer: {
                Text("The same controls are in the panel's view-options popover; both stay in sync.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct GeneralTab: View {
    @Binding var settings: AppSettings
    var body: some View {
        Form {
            Section {
                Toggle("Launch CopyNest at login", isOn: $settings.launchAtLogin)
                Toggle("Animate menu-bar icon on copy", isOn: $settings.captureAnimationEnabled)
            }
            Section("Pulse for these categories") {
                // The checked state reads set membership directly, so a greyed list still shows the
                // user's choices (ui-14 decision 5). The pulse looks identical for every category;
                // this only chooses WHICH categories pulse. The whole section greys when the master
                // is off.
                ForEach(CaptureAnimationCategoryList.categories, id: \.self) { type in
                    Toggle(CaptureAnimationCategoryList.settingsLabel(for: type),
                           isOn: categoryToggleBinding($settings, \.captureAnimationCategories, type))
                }
                Text("Unchecked categories still appear in history and update the count; they just don't pulse the icon.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(!CaptureAnimationCategoryList.controlsEnabled(settings))
            Section("Updates") {
                // Opt-OUT: ticked = don't auto-pop. Binds to the INVERSE of the stored
                // preference, the same inversion the What's New window's checkbox uses, so
                // the two never disagree (both write settings.showUpdateNotesOnLaunch).
                Toggle("Never show update notes again", isOn: Binding(
                    get: { !settings.showUpdateNotesOnLaunch },
                    set: { settings.showUpdateNotesOnLaunch = !$0 }
                ))
                Text("Turning this off only stops the pop-up. What's New stays in the menu-bar icon, badged, until you've seen the latest notes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Notifications") {
                // Suppression is never a one-way trap: this re-enables every advisory the user
                // muted with "Don't show this again". Disabled when nothing is muted.
                Button("Show all notifications again") {
                    settings.suppressedNotices.removeAll()
                }
                .disabled(settings.suppressedNotices.isEmpty)
                Text("Re-enables advisories you dismissed with \u{201C}Don\u{2019}t show this again\u{201D}. Action-needed alerts (like a lost folder) can\u{2019}t be muted.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Menu bar") {
                Stepper(value: $settings.menuRecentItemCount, in: AppSettings.menuRecentItemRange) {
                    Text("Recent items in menu: \(settings.menuRecentItemCount)")
                }
                Text("How many recent clips the menu-bar popover lists, newest first. 0 hides the list; use Open history for the rest.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show menu-bar icon", isOn: .constant(true))
                Toggle("Start panel in search-focused mode", isOn: .constant(true))
            } footer: {
                Text("Not yet configurable. Wired up in a later build.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(true)
            Section("When I pick an item") {
                Picker("", selection: $settings.autoPasteEnabled) {
                    Text("Auto-paste into the active app").tag(true)
                    Text("Copy to clipboard, I'll press ⌘V").tag(false)
                }
                .pickerStyle(.radioGroup)
                // ui-13 moved the Accessibility GRANT status to Settings ▸ Permissions (single home,
                // no drift). General keeps only the auto-paste PREFERENCE + a pointer to it.
                if settings.autoPasteEnabled {
                    Text("Auto-paste needs Accessibility. See Settings ▸ Permissions for its status.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// Internal (not file-private) so the pure `appDisplayName(forBundleID:lookup:)` fallback can be
// unit-tested via @testable import; the SwiftUI body itself stays review-/live-verified.
struct CaptureTab: View {
    @Binding var settings: AppSettings

    var body: some View {
        Form {
            Section("History size") {
                Slider(value: Binding(get: { Double(settings.maxItems) }, set: { settings.maxItems = Int($0) }),
                       in: Double(AppSettings.maxItemsRange.lowerBound)...Double(AppSettings.maxItemsRange.upperBound),
                       step: Double(AppSettings.maxItemsStep))
                Text("\(settings.maxItems) items. Pinned items don't count toward this limit.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Section("Maximum image size") {
                Picker("", selection: $settings.maxImageBytes) {
                    Text("5 MB").tag(5 * 1024 * 1024)
                    Text("10 MB").tag(10 * 1024 * 1024)
                    Text("25 MB").tag(25 * 1024 * 1024)
                    Text("50 MB").tag(50 * 1024 * 1024)
                }
                .pickerStyle(.menu)
                Text("Larger images are skipped.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            // fix-19's MEDIUM finding: the oversized-text notice's "Raise limit" action opens
            // Settings ▸ Capture, so this control has to exist for that action to land anywhere.
            // Tiers mirror the image picker (one below default, two above): default is 4 MB.
            Section("Maximum text size") {
                Picker("", selection: $settings.maxInlineTextBytes) {
                    Text("2 MB").tag(2 * 1024 * 1024)
                    Text("4 MB").tag(4 * 1024 * 1024)
                    Text("8 MB").tag(8 * 1024 * 1024)
                    Text("16 MB").tag(16 * 1024 * 1024)
                }
                .pickerStyle(.menu)
                Text("Larger copies (text, HTML, RTF) are skipped.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Section("Screenshots") {
                Toggle("Capture screenshots & images copied to the clipboard", isOn: $settings.captureClipboardImages)
                Text("Clipboard screenshots (⌘⇧⌃3 / ⌘⇧⌃4) and any copied image. Turn off to skip images entirely. Independent of the folder option below.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Auto-capture screenshots saved to disk", isOn: $settings.screenshotAutoCaptureEnabled)
                if settings.screenshotAutoCaptureEnabled {
                    if settings.watchedFolders.isEmpty {
                        Text("No folders watched yet. Add one below.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    WatchedFoldersList(folders: $settings.watchedFolders)
                }
            }

            Section("Image text") {
                Toggle("Make image text searchable (OCR)", isOn: $settings.ocrImageText)
                Text("Recognizes text inside newly captured images, on this Mac only, so search can find them. Applies to new captures; text that looks like a credential is discarded.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Never capture from these apps") {
                if settings.deniedBundleIDs.isEmpty {
                    Text("No apps ignored yet. Add one to stop capturing anything copied from it. Password managers are usually added here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(settings.deniedBundleIDs).sorted(), id: \.self) { bundle in
                        HStack {
                            Image(systemName: "nosign").foregroundStyle(.orange)
                            Text(Self.appDisplayName(forBundleID: bundle))
                            Spacer()
                            Button {
                                settings.deniedBundleIDs.remove(bundle)
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help("Stop ignoring \(Self.appDisplayName(forBundleID: bundle))")
                        }
                    }
                }
                Button {
                    addDeniedApp()
                } label: {
                    Label("Add app…", systemImage: "plus")
                }
            }
        }
    }

    /// Pick an app to add to the deny list. Reads the chosen bundle's identifier (the key the capture
    /// path matches on); a bundle with no identifier is ignored. The menu's per-row "Never capture
    /// from X" is the other entry point; this is the Settings-side manual add the design calls for.
    private func addDeniedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        panel.message = "Choose an app CopyNest should never capture from."
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        settings.deniedBundleIDs.insert(bundleID)
    }

    /// A friendly name for a denied bundle id when the app is installed, else the bundle id itself
    /// (e.g. a default-list app the user hasn't installed). Metadata only; touches no clipboard data.
    /// `lookup` is injectable so the fallback branch is unit-testable without NSWorkspace; the call
    /// sites pass nothing and get the real resolver.
    static func appDisplayName(
        forBundleID bundleID: String,
        lookup: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> String {
        guard let url = lookup(bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path)
    }
}

private struct SecurityTab: View {
    @Binding var settings: AppSettings
    var body: some View {
        Form {
            Section {
                Picker("Auto-lock after", selection: $settings.idleLockSeconds) {
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                    Text("Never").tag(0)
                }
                Toggle("Require Touch ID to open the panel", isOn: $settings.requireTouchIDOnOpen)
                Toggle("Require Touch ID to reveal credential rows", isOn: $settings.requireTouchIDForCredentials)
                Toggle("Mask history while screen recording is active", isOn: $settings.maskWhileRecording)
            }
            // feature-17: conservative-by-default disclosures (CLAUDE.md §6). The style picker's
            // rows render STATIC sample previews built from a hard-coded literal, never a real
            // clip -- see `SecretMaskSampleText`.
            Section("Secret display") {
                Picker("Secret mask style", selection: $settings.secretMaskStyle) {
                    ForEach(SecretMaskStyle.allCases, id: \.self) { style in
                        Text(style.displayLabel).tag(style)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(SecretMaskStyle.allCases, id: \.self) { style in
                        HStack(spacing: 8) {
                            Text(style.displayLabel)
                                .foregroundStyle(.secondary)
                                .frame(width: 90, alignment: .leading)
                            SecretMaskSampleText(style: style)
                        }
                    }
                }
                .font(.system(size: 11))
            }
            Section("Per-category retention (TTL)") {
                // Labels routed through the shared ui-14 helper so the TTL list, the Sync list, and
                // the animation checklist don't type the same names three times.
                ForEach([PrimaryType.text, .link, .image, .code, .credential, .personalInfo, .color], id: \.self) { type in
                    CategoryTTLRow(label: CaptureAnimationCategoryList.settingsLabel(for: type),
                                   binding: ttlBinding(for: type))
                }
            }
            HStack {
                Button("Rotate encryption key…") {}
                Button("Wipe all history…", role: .destructive) {}
            }
        }
    }

    private func ttlBinding(for type: PrimaryType) -> Binding<TTLOption> {
        Binding(
            get: { settings.categoryTTLs[type] ?? .forever },
            set: { settings.categoryTTLs[type] = $0 }
        )
    }
}

private extension SecretMaskStyle {
    var displayLabel: String {
        switch self {
        case .hideAll: return "Hide all"
        case .showTail: return "Show tail"
        case .showHead: return "Show head"
        case .showEnds: return "Show both ends"
        }
    }
}

/// feature-17: one style's STATIC sample rendering for the Secret display picker. Built from a
/// hard-coded literal (`sampleLiteral`), NEVER a real clip -- the settings screen must not
/// decrypt or display any actual clipboard content (CLAUDE.md §6). Reuses the exact same pure
/// `SecretMaskPolicy.storedFragments` -> `renderFragments` -> `secretMaskSpec` pipeline the real
/// capture-to-render path uses, so the preview can never drift from what the user will actually
/// see.
private struct SecretMaskSampleText: View {
    let style: SecretMaskStyle
    /// 16 digits: Decision 3's own worked example (hideAll = 16 bullets, tail = 13+3, head =
    /// 4+12, ends = 4+8+4), so this literal's sample matches the plan's documented lengths.
    static let sampleLiteral = "1234567890123456"

    var body: some View {
        let stored = SecretMaskPolicy.storedFragments(text: Self.sampleLiteral, style: style)
        let fragments = SecretMaskPolicy.renderFragments(
            style: style, head: stored?.head, tail: stored?.tail, charCount: Self.sampleLiteral.count
        )
        let spec = secretMaskSpec(charCount: nil, fragments: fragments)
        MaskedBlocks(count: spec.bulletCount, head: spec.head, tail: spec.tail, fontSize: 11)
    }
}

private struct CategoryTTLRow: View {
    let label: String
    @Binding var binding: TTLOption
    var body: some View {
        HStack {
            Text(label).frame(width: SettingsLayout.ttlLabelColumnWidth, alignment: .leading)
            Picker("", selection: $binding) {
                Text("60 seconds").tag(TTLOption.seconds(60))
                Text("5 minutes").tag(TTLOption.minutes(5))
                Text("1 hour").tag(TTLOption.hours(1))
                Text("24 hours").tag(TTLOption.hours(24))
                Text("7 days").tag(TTLOption.days(7))
                Text("30 days").tag(TTLOption.days(30))
                Text("Forever").tag(TTLOption.forever)
            }
            .labelsHidden()
        }
    }
}

private struct SyncTab: View {
    @Binding var settings: AppSettings
    var body: some View {
        Form {
            Toggle("Sync via iCloud (end-to-end encrypted)", isOn: $settings.syncEnabled)
            Section("Categories to sync") {
                ForEach(PrimaryType.allCases, id: \.self) { type in
                    Toggle(CaptureAnimationCategoryList.settingsLabel(for: type),
                           isOn: categoryToggleBinding($settings, \.syncedCategories, type))
                }
            }
        }
    }
}

private struct KeyboardTab: View {
    var body: some View {
        Form {
            Section("Global shortcuts") {
                HStack {
                    Text("Open history panel").frame(width: SettingsLayout.shortcutLabelColumnWidth, alignment: .leading)
                    KeyboardShortcuts.Recorder(for: .showHistory)
                }
                HStack {
                    Text("Lock now (panic)").frame(width: SettingsLayout.shortcutLabelColumnWidth, alignment: .leading)
                    KeyboardShortcuts.Recorder(for: .panicLock)
                }
                LabeledRow("Toggle plain-text mode", value: "⌥⌘T")
            }
            Section("In the panel") {
                LabeledRow("↩", value: "Paste selected item")
                LabeledRow("⌥↩", value: "Paste as plain text")
                LabeledRow("Space", value: "Show preview")
                LabeledRow("⌘P", value: "Pin / unpin")
                LabeledRow("⌫", value: "Delete")
                LabeledRow("⌘R", value: "Reveal credential")
                LabeledRow("⌘F", value: "Focus search")
                LabeledRow("⌘1-9", value: "Paste Nth item")
                LabeledRow("⎋", value: "Close panel")
            }
        }
    }
}

/// A `Binding<Bool>` over membership of `type` in one of AppSettings' `Set<PrimaryType>` fields, so
/// the animation checklist and the sync checklist share the insert/remove boilerplate (ui-14).
private func categoryToggleBinding(
    _ settings: Binding<AppSettings>,
    _ keyPath: WritableKeyPath<AppSettings, Set<PrimaryType>>,
    _ type: PrimaryType
) -> Binding<Bool> {
    Binding(
        get: { settings.wrappedValue[keyPath: keyPath].contains(type) },
        set: { isOn in
            if isOn { settings.wrappedValue[keyPath: keyPath].insert(type) }
            else { settings.wrappedValue[keyPath: keyPath].remove(type) }
        }
    )
}

private struct LabeledRow: View {
    let title: String
    let value: String
    init(_ title: String, value: String) { self.title = title; self.value = value }
    var body: some View {
        HStack {
            Text(title).frame(width: 200, alignment: .leading)
            Text(value).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
        }
    }
}
#endif
