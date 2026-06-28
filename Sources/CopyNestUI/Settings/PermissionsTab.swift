// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import SwiftUI
import AppKit
import CopyNestCore

/// ui-13: the Settings ▸ Permissions pane. A dumb view over `PermissionsViewModel`: it renders the
/// four grouped row sets, binds the app-managed toggles to their existing `$settings.<field>`, and
/// forwards the deep-link / Request / re-grant taps to the VM. METADATA ONLY: every row is a fixed
/// label + a status pip + a deep-link URL or a count, never clipboard content, so the window keeps its
/// default `sharingType` (no screen-capture exclusion needed).
struct PermissionsTab: View {
    @Binding var settings: AppSettings
    @StateObject private var viewModel: PermissionsViewModel
    @AppStorage(SettingsSection.selectionDefaultsKey) private var selectedSection: SettingsSection = .general

    init(settings: Binding<AppSettings>, viewModel: PermissionsViewModel) {
        _settings = settings
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        Form {
            ForEach(viewModel.sections) { section in
                Section(section.group.title) {
                    ForEach(section.rows) { row in rowView(row) }
                }
            }
        }
        // `.task`, not `.onAppear`: onAppear() calls refresh(), which reassigns the @Published values
        // that drive `viewModel.sections` (the Form's rows). Running it synchronously during the
        // grouped Form's first layout mutates the backing NSTableView mid-pass -> the "reentrant
        // operation in NSTableView delegate" warning. `.task` runs it just after the view installs.
        .task { viewModel.onAppear() }
        // OS state can change while the window is open; the app regains focus exactly when the user
        // returns from System Settings, so re-read then. Deferred onto a main-actor Task for the same
        // reentrancy reason: didBecomeActive can land mid table-update. refresh() is the unit seam.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { @MainActor in viewModel.refresh() }
        }
    }

    @ViewBuilder
    private func rowView(_ row: PermissionRow) -> some View {
        switch row.control {
        case .toggle:
            Toggle(isOn: binding(for: row.id)) { rowLabel(row) }
        case .systemSettings:
            rowWithControls(row) {
                Button("Open Privacy & Security…") { viewModel.openSystemSettings(for: row) }
            }
        case .requestAndSystemSettings:
            rowWithControls(row) {
                Button("Request…") { viewModel.requestAccessibility() }
                Button("Open System Settings…") { viewModel.openSystemSettings(for: row) }
            }
        case .folderHealth(let summary):
            // Folder LIST editing + re-grant live in Capture (one editor, no drift), so this is a single
            // deep-link, not two buttons that both jump to the same place. With no watched folders there
            // is nothing to re-grant or manage, so the action is hidden and only the health line shows.
            rowWithControls(row) {
                if summary.total > 0 {
                    // Defer the sidebar-selection write off this Form row's button action: it mutates
                    // the sidebar List (a second NSTableView) mid-event otherwise (reentrancy warning).
                    Button("Manage in Capture…") { Task { @MainActor in selectedSection = .capture } }
                }
            } overrideDetail: {
                Text("\(summary.total) folders · \(summary.needingAccess) need access")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .ignoreCount(let count):
            rowWithControls(row) {
                Button("Edit…") { Task { @MainActor in selectedSection = .capture } }
            } overrideDetail: {
                Text("\(count) apps").font(.callout).foregroundStyle(.secondary)
            }
        case .readOnly:
            rowLabel(row)
        }
    }

    /// A row whose right side carries one or more controls, with the status pip in front and the
    /// "why" line beneath. `overrideDetail` swaps the static detail for a dynamic one (folder health,
    /// ignore count) without changing the layout.
    @ViewBuilder
    private func rowWithControls<Controls: View, Detail: View>(
        _ row: PermissionRow,
        @ViewBuilder controls: () -> Controls,
        @ViewBuilder overrideDetail: () -> Detail
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let status = row.status { StatusPip(status: status) }
                Text(row.title)
                Spacer()
                controls()
            }
            overrideDetail()
        }
    }

    private func rowWithControls<Controls: View>(
        _ row: PermissionRow,
        @ViewBuilder controls: () -> Controls
    ) -> some View {
        rowWithControls(row, controls: controls) {
            Text(row.detail).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// The label for a toggle / read-only row: title with the "why" line, with a status pip in front
    /// only when the row carries a live status (the always-on guarantees and launch-at-login, whose OS
    /// login-item read can diverge from the toggle). Pure-mirror toggles have no status, so no pip.
    @ViewBuilder
    private func rowLabel(_ row: PermissionRow) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if let status = row.status { StatusPip(status: status) }
            VStack(alignment: .leading, spacing: 2) { titleAndDetail(row) }
        }
    }

    @ViewBuilder
    private func titleAndDetail(_ row: PermissionRow) -> some View {
        Text(row.title)
        Text(row.detail).font(.callout).foregroundStyle(.secondary)
    }

    /// Maps a row id to its existing `AppSettings` binding, so a toggle write flows through the U1
    /// `update(settings:)` path (logs via `changeMessages`, reconciles the login item). No new field.
    private func binding(for id: PermissionRowID) -> Binding<Bool> {
        switch id {
        case .launchAtLogin: return $settings.launchAtLogin
        case .autoPaste:     return $settings.autoPasteEnabled
        case .captureImages: return $settings.captureClipboardImages
        case .touchIDReveal: return $settings.requireTouchIDForCredentials
        default:             return .constant(false)   // non-toggle rows never reach here
        }
    }
}

/// A small status icon + tint driven by `PermissionStatus`. Carries no content: it is severity/state,
/// never a clipboard value.
private struct StatusPip: View {
    let status: PermissionStatus
    var body: some View {
        Image(systemName: symbol).foregroundStyle(tint)
    }
    private var symbol: String {
        switch status {
        case .on:          return "checkmark.circle.fill"
        case .off:         return "circle"
        case .attention:   return "exclamationmark.triangle.fill"
        case .ask:         return "questionmark.circle"
        case .unavailable: return "minus.circle"
        case .info:        return "info.circle"
        }
    }
    private var tint: Color {
        switch status {
        case .on:                       return .green
        case .attention:                return .orange
        case .ask:                      return .blue
        case .off, .unavailable, .info: return .secondary
        }
    }
}
#endif
