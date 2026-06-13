// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// Translation unit for the CJSCPrivate shim. The header re-declares the exported
// `JSContextGroupSetExecutionTimeLimit` symbol; the definition lives in the
// JavaScriptCore framework binary, linked via this target's linkerSettings. Nothing
// to implement here, the file exists only to give the C target a compilation unit.
#include "CJSCPrivate.h"
