// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// External destinations for the About window's Website / Source buttons. NSWorkspace.open hands
/// these to the default browser; the app itself makes no network request. Placeholders until the
/// real public repo/site is confirmed.
public enum AboutLinks {
    // TODO(ship): confirm or replace with the real public site/repo before release.
    public static let website = URL(string: "https://copynest.ai")!
    public static let sourceRepo = URL(string: "https://github.com/copynest/CopyNest")!
}
