#if canImport(SwiftUI) && canImport(AppKit)
import SwiftUI
import AppKit
import CopyNestCore

public struct SettingsView: View {
    @Binding var settings: AppSettings
    public init(settings: Binding<AppSettings>) {
        self._settings = settings
    }

    public var body: some View {
        TabView {
            GeneralTab(settings: $settings)
                .tabItem { Label("General", systemImage: "gearshape") }
            CaptureTab(settings: $settings)
                .tabItem { Label("Capture", systemImage: "doc.on.clipboard") }
            SecurityTab(settings: $settings)
                .tabItem { Label("Security", systemImage: "lock") }
            SyncTab(settings: $settings)
                .tabItem { Label("Sync", systemImage: "icloud") }
            KeyboardTab()
                .tabItem { Label("Keyboard", systemImage: "keyboard") }
        }
        .frame(width: 580, height: 480)
        .padding(20)
    }
}

private struct GeneralTab: View {
    @Binding var settings: AppSettings
    var body: some View {
        Form {
            Section {
                Toggle("Launch CopyNest at login", isOn: .constant(true))
                Toggle("Show menu-bar icon", isOn: .constant(true))
                Toggle("Start panel in search-focused mode", isOn: .constant(true))
            } footer: {
                Text("Not yet configurable — wired up in a later build.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(true)
            Section("When I pick an item") {
                Picker("", selection: $settings.autoPasteEnabled) {
                    Text("Auto-paste into the active app (recommended)").tag(true)
                    Text("Copy to clipboard, I'll press ⌘V").tag(false)
                }
                .pickerStyle(.radioGroup)
                if settings.autoPasteEnabled {
                    HStack {
                        Image(systemName: AccessibilityPermission.isGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(AccessibilityPermission.isGranted ? .green : .orange)
                        Text(AccessibilityPermission.isGranted ? "Accessibility granted." : "Auto-paste requires the Accessibility permission.")
                        Button("Open System Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }
}

private struct CaptureTab: View {
    @Binding var settings: AppSettings

    @MainActor
    private func ensureDefaultFolder() async {
        guard !settings.watchedFolders.contains(where: { $0.isSystemDefault }) else { return }
        let suggested = ScreenCaptureLocation.resolve()
        guard let url = await FolderAccess.presentPicker(
            suggested: suggested,
            message: "Grant CopyNest read access to your screenshot folder so it can auto-capture screenshots saved to disk."
        ) else {
            settings.screenshotAutoCaptureEnabled = false
            return
        }
        guard let bookmark = try? FolderAccess.makeBookmark(for: url) else {
            settings.screenshotAutoCaptureEnabled = false
            return
        }
        settings.watchedFolders.insert(
            WatchedFolder(
                displayName: url.lastPathComponent,
                bookmarkData: bookmark,
                isSystemDefault: true
            ),
            at: 0
        )
    }

    var body: some View {
        Form {
            Section("History size") {
                Slider(value: Binding(get: { Double(settings.maxItems) }, set: { settings.maxItems = Int($0) }),
                       in: 25...5000, step: 25)
                Text("\(settings.maxItems) items — pinned items don't count toward this limit.")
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
                Text("Larger images will be skipped with a brief notice.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Section("Screenshots") {
                Toggle("Auto-capture screenshots saved to disk", isOn: $settings.screenshotAutoCaptureEnabled)
                Text("Clipboard screenshots (⌘⇧⌃3 / ⌘⇧⌃4) are already captured automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if settings.screenshotAutoCaptureEnabled {
                    WatchedFoldersList(folders: $settings.watchedFolders)
                        .onAppear { Task { await ensureDefaultFolder() } }
                }
            }

            Section("Never capture from these apps") {
                ForEach(Array(settings.deniedBundleIDs).sorted(), id: \.self) { bundle in
                    HStack {
                        Image(systemName: "key.fill").foregroundStyle(.orange)
                        Text(bundle)
                        Spacer()
                        Button {
                            settings.deniedBundleIDs.remove(bundle)
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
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
            Section("Per-category retention (TTL)") {
                CategoryTTLRow(label: "📝 Text", binding: ttlBinding(for: .text))
                CategoryTTLRow(label: "🔗 Links", binding: ttlBinding(for: .link))
                CategoryTTLRow(label: "🖼 Images", binding: ttlBinding(for: .image))
                CategoryTTLRow(label: "💻 Code", binding: ttlBinding(for: .code))
                CategoryTTLRow(label: "🔒 Credentials", binding: ttlBinding(for: .credential))
                CategoryTTLRow(label: "🎨 Colors", binding: ttlBinding(for: .color))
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

private struct CategoryTTLRow: View {
    let label: String
    @Binding var binding: TTLOption
    var body: some View {
        HStack {
            Text(label).frame(width: 140, alignment: .leading)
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
                    Toggle(type.rawValue.capitalized, isOn: Binding(
                        get: { settings.syncedCategories.contains(type) },
                        set: { isOn in
                            if isOn { settings.syncedCategories.insert(type) }
                            else { settings.syncedCategories.remove(type) }
                        }
                    ))
                }
            }
        }
    }
}

private struct KeyboardTab: View {
    var body: some View {
        Form {
            Section("Global shortcuts") {
                LabeledRow("Open history panel", value: "⌥⌘V")
                LabeledRow("Lock now (panic)", value: "⌃⌥⌘L")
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
