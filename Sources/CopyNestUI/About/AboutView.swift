// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// The custom About window (ux #14): the app's identity card, tuned to the security story.
/// Renders the pure AboutCopy outputs; the buttons call closures the app wires to NSWorkspace /
/// showWhatsNew / showAcknowledgements. Shows no clipboard content -- only static app metadata --
/// so it needs no screen-capture exclusion (same call ui-10 made for the What's New window).
public struct AboutView: View {
    public let versionLine: String          // AboutCopy.versionLine(short:build:) from the app
    public let onWebsite: () -> Void
    public let onSource: () -> Void
    public let onLicense: () -> Void
    public let onWhatsNew: () -> Void
    public let onAcknowledgements: () -> Void

    public init(versionLine: String,
                onWebsite: @escaping () -> Void, onSource: @escaping () -> Void,
                onLicense: @escaping () -> Void, onWhatsNew: @escaping () -> Void,
                onAcknowledgements: @escaping () -> Void) {
        self.versionLine = versionLine
        self.onWebsite = onWebsite; self.onSource = onSource
        self.onLicense = onLicense; self.onWhatsNew = onWhatsNew
        self.onAcknowledgements = onAcknowledgements
    }

    public var body: some View {
        VStack(spacing: 6) {
            // App icon: NSImage(named: "AppIcon") via the app bundle, or an SF Symbol fallback
            // (the asset is in the .app, not the SPM module; under `swift run` the symbol shows).
            appIcon
                .frame(width: 84, height: 84)
                .padding(.bottom, 6)
            Text("CopyNest").font(.system(size: 22, weight: .bold))
            Text(versionLine).font(.caption).foregroundStyle(.secondary)
            Text("A private clipboard history for your Mac.")
                .font(.callout).padding(.top, 6)
            // The acronym, emphasized letter-for-letter (AboutCopy). multilineTextAlignment so
            // it wraps to two lines like the ux #14 mockup.
            Text(AboutCopy.acronymAttributed())
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.top, 4)
            securityLine.padding(.top, 12)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button("Website", action: onWebsite)
                Button("Source", action: onSource)
                Button("License", action: onLicense)
            }
            HStack(spacing: 4) {
                Button("What's New", action: onWhatsNew).buttonStyle(.link)
                Button("Acknowledgements", action: onAcknowledgements).buttonStyle(.link)
            }.padding(.top, 4)
            Text("© 2026 CopyNest · GNU GPL v3")
                .font(.caption2).foregroundStyle(.tertiary).padding(.top, 12)
        }
        .padding(28)
        .frame(width: 360, height: 520)
    }

    private var securityLine: some View {
        Label("Encrypted on device · the key lives in your Keychain · nothing leaves the device",
              systemImage: "lock.fill")
            .font(.caption2).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private var appIcon: some View {
        // AppIcon lives in the app's asset catalog (CopyNestApp), not this SPM module; fall back
        // to a tinted SF Symbol so `swift run` and previews still render something sensible.
        if let nsImage = NSImage(named: "AppIcon") {
            Image(nsImage: nsImage).resizable()
        } else {
            Image(systemName: "doc.on.clipboard.fill")
                .resizable().scaledToFit().foregroundStyle(.tint)
        }
    }
}
#endif
