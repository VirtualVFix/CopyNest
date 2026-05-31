// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import SwiftUI
import AppKit
import CopyNestCore

public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome, pasteboardPermission, accessibilityPermission, syncOptIn
    public var id: Int { rawValue }
}

@MainActor
public final class OnboardingViewModel: ObservableObject {
    @Published public var step: OnboardingStep = .welcome
    @Published public var hasPasteboardAlways: Bool = false
    @Published public var hasAccessibility: Bool = false
    @Published public var wantsSync: Bool = false

    public let onComplete: @MainActor () -> Void

    public init(onComplete: @escaping @MainActor () -> Void) {
        self.onComplete = onComplete
        self.hasAccessibility = AccessibilityPermission.isGranted
    }

    public func advance() {
        if let next = OnboardingStep(rawValue: step.rawValue + 1) {
            step = next
        } else {
            onComplete()
        }
    }

    public func skipAccessibility() {
        step = .syncOptIn
    }

    public func requestAccessibility() {
        AccessibilityPermission.prompt()
        hasAccessibility = AccessibilityPermission.isGranted
    }
}

public struct OnboardingView: View {
    @ObservedObject var viewModel: OnboardingViewModel

    public init(viewModel: OnboardingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack {
            switch viewModel.step {
            case .welcome: welcome
            case .pasteboardPermission: pasteboard
            case .accessibilityPermission: accessibility
            case .syncOptIn: sync
            }
            Spacer()
            stepDots
        }
        .padding(40)
        .frame(width: 560, height: 480)
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Welcome to CopyNest").font(.title).bold()
            Text("A private clipboard history for your Mac.\nPress ⌥⌘V anywhere to open it.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            bulletList([
                "Encrypted on disk with a key only your Mac holds.",
                "Credentials are masked or skipped automatically.",
                "Syncs end-to-end encrypted to iPhone and iPad."
            ])
            Button("Continue →") { viewModel.advance() }
                .buttonStyle(.borderedProminent)
        }
    }

    private var pasteboard: some View {
        VStack(spacing: 18) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Allow CopyNest to read your clipboard").font(.title2).bold()
            Text("macOS will show a permission prompt. Choose **Always Allow** to continue.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Show prompt →") {
                _ = NSPasteboard.general.changeCount
                viewModel.hasPasteboardAlways = true
                viewModel.advance()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var accessibility: some View {
        VStack(spacing: 18) {
            Image(systemName: "keyboard")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Enable one-key paste").font(.title2).bold()
            Text("Pick an item and CopyNest pastes it into the active app. This requires the Accessibility permission to send a ⌘V keystroke, which is the only thing CopyNest uses it for.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Skip for now") { viewModel.skipAccessibility() }
                    .buttonStyle(.plain)
                Button("Open System…") {
                    viewModel.requestAccessibility()
                    viewModel.advance()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var sync: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.icloud.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Sync to iPhone, iPad, and other Macs").font(.title2).bold()
            Text("End-to-end encrypted through your iCloud account. The contents are unreadable to CopyNest, to Apple, and to anyone but you.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Not now") { viewModel.onComplete() }
                    .buttonStyle(.plain)
                Button("Set up Sync") {
                    viewModel.wantsSync = true
                    viewModel.onComplete()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func bulletList(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                Label(item, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.primary)
            }
        }
    }

    private var stepDots: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases) { step in
                Circle()
                    .fill(step.rawValue <= viewModel.step.rawValue ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 8, height: 8)
            }
            Text("Step \(viewModel.step.rawValue + 1) of \(OnboardingStep.allCases.count)")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.leading, 8)
        }
    }
}
#endif
