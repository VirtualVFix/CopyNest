// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum ShannonEntropy {
    static func bitsPerChar(_ s: String) -> Double {
        guard !s.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in s { counts[ch, default: 0] += 1 }
        let n = Double(s.count)
        var h = 0.0
        for (_, c) in counts {
            let p = Double(c) / n
            h -= p * (log(p) / log(2))
        }
        return h
    }
}
